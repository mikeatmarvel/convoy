#!/usr/bin/env node
"use strict";
/**
 * The recording itself; run it through tools/play-video.sh. A clean install with no permissions,
 * then what a driver does: Share, the disclosure, Android's prompt, Share again, the "when Convoy
 * is closed" disclosure, "Allow all the time", Google Maps in front, back to Convoy.
 * While Maps is in front the car moves, and the run fails unless the other person's copy of its
 * position moves too: the video must show something true.
 */
const { execFileSync, spawn } = require("child_process");
const fs = require("fs");
const path = require("path");

const repo = path.resolve(__dirname, "..");
const PKG = "com.marvelapps.convoy", MAPS = "com.google.android.apps.maps";
const ACTIVITY = `${PKG}/androidx.car.app.activity.CarAppActivity`;
const APK = path.join(repo, "automotive/build/outputs/apk/screenshots/automotive-screenshots.apk");
const FRIENDS = path.join(repo, "ios-native/tools/friends.js");
const OUT = path.join(repo, "build/play-video");
const DEVICE_FILE = "/sdcard/convoy-play-video.mp4";
const HANDLE = "bluevan";
let [lat, lng] = [42.3314, -83.0458]; // where friends.js drives (Detroit)

// Where the car draws things on a 1024x768 screen. uiautomator can't read this host's screens, so
// the blue main button is found by its color and each permission is checked with Android itself.
const SHARE = [966, 130], BACK = [55, 124], WHILE_USING = [402, 376], ALL_THE_TIME = [170, 392];

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const adb = (...a) => execFileSync("adb", a, { encoding: "buffer", maxBuffer: 64 << 20, stdio: ["ignore", "pipe", "pipe"] });
const sh = (...a) => adb("shell", ...a).toString().trim();
const tap = ([x, y]) => sh("input", "-d", "0", "tap", String(x), String(y));

async function db(p) {
  const r = await fetch(`http://127.0.0.1:9010/${p}.json?ns=demo-convoy`, { headers: { Authorization: "Bearer owner" } });
  return r.ok ? r.json() : null;
}
async function until(what, ok, ms = 60000) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(500)) { const v = await ok(); if (v) return v; }
  throw new Error(`timed out waiting for ${what}`);
}

/** Middle of the car's blue main button ("Agree", "Get started"), or null if there isn't one. */
function blueButton() {
  const W = 1024, H = 768, x = 100;
  const raw = adb("exec-out", "screencap", ...display); // header, then RGBA rows
  const start = raw.length - W * H * 4;
  if (start < 0) throw new Error(`screencap gave ${raw.length} bytes`);
  let run = 0;
  for (let y = 400; y < 640; y++) {
    const p = start + (y * W + x) * 4;
    const blue = Math.abs(raw[p] - 138) < 24 && Math.abs(raw[p + 1] - 180) < 24 && raw[p + 2] > 220;
    if (blue) run++;
    else if (run >= 50) return [275, y - (run >> 1)];
    else run = 0;
  }
  return null;
}
const allowed = (perm) => new RegExp(`${perm}: granted=true`).test(sh("dumpsys", "package", PKG));
const goHome = () => sh("am", "start", "-n", ACTIVITY, "--es", "scene", "home");
const sharing = async (me) => Object.values((await db(`grants/${me}`)) || {}).some((g) => g && g.state === "active");

/** Tap Share until the location message shows: a tap can get lost while the map refreshes. */
async function share(me) {
  for (let i = 0; i < 4; i++) {
    // Once a share is on, the same button is Stop: never tap it again then.
    if (!(await sharing(me))) tap(SHARE);
    const at = await until("the location message", blueButton, 8000).catch(() => null);
    if (at) { await sleep(700); return at; }
  }
  throw new Error("Share never opened the location message");
}
/** Tap Agree; Android's own screen then covers (or dims) the button. */
async function agreeTo(at) {
  tap(at);
  await until("Android's location prompt", () => !blueButton(), 20000);
  await sleep(1500);
}

let display = [];
function still(name) {
  const png = adb("exec-out", "screencap", ...display, "-p");
  fs.writeFileSync(path.join(OUT, `v3-${name}.png`), png.subarray(Math.max(0, png.indexOf(Buffer.from([0x89, 0x50, 0x4e, 0x47])))));
}

/** A portrait (or other) override on a 1024x768 emulator is lifted for the recording, then put back. */
const restore = [];
async function landscape() {
  const size = sh("wm", "size"), density = sh("wm", "density");
  console.log(`  screen: ${size.replace(/\s+/g, " ")}; ${density.replace(/\s+/g, " ")}`);
  if (/1024x768\s*$/.test(size)) return;
  if (!/Physical size: 1024x768/.test(size)) throw new Error(`Use a 1024x768 landscape Automotive emulator (this one: ${size}).`);
  const s = size.match(/Override size: (\S+)/), d = density.match(/Override density: (\S+)/);
  if (s) { restore.push(["wm", "size", s[1]]); sh("wm", "size", "reset"); }
  if (d) { restore.push(["wm", "density", d[1]]); sh("wm", "density", "reset"); }
  await sleep(8000);
}

async function main() {
  fs.mkdirSync(OUT, { recursive: true });
  fs.rmSync(path.join(OUT, "v3-error.txt"), { force: true });
  await landscape();
  const id = (sh("dumpsys", "SurfaceFlinger", "--display-id").match(/^Display (\d+) \(HWC display 0\)/m) || [])[1];
  if (id) display = ["-d", id];

  try { sh("pm", "uninstall", PKG); } catch {}
  adb("install", APK); // no -g: the prompts are the point
  adb("emu", "geo", "fix", String(lng), String(lat));
  sh("am", "start", "-n", ACTIVITY);
  await sleep(6000);
  let asked = 0;
  await until(`@${HANDLE}`, async () => {
    if (Date.now() - asked > 10000) {
      sh("am", "start", "-n", ACTIVITY, "--es", "scene", "setup", "--es", "handle", HANDLE, "--es", "first", "Michael", "--es", "color", "'#1A73E8'");
      asked = Date.now();
    }
    return db(`handles/${HANDLE}`);
  }, 120000);
  const me = await db(`handles/${HANDLE}`);

  const friends = spawn("node", [FRIENDS, "drive", HANDLE], { stdio: ["ignore", "pipe", "inherit"] });
  let rec, moving, done = false;
  try {
    await new Promise((ok, fail) => {
      friends.stdout.on("data", (d) => { if (/Driving/.test(d)) ok(); });
      friends.on("exit", (c) => fail(new Error(`friends.js stopped (${c})`)));
    });
    execFileSync("node", [FRIENDS, "secure", HANDLE], { stdio: "ignore" });
    const beth = await until("Beth", () => db("handles/beth,rogue"));
    // The first-run welcome screen is still on top: down to the map, before recording.
    goHome();
    await sleep(3000);
    await until("the map (the welcome screen is still up)", async () => {
      if (!blueButton()) return true;
      goHome();
      await sleep(3000);
    }, 45000);
    await sleep(8000);

    const marks = [];
    const t0 = Date.now();
    const mark = (name) => { marks.push({ name, t: (Date.now() - t0) / 1000 }); fs.writeFileSync(path.join(OUT, "v3-marks.json"), JSON.stringify({ marks }, null, 2)); console.log(`  ${((Date.now() - t0) / 1000).toFixed(1)}s ${name}`); };
    rec = spawn("adb", ["shell", "screenrecord", "--bit-rate", "8000000", "--time-limit", "175", ...(id ? ["--display-id", id] : []), DEVICE_FILE], { stdio: "inherit" });
    await sleep(2500);
    mark("home"); await sleep(3500);

    let agree = await share(me);
    mark("disclosure"); still("1-disclosure"); await sleep(9000);
    await agreeTo(agree);
    mark("prompt"); still("2-android-prompt"); await sleep(3000);
    tap(WHILE_USING);
    await until('"While using the app" to be allowed', () => allowed("ACCESS_FINE_LOCATION"), 15000);
    await sleep(5000); // back on the map
    mark("share");
    agree = await share(me);
    mark("disclosure-closed"); still("3-disclosure-when-closed"); await sleep(9000);
    await agreeTo(agree);
    mark("all-the-time"); await sleep(2500);
    tap(ALL_THE_TIME);
    await until('"Allow all the time" to be allowed', () => allowed("ACCESS_BACKGROUND_LOCATION"), 15000);
    await sleep(2000); still("4-allow-all-the-time"); await sleep(1000);
    tap(BACK);
    await until("the share", () => sharing(me));
    await sleep(2000);
    mark("sharing"); still("5-sharing"); await sleep(5000);

    const before = await until("Beth to have this car's position", () => db(`feeds/${beth}/${me}`));
    try { sh("monkey", "-p", MAPS, "-c", "android.intent.category.LAUNCHER", "1"); } catch { sh("input", "keyevent", "KEYCODE_HOME"); }
    await sleep(1500);
    mark("closed");
    moving = setInterval(() => { lat += 0.0004; lng -= 0.0003; try { adb("emu", "geo", "fix", String(lng), String(lat)); } catch {} }, 2000);
    await sleep(5000); still("6-maps-in-front"); await sleep(6000);
    const after = await db(`feeds/${beth}/${me}`);
    if (!after || (after.lat === before.lat && after.lng === before.lng)) throw new Error("Beth's copy of the position didn't move while Maps was in front");
    console.log(`  Beth saw the car move with Convoy closed: ${before.lat},${before.lng} -> ${after.lat},${after.lng}`);

    sh("am", "start", "-n", ACTIVITY);
    await sleep(2000);
    mark("back"); await sleep(3000); still("7-still-sharing"); await sleep(5000);
    mark("end");

    const closed = new Promise((r) => rec.on("exit", r));
    sh("pkill", "-INT", "screenrecord");
    await Promise.race([closed, sleep(10000)]);
    await sleep(1500);
    adb("pull", DEVICE_FILE, path.join(OUT, "v3-raw.mp4"));
    fs.writeFileSync(path.join(OUT, "v3-marks.json"), JSON.stringify({ marks, before, after }, null, 2));
    done = true;
    console.log("Done: build/play-video/v3-raw.mp4");
  } finally {
    clearInterval(moving);
    if (!done) { try { sh("pkill", "-INT", "screenrecord"); } catch {} }
    friends.removeAllListeners("exit");
    friends.kill("SIGINT");
  }
}

function putBack() { for (const c of restore.splice(0)) try { sh(...c); } catch {} }
process.on("SIGINT", () => { putBack(); process.exit(130); });
main().then(() => { putBack(); process.exit(0); }, (e) => {
  const why = `Stopped: ${e.message}\n${e.stderr ? e.stderr.toString() : ""}`;
  try { still("error"); } catch {}
  try { fs.writeFileSync(path.join(OUT, "v3-error.txt"), `${why}\n${e.stack}\n`); } catch {}
  putBack();
  console.error(`\n${why}`);
  process.exit(1);
});
