# Sends Convoy's App Store header and search images to App Store Connect.
# Run from ios-native/:  bundle exec ruby store/creatives/creatives.rb inspect|submit|status|publish
# Uses the same key as fastlane (fastlane/.env). Never prints it.
require "json"; require "net/http"; require "spaceship"
DIR = __dir__
File.readlines(File.expand_path("../../fastlane/.env", DIR)).each { |l| ENV[$1] ||= $2.strip.gsub(/\A["']|["']\z/, "") if l =~ /\A\s*(?:export\s+)?([A-Z_]+)\s*=(.*)/ }
KEY = File.expand_path(ENV["ASC_KEY_PATH"].to_s.empty? ? "~/.appstoreconnect/private_keys/AuthKey_#{ENV['ASC_KEY_ID']}.p8" : ENV["ASC_KEY_PATH"])
TOKEN = Spaceship::ConnectAPI::Token.create(key_id: ENV["ASC_KEY_ID"], issuer_id: ENV["ASC_ISSUER_ID"], filepath: KEY)
FILES = { "convoy-header-v2.png" => "PRODUCT_PAGE_HEADER_ASSET", "convoy-search-results-v2.png" => "APP_STORE_SEARCH_RESULTS_ASSET" }
STATE = File.join(DIR, "state.json")

def http(verb, url, body: nil, headers: {})
  uri = URI(url); req = Net::HTTP.const_get(verb.capitalize).new(uri); headers.each { |k, v| req[k] = v }; req.body = body if body
  Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |h| h.request(req) }
end

def api(verb, path, payload = nil)
  res = http(verb, "https://api.appstoreconnect.apple.com#{path}", body: payload && JSON.generate(payload),
             headers: { "Authorization" => "Bearer #{TOKEN.text}", "Content-Type" => "application/json" })
  abort "#{verb.upcase} #{path} -> #{res.code}\n#{res.body}" unless res.is_a?(Net::HTTPSuccess)
  res.body.to_s.empty? ? {} : JSON.parse(res.body)
end

def rel(type, id) = { data: { type: type, id: id } }
def saved = File.exist?(STATE) ? JSON.parse(File.read(STATE)) : {}
def save(h) = File.write(STATE, JSON.pretty_generate(saved.merge(h)))

app = api("get", "/v1/apps?filter[bundleId]=com.marvelapps.convoy")["data"].first or abort "Convoy not found"
versions = -> { api("get", "/v1/apps/#{app['id']}/appStoreVersions?filter[platform]=IOS&limit=10")["data"] }
image = ->(id) { api("get", "/v1/appAssetLibraryImages/#{id}")["data"] }

case ARGV[0]
when "inspect"
  puts "App: #{app['attributes']['name']} #{app['id']}"
  versions.call.each { |v| puts "Version #{v['attributes']['versionString']}: #{v['attributes']['appStoreState'] || v['attributes']['appVersionState']} (#{v['id']})" }
  api("get", "/v1/reviewSubmissions?filter[app]=#{app['id']}&filter[platform]=IOS&limit=10")["data"].each { |s| puts "Submission #{s['id']}: #{s['attributes']['state']} #{s['attributes']['submittedDate']}" }
  puts "Asset library: #{api('get', "/v1/apps/#{app['id']}/assetLibrary")['data'].to_json}"
when "submit"
  library = api("get", "/v1/apps/#{app['id']}/assetLibrary")["data"]
  ids = saved["images"] || {}
  FILES.each_key do |name|
    next if ids[name] # already uploaded by an earlier run
    bytes = File.binread(File.join(DIR, name))
    img = api("post", "/v1/appAssetLibraryImages", { data: { type: "appAssetLibraryImages",
      attributes: { category: "CREATIVE_ASSETS", fileName: name, fileSize: bytes.bytesize },
      relationships: { assetLibrary: rel(library["type"], library["id"]) } } })["data"]
    img["attributes"]["uploadOperations"].each do |op|
      res = http(op["method"].downcase, op["url"], body: bytes.byteslice(op["offset"], op["length"]), headers: op["requestHeaders"].to_h { |h| [h["name"], h["value"]] })
      abort "Upload of #{name} failed: #{res.code}" unless res.is_a?(Net::HTTPSuccess)
    end
    api("patch", "/v1/appAssetLibraryImages/#{img['id']}", { data: { type: "appAssetLibraryImages", id: img["id"], attributes: { uploaded: true } } })
    ids[name] = img["id"]; save("images" => ids); puts "Uploaded #{name}: #{img['id']}"
  end
  40.times do
    states = ids.values.map { |id| image.call(id)["attributes"].to_json }
    break if states.all? { |s| s.include?("PREPARE_FOR_SUBMISSION") }
    abort "Apple rejected a file:\n#{states.join("\n")}" if states.any? { |s| s =~ /"FAILED"/ }
    sleep 10
  end
  sleep 60 # Apple still processes the file for about a minute after it says it's ready
  sub = saved["submission"] || api("post", "/v1/reviewSubmissions", { data: { type: "reviewSubmissions", attributes: { platform: "IOS" }, relationships: { app: rel("apps", app["id"]) } } })["data"]["id"]
  save("submission" => sub)
  added = saved["added"] || []
  ids.each_value do |id|
    next if added.include?(id)
    api("post", "/v1/reviewSubmissionItems", { data: { type: "reviewSubmissionItems", relationships: { reviewSubmission: rel("reviewSubmissions", sub), appAssetLibraryImage: rel("appAssetLibraryImages", id) } } })
    added << id; save("added" => added)
  end
  items = api("get", "/v1/reviewSubmissions/#{sub}/items")["data"]
  abort "Submission #{sub} has #{items.size} items, not 2. Not submitted." unless items.size == 2
  done = api("patch", "/v1/reviewSubmissions/#{sub}", { data: { type: "reviewSubmissions", id: sub, attributes: { submitted: true } } })["data"]
  puts "Submission #{sub}: #{done['attributes']['state']} #{done['attributes']['submittedDate']}"
when "status"
  puts "Submission: #{api('get', "/v1/reviewSubmissions/#{saved['submission']}")['data']['attributes'].to_json}"
  saved["images"].each { |name, id| puts "#{name}: #{image.call(id)['attributes'].reject { |k, _| k == 'uploadOperations' }.to_json}" }
when "publish" # only after approval: puts the images on the version that's live now
  live = versions.call.find { |v| v["attributes"].values_at("appStoreState", "appVersionState").compact.any? { |s| %w[READY_FOR_SALE READY_FOR_DISTRIBUTION].include?(s) } } or abort "No live version"
  api("get", "/v1/appStoreVersions/#{live['id']}/appStoreVersionLocalizations")["data"].each do |loc|
    FILES.each do |name, type|
      p = api("post", "/v1/appAssetLibraryPlacements", { data: { type: "appAssetLibraryPlacements", attributes: { placementType: type },
        relationships: { appStoreVersionLocalization: rel("appStoreVersionLocalizations", loc["id"]), image: rel("appAssetLibraryImages", saved["images"][name]) } } })["data"]
      puts "#{live['attributes']['versionString']} #{loc['attributes']['locale']} #{type}: #{p['attributes'].to_json}"
    end
  end
else abort "Use: inspect, submit, status or publish"
end
