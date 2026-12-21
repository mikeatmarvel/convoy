#!/usr/bin/env node
"use strict";
/**
 * Play Store screenshots of the Convoy car app, taken automatically on a running Android
 * Automotive emulator against the local Firebase emulators, with simulated people sharing.
 *
 * Run it through fastlane (`bundle exec fastlane android screenshots`), which builds the
 * "screenshots" APK and starts the emulators first. By hand, from the repo root:
 *
 *   ./gradlew :automotive:assembleScreenshots
 *   ios-native/tools/emulators.sh "node tools/car-screenshots.js"
 *
 * Options (environment): ANDROID_SERIAL picks the emulator when more than one is running.
 * The shape comes from the emulator's screen: wider than tall gives the 1024x768 landscape set,
 * otherwise the 800x1280 portrait set. Use Google's generic "Automotive (1024p landscape)" and
 * "Automotive Portrait" profiles: Play wants no carmaker branding.
 * Output: store/car-screenshots/car-<landscape|portrait>-<n>-<name>.png (replaced each run).
 */
const { execFileSync, spawn } = require("child_process");
const fs = require("fs");
const path = require("path");

const repo = path.resolve(__dirname, "..");
const PKG = "com.marvelapps.convoy";
const ACTIVITY = `${PKG}/androidx.car.app.activity.CarAppActivity`;
const APK = process.env.CONVOY_APK || path.join(repo, "automotive/build/outputs/apk/screenshots/automotive-screenshots.apk");
const HANDLE = "bluevan";
const DB = "http://127.0.0.1:9010", NS = "demo-convoy";
// Same spot as friends.js (Detroit), so everyone is on screen together.
const [LAT, LNG] = (process.env.CENTER || "42.3314,-83.0458").split(",");

// Each shot: the scene to open (car/StoreScenes.kt), its extras, and the file name.
const SHOTS = [
  ["1-map", "home"],
  ["2-sharing-with", "sharing-with"],
  ["3-share", "share"],
  ["4-find", "find", { query: "be" }],
  ["5-invite", "invite"],
  ["6-pin-color", "pin-color"],
];

// The home list's page-down arrow, where the car's templates host draws it for each shape.
const pageDown = { landscape: ["72", "600"] };

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const adb = (...args) => execFileSync("adb", args, { encoding: "buffer", maxBuffer: 64 << 20 });
const sh = (...args) => adb("shell", ...args).toString().trim();

async function db(p) {
  const r = await fetch(`${DB}/${p}.json?ns=${NS}`, { headers: { Authorization: "Bearer owner" } });
  return r.ok ? r.json() : null;
}
async function until(what, ok, ms = 90000) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(500)) if (await ok()) return;
  throw new Error(`timed out waiting for ${what}`);
}

function scene(name, extras = {}) {
  const args = ["am", "start", "-n", ACTIVITY, "--es", "scene", name];
  // adb shell hands the line to the device's shell: quote values ("#1A73E8" would start a comment).
  for (const [k, v] of Object.entries(extras)) args.push("--es", k, `'${String(v).replace(/'/g, `'\\''`)}'`);
  sh(...args);
}

// Automotive emulators have a second (instrument cluster) display: capture the main one, HWC display 0.
let mainDisplay;
function displayArgs() {
  if (mainDisplay === undefined) {
    const m = sh("dumpsys", "SurfaceFlinger", "--display-id").match(/^Display (\d+) \(HWC display 0\)/m);
    mainDisplay = m ? m[1] : null;
  }
  return mainDisplay ? ["-d", mainDisplay] : [];
}

function capture() {
  const png = adb("exec-out", "screencap", ...displayArgs(), "-p");
  // Any warning screencap prints comes before the PNG itself.
  const start = png.indexOf(Buffer.from([0x89, 0x50, 0x4e, 0x47]));
  if (start < 0) throw new Error(`screencap gave no PNG: ${png.subarray(0, 200).toString()}`);
  return png.subarray(start);
}

/**
 * The screen once the scene is up: different from the previous shot and the same in two captures
 * in a row. The car's host holds back template updates when an app refreshes often (home does, as
 * people move), so a fixed wait sometimes caught the screen before.
 */
async function settled(previous, ms = 20000) {
  let last = null;
  for (const end = Date.now() + ms; Date.now() < end; await sleep(1500)) {
    const now = capture();
    if (previous && now.equals(previous)) { last = null; continue; }
    if (last && now.equals(last)) return now;
    last = now;
  }
  console.log("  (the screen didn't settle; using the latest capture)");
  return last || capture();
}

/**
 * Google's templates host logs each template it takes from the app. Under its refresh limit
 * (home refreshes as people move) a new screen can show up several seconds after the scene was
 * asked for, with the old one standing still meanwhile: wait for the host to take a template
 * that isn't home's map. Other hosts don't log it; then the settling check alone decides.
 */
async function hostTook(ms = 25000) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(500)) {
    const log = sh("logcat", "-d", "-s", "CarApp.H.Tem:I");
    const types = [...log.matchAll(/Host received new template \(type: [\w.]*?(\w+)\)/g)].map((m) => m[1]);
    if (types.some((t) => !/Map(WithContent)?Template$/.test(t))) return true;
  }
  return false;
}

function shoot(file, size, png) {
  const raw = `${file}.raw.png`;
  fs.writeFileSync(raw, png);
  const [w, h] = size.split("x");
  // Fill the frame, then crop any extra edge; Play refuses transparency.
  const fill = `from PIL import Image, ImageOps; import sys
ImageOps.fit(Image.open(sys.argv[1]).convert("RGB"), (${w}, ${h}), Image.LANCZOS).save(sys.argv[2])`;
  try {
    execFileSync("magick", [raw, "-resize", `${size}^`, "-gravity", "center", "-extent", size, "-alpha", "off", file], { stdio: "ignore" });
  } catch {
    try {
      execFileSync("python3", ["-c", fill, raw, file], { stdio: "ignore" });
    } catch {
      execFileSync("sips", ["-z", h, w, raw, "--out", file], { stdio: "ignore" }); // keeps any alpha channel
    }
  }
  fs.unlinkSync(raw);
  console.log(`  ${path.relative(repo, file)}`);
}

async function main() {
  if (sh("pm", "has-feature", "android.hardware.type.automotive") !== "true") {
    throw new Error("The adb device isn't Android Automotive. Start an Automotive emulator (or set ANDROID_SERIAL).");
  }
  if (!fs.existsSync(APK)) throw new Error(`No APK at ${APK}. Run ./gradlew :automotive:assembleScreenshots first.`);
  const m = sh("wm", "size").match(/(\d+)x(\d+)\s*$/);
  const shape = +m[1] > +m[2] ? "landscape" : "portrait";
  const size = shape === "landscape" ? "1024x768" : "800x1280";
  console.log(`Emulator is ${m[1]}x${m[2]}: ${shape} set (${size}).`);

  // A clean install each run, with location allowed, standing where the others drive.
  try { sh("pm", "uninstall", PKG); } catch {}
  adb("install", "-g", APK);
  try { sh("pm", "grant", PKG, "android.permission.ACCESS_BACKGROUND_LOCATION"); } catch {}
  adb("emu", "geo", "fix", LNG, LAT);
  // With Google Maps on the image the car's host draws the map (and only pins the rows in view);
  // without it Convoy draws its own. Either works here.
  sh("am", "start", "-n", ACTIVITY);
  await sleep(6000);

  // Asked again every 10 s until it's done: on a freshly booted emulator the first intents can be
  // lost while the car is still busy starting up. The scene does nothing once the account exists.
  let asked = 0;
  await until(`@${HANDLE}`, async () => {
    if (Date.now() - asked > 10000) { scene("setup", { handle: HANDLE, first: "Michael", color: "#1A73E8" }); asked = Date.now(); }
    return !!(await db(`handles/${HANDLE}`));
  }, 120000);
  console.log(`@${HANDLE} is set up. Starting the simulated people.`);

  const friends = spawn("node", [path.join(repo, "ios-native/tools/friends.js"), "drive", HANDLE], { stdio: ["ignore", "pipe", "inherit"] });
  await new Promise((ok, fail) => {
    friends.stdout.on("data", (d) => { process.stdout.write(`  friends: ${d}`); if (/Driving/.test(d)) ok(); });
    friends.on("exit", (c) => fail(new Error(`friends.js stopped (${c})`)));
  });
  // No "Keep @bluevan" prompt on the home list: the store shows a secured name.
  execFileSync("node", [path.join(repo, "ios-native/tools/friends.js"), "secure", HANDLE], { stdio: "ignore" });
  await sleep(4000);
  scene("play"); // share with everyone this car is connected to
  await until("sharing with Beth and Sam", async () => {
    const acct = await db(`handles/${HANDLE}`);
    const grants = (await db(`grants/${acct}`)) || {};
    return Object.values(grants).filter((g) => g && g.state === "active").length >= 2;
  }, 30000).catch(() => console.log("  (still waiting on the shares; carrying on)"));
  await sleep(6000);

  const out = path.join(repo, "store/car-screenshots");
  fs.mkdirSync(out, { recursive: true });
  for (const f of fs.readdirSync(out)) if (f.startsWith(`car-${shape}-`)) fs.unlinkSync(path.join(out, f));
  try {
    let previous = null;
    for (const [name, s, extras] of SHOTS) {
      try { sh("logcat", "-c"); } catch {}
      scene(s, extras);
      let png;
      if (s === "home") {
        await sleep(8000); // the map draws tiles and pins; it keeps moving, so no settling
        if (pageDown[shape]) {
          // Nina's request sits above Beth and Sam, and the car's map pins only the rows in view:
          // one page down shows both of them on the map.
          sh("input", "-d", "0", "tap", ...pageDown[shape]);
          await sleep(5000);
        }
        png = capture();
      } else {
        if (!(await hostTook())) console.log("  (no template log from the car's host; going by the screen)");
        await sleep(1500);
        png = await settled(previous);
      }
      shoot(path.join(out, `car-${shape}-${name}.png`), size, png);
      previous = png;
    }
    scene("home");
  } finally {
    friends.kill("SIGINT");
  }
  console.log(`Done: ${SHOTS.length} ${shape} screenshots in store/car-screenshots/.`);
}

main().then(() => process.exit(0), (e) => { console.error(e.message); process.exit(1); });
