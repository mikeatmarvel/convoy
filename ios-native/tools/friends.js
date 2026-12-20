#!/usr/bin/env node
"use strict";
/**
 * Simulated Convoy people for local runs (Firebase emulators only; see emulators.sh).
 *
 *   node friends.js drive <handle>      Beth (a car) and Sam (a phone) follow <handle>, share with
 *                                       them and drive around; Nina asks to connect
 *                                       and offers to share. Lena says yes to <handle> a few
 *                                       seconds after being added.
 *                                       Ctrl-C ends their sharing.
 *   node friends.js clear               empties the local database
 *   node friends.js secure <handle>     marks an @name as secured
 *   node friends.js expire <handle>     makes every share <handle> is part of run out now
 *   node friends.js phone-codes         shows the text-message codes "sent" by the Auth emulator
 */
const path = require("path");
const mods = path.resolve(__dirname, "../../firebase/functions/node_modules");
const need = (m) => require(require.resolve(m, { paths: [mods] }));

const PROJECT = "demo-convoy";
const HOST = "127.0.0.1", AUTH = 9109, DB = 9010, FN = 5011;
const NS = PROJECT; // where firebase-tools 15 points functions for a demo project
const center = (process.env.CENTER || "42.3314,-83.0458").split(",").map(Number); // Detroit

/** The emulator's admin access: plain REST with the "owner" token, which only an emulator accepts. */
async function admin(method, p, body) {
  const r = await fetch(`http://${HOST}:${DB}/${p}.json?ns=${NS}`, {
    method, headers: { Authorization: "Bearer owner" }, body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!r.ok) throw new Error(`${method} ${p}: ${r.status} ${await r.text()}`);
  return r.json();
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(p, ok, ms = 120000) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(300)) {
    const v = await admin("GET", p);
    if (ok(v)) return v;
  }
  throw new Error(`timed out waiting for ${p}`);
}
const key = (handle) => handle.replace(/^@/, "").replace(/\./g, ","); // as the server stores it
const acctOf = (handle) => until(`handles/${key(handle)}`, Boolean);

async function person(handle, firstName, kind, color) {
  const { initializeApp } = need("firebase/app");
  const { getAuth, connectAuthEmulator, signInAnonymously } = need("firebase/auth");
  const db = need("firebase/database");
  const { getFunctions, connectFunctionsEmulator, httpsCallable } = need("firebase/functions");
  const app = initializeApp({ apiKey: "fake", projectId: PROJECT, databaseURL: `http://${HOST}:${DB}?ns=${NS}` }, handle);
  const auth = getAuth(app);
  connectAuthEmulator(auth, `http://${HOST}:${AUTH}`, { disableWarnings: true });
  const d = db.getDatabase(app);
  db.connectDatabaseEmulator(d, HOST, DB);
  const fns = getFunctions(app);
  connectFunctionsEmulator(fns, HOST, FN);
  const { user } = await signInAnonymously(auth);
  const call = async (n, data = {}) => (await httpsCallable(fns, n)(data)).data;
  const old = await admin("GET", `handles/${key(handle)}`);
  if (old) await admin("PATCH", "", { [`handles/${key(handle)}`]: null, [`profiles/${old}`]: null, [`accounts/${old}`]: null, [`sessions/${old}`]: null });
  const { acct } = await call("createAccount", { handle, firstName, kind });
  await call("setColor", { color });
  await admin("PATCH", `accounts/${acct}`, { securedAt: Date.now(), secureBy: null });
  return {
    handle, acct, call,
    async share(to) {
      const r = await call("startShare", { recipients: [to], scope: "open" });
      this.session = r.sessionId;
      return r.results[to];
    },
    put: function (lat, lng) {
      return db.set(db.ref(d, `publish/${acct}`), { lat, lng, acc: 5, ts: Date.now(), sessionId: this.session });
    },
    stop: () => call("stopShare"),
  };
}

const cmds = {
  async clear() { await admin("PUT", "", null); console.log("Local database emptied."); },

  async secure(handle) {
    const a = await acctOf(handle);
    await admin("PATCH", `accounts/${a}`, { securedAt: Date.now(), secureBy: null });
    console.log(`@${handle} secured.`);
  },

  async expire(handle) {
    const me = await acctOf(handle);
    const past = Date.now() - 1000;
    const updates = {};
    const grants = (await admin("GET", "grants")) || {};
    for (const [owner, by] of Object.entries(grants)) for (const [viewer, g] of Object.entries(by)) {
      if ((owner !== me && viewer !== me) || g.state !== "active") continue;
      updates[`grants/${owner}/${viewer}/expiresAt`] = past;
      updates[`incoming/${viewer}/${owner}/expiresAt`] = past;
      if (await admin("GET", `feeds/${viewer}/${owner}`)) updates[`feeds/${viewer}/${owner}/expiresAt`] = past;
    }
    await admin("PATCH", "", updates);
    console.log(`Ran out: ${Object.keys(updates).filter((k) => k.startsWith("grants/")).length} shares.`);
  },

  async "phone-codes"() {
    const r = await (await fetch(`http://${HOST}:${AUTH}/emulator/v1/projects/${PROJECT}/verificationCodes`)).json();
    for (const c of r.verificationCodes || []) console.log(c.phoneNumber, c.code);
  },

  async drive(handle) {
    const me = await acctOf(handle);
    const beth = await person("beth.rogue", "Beth", "aaos", "#E52592");
    const sam = await person("samdrives", "Sam", "iphone", "#188038");
    const nina = await person("nina_r", "Nina", "aaos", "#9334E6");
    const lena = await person("lena.k", "Lena", "iphone", "#12B5CB");
    await nina.call("follow", { acct: me });
    for (const p of [beth, sam]) {
      await p.call("follow", { acct: me });
      // The connection needs both directions; here the other side is filled in for them.
      const t = Date.now();
      await admin("PATCH", "", { [`follows/${me}/${p.acct}`]: t, [`followers/${p.acct}/${me}`]: t });
    }
    console.log("Beth:", await beth.share(me), "· Sam:", await sam.share(me), "· Nina:", await nina.share(me));
    let n = 0;
    const move = async () => {
      const a = (n++ * Math.PI) / 120;
      await beth.put(center[0] + 0.012 * Math.cos(a), center[1] + 0.018 * Math.sin(a)).catch((e) => console.log("Beth:", e.code));
      await sam.put(center[0] - 0.02 + 0.004 * Math.sin(2 * a), center[1] - 0.025 + 0.006 * Math.cos(a)).catch((e) => console.log("Sam:", e.code));
      await nina.put(center[0] + 0.03, center[1] + 0.01).catch(() => {});
    };
    await move();
    const yes = setInterval(async () => {
      if (!(await admin("GET", `follows/${me}/${lena.acct}`)) || (await admin("GET", `follows/${lena.acct}/${me}`))) return;
      await sleep(5000);
      await lena.call("follow", { acct: me });
      if ((await admin("GET", `grants/${me}/${lena.acct}/state`)) === "invited") await lena.call("acceptInvite", { owner: me });
      console.log("Lena said yes.");
    }, 1000);
    const timer = setInterval(move, 3000);
    console.log("Driving. Ctrl-C to stop.");
    const end = async () => { clearInterval(timer); clearInterval(yes); await Promise.all([beth, sam, nina].map((p) => p.stop().catch(() => {}))); process.exit(0); };
    process.on("SIGINT", end);
    process.on("SIGTERM", end);
    await new Promise(() => {});
  },
};

const [cmd, arg] = process.argv.slice(2);
if (!cmds[cmd]) { console.log(require("fs").readFileSync(__filename, "utf8").split("*/")[0].split("/**")[1]); process.exit(1); }
cmds[cmd](arg).then(() => process.exit(0), (e) => { console.error(e.message); process.exit(1); });
