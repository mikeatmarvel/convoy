"use strict";

/**
 * End-to-end regression against the Firebase emulators: real database rules, real triggers
 * (onShareRequest, onPublish, onProfile) and real callables, driven the way the car app drives
 * them. Two simulated cars (Alpha, Beta) plus an outsider (Gamma).
 *
 *   cd firebase/functions && npm run test:e2e
 *
 * Covers: create @name, change name, pick pin color, search index, follow and connection,
 * instant share (play) and its answer, position fan-out with a wrong car clock, who can read
 * what, the health report, stop, and securing an @name with a verified phone.
 * Prints timings so slowdowns show up as regressions too.
 */

const test = require("node:test");
const assert = require("node:assert/strict");

const DB_HOST = process.env.FIREBASE_DATABASE_EMULATOR_HOST;
const AUTH_HOST = process.env.FIREBASE_AUTH_EMULATOR_HOST;
const PROJECT = process.env.GCLOUD_PROJECT || "demo-convoy";
const NS = `${PROJECT}-default-rtdb`;
const FN_HOST = process.env.FUNCTIONS_EMULATOR_HOST || "127.0.0.1:5001";
const skip = DB_HOST && AUTH_HOST ? false : "emulators not running (npm run test:e2e)";

test("Convoy end to end", { skip, timeout: 180_000 }, async (t) => {
  const { initializeApp, deleteApp } = require("firebase/app");
  const { getAuth, connectAuthEmulator, signInAnonymously } = require("firebase/auth");
  const db = require("firebase/database");
  const { getFunctions, connectFunctionsEmulator, httpsCallable } = require("firebase/functions");
  const admin = require("firebase-admin");

  const adminApp = admin.initializeApp({ projectId: PROJECT, databaseURL: `http://${DB_HOST}?ns=${NS}` }, "e2e-admin");
  const adb = adminApp.database();
  await adb.ref().set(null); // a clean database each run

  const timings = [];
  const time = async (label, fn) => {
    const t0 = Date.now();
    const r = await fn();
    timings.push(`${label}: ${Date.now() - t0} ms`);
    return r;
  };
  /** Waits until admin sees [check] true at [path]; returns the value. */
  async function until(path, check, ms = 20_000) {
    const end = Date.now() + ms;
    for (;;) {
      const v = (await adb.ref(path).get()).val();
      if (check(v)) return v;
      if (Date.now() > end) throw new Error(`timed out waiting on ${path} (last: ${JSON.stringify(v)})`);
      await new Promise((r) => setTimeout(r, 150));
    }
  }

  /** A simulated car: its own Firebase app, anonymous sign-in, database and callables. */
  async function makeCar(name) {
    const app = initializeApp({ apiKey: "fake", projectId: PROJECT, databaseURL: `http://${DB_HOST}?ns=${NS}` }, name);
    const auth = getAuth(app);
    connectAuthEmulator(auth, `http://${AUTH_HOST}`, { disableWarnings: true });
    const d = db.getDatabase(app);
    const [h, p] = DB_HOST.split(":");
    db.connectDatabaseEmulator(d, h, Number(p));
    const fns = getFunctions(app);
    const [fh, fp] = FN_HOST.split(":");
    connectFunctionsEmulator(fns, fh, Number(fp));
    const { user } = await signInAnonymously(auth);
    const call = async (fn, data) => (await httpsCallable(fns, fn)(data || {})).data;
    return { name, app, auth, db: d, uid: user.uid, call };
  }

  const alpha = await makeCar("alpha");
  const beta = await makeCar("beta");
  const gamma = await makeCar("gamma");
  t.after(async () => {
    for (const c of [alpha, beta, gamma]) await deleteApp(c.app).catch(() => {});
    await adminApp.delete().catch(() => {});
    console.log("# timings\n# " + timings.join("\n# "));
  });

  await t.test("create an @name (checked, claimed once)", async () => {
    assert.equal((await alpha.call("checkHandle", { handle: "E2E.Alpha" })).available, true);
    const a = await time("createAccount", () => alpha.call("createAccount", { handle: "e2e.alpha", firstName: "Al", lastName: "Pha", kind: "aaos" }));
    alpha.acct = a.acct;
    beta.acct = (await beta.call("createAccount", { handle: "e2ebeta", firstName: "Bea", kind: "aaos" })).acct;
    gamma.acct = (await gamma.call("createAccount", { handle: "e2egamma", kind: "aaos" })).acct;
    await assert.rejects(gamma.call("createAccount", { handle: "e2e.alpha", kind: "aaos" }), /already|taken|has an/i);
    assert.equal((await alpha.call("checkHandle", { handle: "e2e.alpha" })).available, false);
    const acc = await until(`accounts/${alpha.acct}`, (v) => !!v);
    assert.ok(acc.secureBy > Date.now(), "a new @name gets its 10-minute window");
  });

  await t.test("change the name; only the first name is public", async () => {
    await alpha.call("setName", { firstName: "Alfred", lastName: "Secret" });
    const prof = await until(`profiles/${alpha.acct}`, (v) => v && v.driverFirst === "Alfred");
    assert.ok(!JSON.stringify(prof).includes("Secret"));
    const theirView = (await db.get(db.ref(beta.db, `profiles/${alpha.acct}`))).val();
    assert.equal(theirView.driverFirst, "Alfred");
    await assert.rejects(db.get(db.ref(beta.db, `drivers/${alpha.acct}`)), /permission/i, "last name stays private");
  });

  await t.test("pick a pin color (palette only)", async () => {
    assert.equal((await alpha.call("setColor", { color: "#e52592" })).color, "#E52592");
    await until(`profiles/${alpha.acct}/color`, (v) => v === "#E52592");
    await assert.rejects(alpha.call("setColor", { color: "#000000" }));
  });

  await t.test("search: prefix lookup straight on the index, by @name, part and first name", async () => {
    const q = (text, n = 20) => db.get(db.query(db.ref(beta.db, "search"), db.orderByKey(), db.startAt(text), db.endAt(text + "\uf8ff"), db.limitToFirst(n)));
    const byHandle = await time("search (direct index)", () => until("search", (v) => v && Object.keys(v).some((k) => k.startsWith("e2e,alpha~")), 15_000).then(() => q("e2e")));
    const hits = Object.values(byHandle.val() || {}).map((h) => h.h);
    assert.ok(hits.includes("e2e.alpha") && hits.includes("e2ebeta"));
    assert.ok(Object.values((await q("alfred")).val() || {}).some((h) => h.a === alpha.acct), "first name finds them");
    assert.ok(Object.values((await q("alpha")).val() || {}).some((h) => h.a === alpha.acct), "part after the dot finds them");
    await assert.rejects(q("e", 500), /permission/i, "no dumping the index");
  });

  await t.test("follow both ways makes a connection", async () => {
    await time("follow", () => alpha.call("follow", { acct: beta.acct }));
    const r = await beta.call("follow", { acct: alpha.acct });
    assert.equal(r.connected, true);
    await until(`profiles/${beta.acct}/followers`, (v) => v === 1);
  });

  let sessionId;
  await t.test("play: a share request is answered and starts the drive", async () => {
    const id = `req-${Date.now()}`;
    const answer = await time("play → server answered", async () => {
      await db.set(db.ref(alpha.db, `shareRequests/${alpha.acct}`), { id, uid: alpha.uid, action: "start", scope: "open", ts: Date.now(), recipients: { 0: beta.acct } });
      return until(`shareResults/${alpha.acct}`, (v) => v && v.id === id);
    });
    assert.equal(answer.error, undefined);
    assert.equal(answer.results[beta.acct], "active");
    const s = await until(`sessions/${alpha.acct}`, (v) => !!v);
    assert.equal(s.publisher, alpha.uid);
    sessionId = s.id;
    await assert.rejects(
      db.set(db.ref(gamma.db, `shareRequests/${alpha.acct}`), { id: "x", uid: gamma.uid, action: "start", ts: Date.now() }),
      /permission/i, "another car can't start someone's share",
    );
  });

  await t.test("positions reach the viewer, even from a car whose clock is 2 hours fast", async () => {
    const fast = Date.now() + 2 * 3600e3;
    const feed = await time("position → viewer's feed", async () => {
      await db.set(db.ref(alpha.db, `publish/${alpha.acct}`), { lat: 42.33, lng: -83.05, acc: 5, ts: fast, sessionId });
      return until(`feeds/${beta.acct}/${alpha.acct}`, (v) => v && v.lat === 42.33);
    });
    assert.ok(Math.abs(feed.ts - Date.now()) < 60e3, "server time used for a car clock that's way off");
    assert.equal((await db.get(db.ref(beta.db, `feeds/${beta.acct}/${alpha.acct}`))).val().lat, 42.33, "the viewer reads it");
    await assert.rejects(db.get(db.ref(gamma.db, `feeds/${beta.acct}`)), /permission/i, "nobody else does");
    await assert.rejects(db.get(db.ref(beta.db, `publish/${alpha.acct}`)), /permission/i);
  });

  await t.test("health report: written by the car, read only by the server", async () => {
    await db.set(db.ref(alpha.db, `diag/${alpha.acct}/${alpha.uid}`), { at: Date.now(), online: true, connection: "ONLINE" });
    await assert.rejects(db.set(db.ref(alpha.db, `diag/${alpha.acct}/${beta.uid}`), { at: 1 }), /permission/i);
    await assert.rejects(db.get(db.ref(alpha.db, `diag/${alpha.acct}`)), /permission/i);
  });

  await t.test("stop ends the drive and removes every copy of the position", async () => {
    const id = `req-stop-${Date.now()}`;
    await time("stop → server answered", async () => {
      await db.set(db.ref(alpha.db, `shareRequests/${alpha.acct}`), { id, uid: alpha.uid, action: "stop", ts: Date.now() });
      return until(`shareResults/${alpha.acct}`, (v) => v && v.id === id);
    });
    await until(`sessions/${alpha.acct}`, (v) => v === null);
    await until(`feeds/${beta.acct}/${alpha.acct}`, (v) => v === null);
  });

  await t.test("secure the @name with a verified phone", async () => {
    const { code, url } = await alpha.call("startSecure");
    assert.match(code, /^[A-Z2-9]{8}$/);
    assert.ok(url.endsWith(code));
    const idToken = await phoneSignIn("+15555550123");
    const res = await fetch(`http://${FN_HOST}/${PROJECT}/us-central1/completeSecure`, {
      method: "POST", headers: { "Content-Type": "application/json", Authorization: `Bearer ${idToken}` },
      body: JSON.stringify({ data: { code } }),
    });
    assert.equal(res.status, 200, await res.clone().text());
    assert.equal((await res.json()).result.handle, "e2e.alpha");
    const acc = await until(`accounts/${alpha.acct}`, (v) => v && v.securedAt);
    assert.equal(acc.secureBy, undefined);
  });

  await t.test("delete accounts: the number's sign-in goes too, unless the phone app uses it", async () => {
    const { users } = await adminApp.auth().getUsers([{ phoneNumber: "+15555550123" }]);
    assert.equal(users.length, 1);
    await alpha.call("deleteAccount");
    await until(`accounts/${alpha.acct}`, (v) => v === null);
    await until("search", (v) => !Object.keys(v || {}).some((k) => k.endsWith(`~${alpha.acct}`)));
    assert.ok(!JSON.stringify((await adb.ref().get()).val()).includes(alpha.acct), "nothing about it is left");
    assert.equal((await adminApp.auth().getUsers([{ phoneNumber: "+15555550123" }])).users.length, 0);

    const { code } = await beta.call("startSecure");
    const idToken = await phoneSignIn("+15555550124");
    await fetch(`http://${FN_HOST}/${PROJECT}/us-central1/completeSecure`, {
      method: "POST", headers: { "Content-Type": "application/json", Authorization: `Bearer ${idToken}` }, body: JSON.stringify({ data: { code } }),
    });
    const other = await adminApp.auth().getUserByPhoneNumber("+15555550124");
    await adb.ref(`users/${other.uid}/name`).set("Bea"); // also signed in to the phone app
    await beta.call("deleteAccount");
    assert.equal((await adb.ref(`accounts/${beta.acct}`).get()).val(), null);
    assert.ok(await adminApp.auth().getUserByPhoneNumber("+15555550124"));
  });

  /** Signs in with a phone number on the Auth emulator (codes are read from the emulator). */
  async function phoneSignIn(phoneNumber) {
    const base = `http://${AUTH_HOST}/identitytoolkit.googleapis.com/v1`;
    const post = async (path, body) => (await fetch(`${base}/${path}?key=fake`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })).json();
    const { sessionInfo } = await post("accounts:sendVerificationCode", { phoneNumber, recaptchaToken: "ignored" });
    const codes = await (await fetch(`http://${AUTH_HOST}/emulator/v1/projects/${PROJECT}/verificationCodes`)).json();
    const sms = codes.verificationCodes.filter((c) => c.sessionInfo === sessionInfo).pop().code;
    const r = await post("accounts:signInWithPhoneNumber", { sessionInfo, code: sms });
    if (!r.idToken) throw new Error("phone sign-in failed: " + JSON.stringify(r));
    return r.idToken;
  }
});
