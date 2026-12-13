# Publishing the car app to Google Play with fastlane

The car app goes on Google Play's **Android Automotive OS** tracks. The Play API names them
`automotive:internal`, `automotive:production` and so on, and the lanes here use those names.

## One-time setup

1. **Install fastlane** (repo root): `bundle install` (needs Ruby; `brew install ruby` if `bundle` is missing).
2. **Upload key.** Create one and keep it out of git:
   ```bash
   keytool -genkeypair -v -keystore ~/keys/convoy-upload.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000
   ```
   Then create `keystore.properties` at the repo root:
   ```
   storeFile=/Users/<you>/keys/convoy-upload.jks
   storePassword=...
   keyAlias=upload
   keyPassword=...
   ```
   Back up the `.jks` and passwords. Play App Signing holds the real app signing key; this is only the upload key.
3. **Service account for the Play API.**
   - Google Cloud console → IAM → Service accounts → create `fastlane-convoy`, then Keys → Add key → JSON.
   - Enable the **Google Play Android Developer API** for that Cloud project.
   - Play Console → Users and permissions → Invite new user → the service account's email.
     Give it access to Convoy with *Release apps to testing tracks*, *Release to production* and *Manage store presence*.
   - Save the JSON as `fastlane/play-store-key.json` (git-ignored), or point `CONVOY_PLAY_KEY` at it.
   - Check it: `bundle exec fastlane android check`.
4. **In Play Console, by hand (the API can't do these):**
   - Create the app *Convoy – Family Locator*, package `com.marvelapps.convoy`.
   - Advanced settings → Form factors → Add form factor → **Android Automotive OS**, and choose the
     **dedicated Android Automotive OS release track**.
   - Upload the **first** bundle by hand to the Automotive OS internal testing track
     (build it with `./gradlew :automotive:bundleRelease -Pconvoy.versionCode=1`). fastlane takes over from version 2.
   - Fill in app content: privacy policy URL, Data safety, the background-location declaration and video,
     content rating, target audience.
   - Upload Automotive OS screenshots in the listing (fastlane can't upload car screenshots).

## Every release

```bash
bundle exec fastlane android internal        # next version code, signed bundle, upload to automotive:internal
bundle exec fastlane android promote         # internal → production at 20%; rollout:1.0 for everyone
bundle exec fastlane android listing         # push text changes in fastlane/metadata
```

While the app is still a draft in Play Console (before its first review), add `draft:true` to `internal`.

Release notes for a build go in `fastlane/metadata/android/en-US/changelogs/<versionCode>.txt`;
`default.txt` is used when there isn't one.
