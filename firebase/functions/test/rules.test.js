"use strict";

/**
 * Database rules for the new paths, checked with an offline rules evaluator (targaryen).
 * It reads database.rules.json directly; the Firebase emulator (npm run test:emulator on a
 * machine that can download it) is the final check.
 */

const test = require("node:test");
const assert = require("node:assert/strict");
const path = require("node:path");
const targaryen = require("targaryen");

const rules = require(path.join(__dirname, "..", "..", "database.rules.json"));
const NOW = Date.UTC(2026, 11, 15, 12, 0, 0);

// Car A (devices uA, uA2) shares with B. C follows A but has no grant. uX has no account.
const data = {
  devices: {
    uA: { acct: "A", kind: "aaos" }, uA2: { acct: "A", kind: "iphone" },
    uB: { acct: "B", kind: "aaos" }, uC: { acct: "C", kind: "iphone" },
  },
  handles: { antaranfamily: "A", bobsride: "B" },
  profiles: { A: { handle: "antaranfamily", driverFirst: "Michael", followers: 2, following: 1 } },
  accounts: { A: { handle: "antaranfamily", activeDriver: "d1", createdAt: NOW } },
  vehicle: { A: { make: "Nissan", model: "Rogue", year: 2026 } },
  drivers: { A: { d1: { first: "Michael", last: "Antaran" } } },
  follows: { C: { A: NOW }, A: { B: NOW }, B: { A: NOW } },
  sessions: { A: { id: "s1", publisher: "uA", source: "car", startedAt: NOW, heartbeatAt: NOW } },
  grants: { A: { B: { state: "active", scope: "drive", sessionId: "s1", expiresAt: NOW + 3600e3 } } },
  publish: { A: { lat: 42.33, lng: -83.05, ts: NOW, sessionId: "s1" } },
  feeds: { B: { A: { lat: 42.33, lng: -83.05, ts: NOW, source: "car", expiresAt: NOW + 3600e3 } } },
};

const db = targaryen.database(rules, data, NOW);
const as = (uid) => db.as(uid ? { uid, provider: "anonymous" } : null);
const canRead = (uid, p) => as(uid).read(p, NOW).allowed;
const canWrite = (uid, p, v) => as(uid).write(p, v, undefined, NOW).allowed;
const pos = (extra = {}) => ({ lat: 42.34, lng: -83.06, ts: NOW, sessionId: "s1", ...extra });

test("a viewer reads only their own feed", () => {
  assert.equal(canRead("uB", "/feeds/B/A"), true);
  assert.equal(canRead("uC", "/feeds/B/A"), false, "a follower without a grant sees nothing");
  assert.equal(canRead("uC", "/feeds/B"), false);
  assert.equal(canRead("uA", "/feeds/B"), false, "the sharer can't read the viewer's feed");
  assert.equal(canRead("uX", "/feeds/B/A"), false);
  assert.equal(canRead(null, "/feeds/B/A"), false);
});

test("no one but the car's own devices reads its published position", () => {
  assert.equal(canRead("uA2", "/publish/A"), true);
  assert.equal(canRead("uB", "/publish/A"), false, "even an active viewer reads the feed, not publish");
  assert.equal(canRead("uC", "/publish/A"), false);
});

test("feeds are written only by the server", () => {
  assert.equal(canWrite("uB", "/feeds/B/A", { lat: 1, lng: 1, ts: NOW }), false);
  assert.equal(canWrite("uA", "/feeds/C/A", { lat: 1, lng: 1, ts: NOW }), false);
});

test("only the session's publisher device writes positions, for the current session", () => {
  assert.equal(canWrite("uA", "/publish/A", pos()), true);
  assert.equal(canWrite("uA2", "/publish/A", pos()), false, "a second linked device can't publish");
  assert.equal(canWrite("uB", "/publish/A", pos()), false);
  assert.equal(canWrite("uA", "/publish/A", pos({ sessionId: "old" })), false);
  assert.equal(canWrite("uB", "/publish/B", pos()), false, "no session, no publishing");
});

test("positions are validated", () => {
  assert.equal(canWrite("uA", "/publish/A", pos({ lat: 91 })), false);
  assert.equal(canWrite("uA", "/publish/A", pos({ lng: "x" })), false);
  assert.equal(canWrite("uA", "/publish/A", pos({ ts: NOW + 5 * 60e3 })), true, "a car clock running ahead is accepted; the server corrects the time");
  assert.equal(canWrite("uA", "/publish/A", pos({ acc: 12 })), true);
  assert.equal(canWrite("uA", "/publish/A", pos({ note: "hi" })), false, "no extra fields");
  assert.equal(canWrite("uA", "/publish/A", null), true, "the publisher can clear it");
});

test("knowing a handle grants nothing private", () => {
  assert.equal(canRead("uC", "/handles"), false);
  assert.equal(canRead("uC", "/handles/antaranfamily"), false);
  assert.equal(canRead("uC", "/profiles/A"), true, "the public profile is @name, first name and counts");
  for (const p of ["/accounts/A", "/vehicle/A", "/drivers/A", "/sessions/A", "/grants/A", "/follows/A", "/accountDevices/A"]) {
    assert.equal(canRead("uC", p), false, p);
    assert.equal(canRead("uA2", p), true, `${p} is readable by the car's own devices`);
  }
  assert.equal(canRead("uC", "/devices/uA"), false);
});

test("clients can't write identity, follows or grants directly", () => {
  assert.equal(canWrite("uC", "/handles/taken", "C"), false);
  assert.equal(canWrite("uC", "/profiles/C/followers", 1000), false);
  assert.equal(canWrite("uC", "/follows/C/B", NOW), false);
  assert.equal(canWrite("uA", "/grants/A/C", { state: "active" }), false);
  assert.equal(canWrite("uC", "/devices/uC", { acct: "A" }), false, "a device can't attach itself to another car");
  assert.equal(canWrite("uA", "/sessions/A/publisher", "uA2"), false);
});

test("the search index is read only through a bounded prefix query and never written by apps", () => {
  assert.equal(canRead("uC", "/search"), false, "no dumping the whole index");
  assert.equal(canRead(null, "/search"), false);
  assert.equal(canWrite("uC", "/search/mallory~C", { a: "C", h: "mallory" }), false);
  assert.equal(canRead("uC", "/meta"), false);
});

test("secure codes, phone numbers and released accounts are server only", () => {
  for (const p of ["/secureCodes", "/secureCodes/ABCD2345", "/phones", "/phones/p15551234567", "/releasedAccounts"]) {
    assert.equal(canRead("uA", p), false, p);
    assert.equal(canWrite("uA", p, { acct: "A" }), false, p);
  }
});

test("a car's own device writes its share request; no one else can, and results are server only", () => {
  const req = (extra = {}) => ({ id: "r1", uid: "uA", action: "start", ts: NOW, recipients: { 0: "B" }, ...extra });
  assert.equal(canWrite("uA", "/shareRequests/A", req()), true);
  assert.equal(canWrite("uA2", "/shareRequests/A", req({ uid: "uA2" })), true, "any of the car's devices");
  assert.equal(canWrite("uA2", "/shareRequests/A", req()), false, "uid must be the writer");
  assert.equal(canWrite("uB", "/shareRequests/A", req({ uid: "uB" })), false, "not another car");
  assert.equal(canWrite("uA", "/shareRequests/A", req({ action: "hack" })), false);
  assert.equal(canWrite("uA", "/shareRequests/A", req({ extra: 1 })), false);
  assert.equal(canWrite("uA", "/shareRequests/A", req({ scope: "open" })), true, "on until stopped");
  assert.equal(canWrite("uA", "/shareRequests/A", req({ scope: "hour" })), false);
  assert.equal(canRead("uA2", "/shareResults/A"), true);
  assert.equal(canRead("uB", "/shareResults/A"), false);
  assert.equal(canWrite("uA", "/shareResults/A", { id: "r1" }), false);
});

test("each car device writes only its own health report; nobody reads it but the server", () => {
  assert.equal(canWrite("uA", "/diag/A/uA", { at: NOW, online: true }), true);
  assert.equal(canWrite("uA", "/diag/A/uA2", { at: NOW }), false, "not another device's report");
  assert.equal(canWrite("uB", "/diag/A/uB", { at: NOW }), false, "not another car's account");
  assert.equal(canRead("uA", "/diag/A/uA"), false);
  assert.equal(canRead("uB", "/diag/A"), false);
});

test("a phone writes only its own wake address, and nobody reads it", () => {
  assert.equal(canWrite("uA", "/wakeTokens/uA/abc", true), true);
  assert.equal(canWrite("uB", "/wakeTokens/uA/abc", true), false);
  assert.equal(canRead("uA", "/wakeTokens/uA/abc"), false);
  assert.equal(canRead("uA", "/wakes/A"), false);
  assert.equal(canWrite("uA", "/wakes/A", 1), false);
});
