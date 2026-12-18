"use strict";

/**
 * Database rules checked by the real Realtime Database emulator, with Firebase's
 * @firebase/rules-unit-testing. Runs only under `npm run test:emulator`; skipped otherwise.
 */

const test = require("node:test");
const fs = require("node:fs");
const path = require("node:path");

const host = process.env.FIREBASE_DATABASE_EMULATOR_HOST;

test("database rules in the emulator", { skip: host ? false : "emulator not running (npm run test:emulator)" }, async (t) => {
  const { initializeTestEnvironment, assertFails, assertSucceeds } = require("@firebase/rules-unit-testing");
  const { ref, get, set, query, orderByKey, startAt, endAt, limitToFirst } = require("firebase/database");
  const [hostname, port] = host.split(":");

  const env = await initializeTestEnvironment({
    projectId: "demo-convoy-rules",
    database: {
      host: hostname, port: Number(port),
      rules: fs.readFileSync(path.join(__dirname, "..", "..", "database.rules.json"), "utf8"),
    },
  });
  t.after(() => env.cleanup());

  const NOW = Date.now();
  await env.withSecurityRulesDisabled(async (ctx) => {
    await set(ref(ctx.database(), "/"), {
      devices: {
        uA: { acct: "A", kind: "aaos" }, uA2: { acct: "A", kind: "iphone" },
        uB: { acct: "B", kind: "aaos" }, uC: { acct: "C", kind: "iphone" },
      },
      handles: { antaranfamily: "A" },
      search: { "antaranfamily~A": { a: "A", h: "antaranfamily", f: "Michael", n: 2 }, "michael~A": { a: "A", h: "antaranfamily", f: "Michael", n: 2 } },
      profiles: { A: { handle: "antaranfamily", driverFirst: "Michael", followers: 2, following: 1 } },
      accounts: { A: { handle: "antaranfamily", activeDriver: "d1", createdAt: NOW } },
      vehicle: { A: { make: "Nissan", model: "Rogue", year: 2026 } },
      sessions: { A: { id: "s1", publisher: "uA", source: "car", startedAt: NOW, heartbeatAt: NOW } },
      grants: { A: { B: { state: "active", scope: "drive", sessionId: "s1", expiresAt: NOW + 3600e3 } } },
      feeds: { B: { A: { lat: 42.33, lng: -83.05, ts: NOW, source: "car", expiresAt: NOW + 3600e3 } } },
    });
  });

  const dbAs = (uid) => (uid ? env.authenticatedContext(uid) : env.unauthenticatedContext()).database();
  const read = (uid, p) => get(ref(dbAs(uid), p));
  const write = (uid, p, v) => set(ref(dbAs(uid), p), v);
  const pos = (extra = {}) => ({ lat: 42.34, lng: -83.06, ts: Date.now(), sessionId: "s1", ...extra });

  await t.test("a viewer reads only their own feed", async () => {
    await assertSucceeds(read("uB", "feeds/B/A"));
    await assertFails(read("uC", "feeds/B/A"));
    await assertFails(read("uA", "feeds/B"));
    await assertFails(read(null, "feeds/B/A"));
  });

  await t.test("only the session's publisher writes positions, for the current session", async () => {
    await assertSucceeds(write("uA", "publish/A", pos()));
    await assertFails(write("uA2", "publish/A", pos()));
    await assertFails(write("uB", "publish/A", pos()));
    await assertFails(write("uA", "publish/A", pos({ sessionId: "old" })));
    await assertFails(write("uA", "publish/A", pos({ lat: 91 })));
    await assertFails(write("uA", "publish/A", pos({ note: "hi" })));
    await assertSucceeds(write("uA", "publish/A", pos({ ts: Date.now() + 5 * 60e3 }))); // a car clock running ahead is accepted
  });

  await t.test("published positions are readable only by the car's own devices", async () => {
    await assertSucceeds(read("uA2", "publish/A"));
    await assertFails(read("uB", "publish/A"));
  });

  await t.test("search: bounded prefix queries only", async () => {
    const q = (uid, n) => get(query(ref(dbAs(uid), "search"), orderByKey(), startAt("mi"), endAt("mi\uf8ff"), limitToFirst(n)));
    const snap = await assertSucceeds(q("uC", 20));
    if (!snap.child("michael~A").exists()) throw new Error("prefix query returned nothing");
    await assertFails(q("uC", 500));
    await assertFails(q(null, 20));
    await assertFails(read("uC", "search"));
    await assertFails(write("uC", "search/x~C", { a: "C", h: "x" }));
  });

  await t.test("knowing a handle grants nothing private", async () => {
    await assertFails(read("uC", "handles/antaranfamily"));
    await assertSucceeds(read("uC", "profiles/A"));
    for (const p of ["accounts/A", "vehicle/A", "sessions/A", "grants/A"]) {
      await assertFails(read("uC", p));
      await assertSucceeds(read("uA2", p));
    }
  });

  await t.test("clients can't write identity, follows, grants or feeds", async () => {
    await assertFails(write("uC", "handles/taken", "C"));
    await assertFails(write("uC", "follows/C/B", NOW));
    await assertFails(write("uA", "grants/A/C", { state: "active" }));
    await assertFails(write("uC", "devices/uC", { acct: "A" }));
    await assertFails(write("uB", "feeds/B/A", { lat: 1, lng: 1, ts: NOW }));
  });
});
