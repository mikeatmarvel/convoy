"use strict";

/**
 * Backend slice: create identity → find → follow → share this drive → view → stop.
 * Runs against the in-memory database (test/fakeDb.js) with a fake clock.
 */

const test = require("node:test");
const assert = require("node:assert/strict");
const { makeTestDb, closeTestDb, usingEmulator } = require("./testDb");
const { makeCore, LIMITS } = require("../convoy/core");
const { normalizeHandle } = require("../convoy/handles");

const MIN = 60 * 1000;

test.after(closeTestDb);
test("database under test", () => console.log(usingEmulator ? "# Realtime Database emulator" : "# in-memory database"));

async function setup() {
  const db = await makeTestDb();
  const clock = { t: Date.UTC(2026, 11, 15, 12, 0, 0) };
  let n = 0;
  const core = makeCore({ db, now: () => clock.t, newId: () => `id${String(++n).padStart(4, "0")}` });
  return { db, clock, core };
}

/** A car with an account. Pass db to mark it secured, so long-running tests aren't released by the sweep. */
async function car(core, uid, handle, firstName, kind = "aaos", { db = null } = {}) {
  const { acct } = await core.createAccount(uid, { handle, firstName, lastName: "X", kind });
  if (db) await db.ref(`accounts/${acct}`).update({ securedAt: 1, secureBy: null });
  return acct;
}

/** Three cars: A and B follow each other (connection); C follows A only. */
async function threeCars() {
  const env = await setup();
  const { core } = env;
  const { db } = env;
  const A = await car(core, "uA", "antaranfamily", "Michael", "aaos", { db });
  const B = await car(core, "uB", "bobsride", "Bob", "aaos", { db });
  const C = await car(core, "uC", "carol.car", "Carol", "iphone", { db });
  await core.follow("uA", B);
  await core.follow("uB", A);
  await core.follow("uC", A);
  return { ...env, A, B, C };
}

const publish = (db, acct, sessionId, t, lat = 42.33, lng = -83.05) =>
  db.ref(`publish/${acct}`).set({ lat, lng, ts: t, sessionId });

// ---- Handles ---------------------------------------------------------------------------------

test("handles are normalized and validated", () => {
  assert.deepEqual(normalizeHandle("  @Antaran.Family "), { ok: true, handle: "antaran.family" });
  assert.equal(normalizeHandle("ab").reason, "too-short");
  assert.equal(normalizeHandle("a".repeat(21)).reason, "too-long");
  assert.equal(normalizeHandle("bad-name").reason, "characters");
  assert.equal(normalizeHandle("émile").reason, "characters");
  assert.equal(normalizeHandle(".lead").reason, "dots");
  assert.equal(normalizeHandle("trail.").reason, "dots");
  assert.equal(normalizeHandle("a..b").reason, "dots");
  assert.equal(normalizeHandle("Convoy").reason, "reserved");
  assert.equal(normalizeHandle("con_voy").reason, "reserved");
});

test("two devices racing for the same @name: exactly one wins", async () => {
  const { core, db } = await setup();
  const results = await Promise.allSettled([
    core.createAccount("u1", { handle: "@Antaran.Family", firstName: "Michael" }),
    core.createAccount("u2", { handle: "antaran.family", firstName: "Maria" }),
  ]);
  const ok = results.filter((r) => r.status === "fulfilled");
  const failed = results.filter((r) => r.status === "rejected");
  assert.equal(ok.length, 1);
  assert.equal(failed.length, 1);
  assert.equal(failed[0].reason.reason, "taken");
  // The loser's device is left without an account, so it can try another @name.
  const winner = (await db.dump("devices/u1")) ? "u1" : "u2";
  const loser = winner === "u1" ? "u2" : "u1";
  assert.equal((await db.dump(`devices/${loser}`)), null);
  assert.equal((await db.dump(`devices/${winner}/acct`)), ok[0].value.acct);
  assert.equal((await db.dump("handles/antaran,family")), ok[0].value.acct);
});

test("one device can't make a second account", async () => {
  const { core } = await setup();
  await core.createAccount("u1", { handle: "first.one", firstName: "M" });
  await assert.rejects(core.createAccount("u1", { handle: "second.one", firstName: "M" }), { reason: "has-account" });
  assert.equal((await core.checkHandle("second.one")).available, true);
});

test("availability check reports taken and invalid names", async () => {
  const { core } = await setup();
  await car(core, "u1", "antaranfamily", "Michael");
  assert.deepEqual(await core.checkHandle("@AntaranFamily"), { available: false, handle: "antaranfamily", reason: "taken" });
  assert.equal((await core.checkHandle("x")).reason, "too-short");
  assert.equal((await core.checkHandle("newcar")).available, true);
});

test("the account ID is permanent and separate from the @name; vehicle and last name stay private", async () => {
  const { core, db } = await setup();
  const r = await core.createAccount("u1", {
    handle: "antaranfamily", firstName: "Michael", lastName: "Antaran",
    vehicle: { make: "Nissan", model: "Rogue", year: 2026, source: "car" },
  });
  assert.notEqual(r.acct, "antaranfamily");
  assert.deepEqual((await db.dump(`profiles/${r.acct}`)), { handle: "antaranfamily", driverFirst: "Michael", followers: 0, following: 0 });
  assert.equal((await db.dump(`vehicle/${r.acct}`)).model, "Rogue");
  assert.equal((await db.dump(`drivers/${r.acct}/${r.driverId}`)).last, "Antaran");
});

// ---- Following -------------------------------------------------------------------------------

test("search finds cars by @name prefix, with follow state and no private data", async () => {
  const { core, A, B } = await threeCars();
  const res = await core.searchHandle("uC", "@Bo");
  assert.deepEqual(res.map((r) => r.handle), ["bobsride"]);
  assert.deepEqual(Object.keys(res[0]).sort(), ["acct", "driverFirst", "followers", "following", "followsYou", "handle"]);
  assert.equal(res[0].acct, B);
  const self = await core.searchHandle("uA", "antar");
  assert.equal(self.length, 0, "you don't find yourself");
  assert.equal((await core.searchHandle("uC", "a")).length, 0, "one character is too short");
  assert.ok(A);
});

test("follow counts and connections", async () => {
  const { core, db, A, B, C } = await threeCars();
  assert.equal((await db.dump(`profiles/${A}/followers`)), 2);
  assert.equal((await db.dump(`profiles/${C}/following`)), 1);
  assert.deepEqual(await core.follow("uC", A), { following: true, connected: false });
  assert.equal((await db.dump(`profiles/${A}/followers`)), 2, "following twice counts once");
  await core.unfollow("uC", A);
  assert.equal((await db.dump(`profiles/${A}/followers`)), 1);
  await assert.rejects(core.follow("uA", A), { reason: "self" });
  assert.ok(B);
});

test("blocked pairs can't follow", async () => {
  const { core, db, A, C } = await threeCars();
  await db.ref(`blocks/${A}/${C}`).set(1);
  await assert.rejects(core.follow("uA", C), { reason: "unavailable" });
  await assert.rejects(core.follow("uC", A), { reason: "unavailable" });
});

// ---- Sharing ---------------------------------------------------------------------------------

test("mutual following alone shares nothing", async () => {
  const { db } = await threeCars();
  assert.equal((await db.dump("feeds")), null);
  assert.equal((await db.dump("grants")), null);
  assert.equal((await db.dump("sessions")), null);
});

test("share this drive reaches only the chosen viewer, in one direction", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "drive" });
  assert.deepEqual(r.results, { [B]: "active" });
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  const feed = (await db.dump(`feeds/${B}/${A}`));
  assert.equal(feed.lat, 42.33);
  assert.equal(feed.source, "car");
  assert.equal(feed.driverFirst, "Michael");
  assert.equal((await db.dump(`feeds/${A}`)), null, "B is not sharing back");
  assert.equal((await db.dump(`incoming/${B}/${A}`)).state, "active");
  assert.equal((await db.dump(`sessions/${A}`)).publisher, "uA");
});

test("a non-connection gets an invite and sees nothing until accepting", async () => {
  const { core, db, clock, A, C } = await threeCars();
  // C follows A, but A doesn't follow C: not a connection.
  const r = await core.startShare("uA", { recipients: [C], scope: "drive" });
  assert.deepEqual(r.results, { [C]: "invited" });
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  assert.equal((await db.dump(`feeds/${C}/${A}`)), null, "nothing before accepting");
  assert.equal((await db.dump(`incoming/${C}/${A}`)).state, "invited");
  await core.acceptInvite("uC", { owner: A });
  assert.equal((await db.dump(`feeds/${C}/${A}`)).lat, 42.33, "the latest position arrives on accept");
  assert.equal((await db.dump(`grants/${A}/${C}`)).state, "active");
  assert.equal((await db.dump(`feeds/${A}`)), null, "accepting shares nothing back");
});

test("declining an invite leaves no feed and ends a drive shared with no one else", async () => {
  const { core, db, A, C } = await threeCars();
  await core.startShare("uA", { recipients: [C], scope: "drive" });
  await core.declineInvite("uC", { owner: A });
  assert.equal((await db.dump(`grants/${A}/${C}`)).state, "declined");
  assert.equal((await db.dump(`incoming/${C}/${A}`)), null);
  assert.equal((await db.dump(`sessions/${A}`)), null);
  await assert.rejects(core.acceptInvite("uC", { owner: A }), { reason: "invite-gone" });
});

test("an unanswered invite lapses after 24 hours", async () => {
  const { core, db, clock, A, C } = await threeCars();
  const r = await core.startShare("uA", { recipients: [C], scope: "drive" });
  clock.t += LIMITS.inviteMs;
  await publish(db, A, r.sessionId, clock.t); // keep the drive alive
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  await core.sweep();
  assert.equal((await db.dump(`grants/${A}/${C}`)).state, "expired");
  await assert.rejects(core.acceptInvite("uC", { owner: A }), { reason: "invite-gone" });
});

test("Share mine: someone sharing with you can share back without an invite", async () => {
  const { core, db, A, C } = await threeCars();
  await core.startShare("uA", { recipients: [C], scope: "drive" });
  await core.acceptInvite("uC", { owner: A });
  const r = await core.startShare("uC", { recipients: [A], scope: "hour" });
  assert.deepEqual(r.results, { [A]: "active" });
  assert.equal((await db.dump(`grants/${C}/${A}`)).scope, "hour");
});

test("invites to non-connections are rate-limited", async () => {
  const { core } = await setup();
  const me = await car(core, "u0", "inviter", "Ivy");
  const others = [];
  for (let i = 0; i < 21; i++) others.push(await car(core, `u${i + 1}`, `car${i}x`, "N"));
  const first = await core.startShare("u0", { recipients: others.slice(0, 20), scope: "drive" });
  assert.equal(Object.values(first.results).filter((x) => x === "invited").length, 20);
  const more = await core.startShare("u0", { recipients: [others[20]], scope: "drive" });
  assert.deepEqual(more.results, { [others[20]]: "rate-limited" });
  assert.ok(me);
});

test("a viewer added mid-drive sees the latest position straight away", async () => {
  const { core, db, clock, A, B, C } = await threeCars();
  await core.follow("uA", C); // A and C now connected
  const r = await core.startShare("uA", { recipients: [B], scope: "drive" });
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  await core.startShare("uA", { recipients: [C], scope: "drive" });
  assert.equal((await db.dump(`feeds/${C}/${A}`)).lat, 42.33);
});

test("stop for one viewer removes only their copy; stop all removes everything", async () => {
  const { core, db, clock, A, B, C } = await threeCars();
  await core.follow("uA", C);
  const r = await core.startShare("uA", { recipients: [B, C], scope: "drive" });
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  assert.ok((await db.dump(`feeds/${B}/${A}`)) && (await db.dump(`feeds/${C}/${A}`)));

  await core.stopShare("uA", { viewer: B });
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null, "the previously shared position is gone too");
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "revoked");
  assert.ok((await db.dump(`feeds/${C}/${A}`)));

  // Later positions don't reach B.
  clock.t += MIN;
  await publish(db, A, r.sessionId, clock.t, 42.4);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
  assert.equal((await db.dump(`feeds/${C}/${A}`)).lat, 42.4);

  await core.stopShare("uA", {});
  assert.equal((await db.dump(`feeds/${C}/${A}`)), null);
  assert.equal((await db.dump(`publish/${A}`)), null);
  assert.equal((await db.dump(`sessions/${A}`)), null);
  assert.equal((await db.dump(`grants/${A}/${C}`)).state, "revoked");
});

test("stopping the last viewer ends the drive's session", async () => {
  const { core, db, A, B } = await threeCars();
  await core.startShare("uA", { recipients: [B], scope: "drive" });
  await core.stopShare("uA", { viewer: B });
  assert.equal((await db.dump(`sessions/${A}`)), null);
});

test("1-hour share: visible at 59 minutes, gone after the sweep past 60", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "hour" });
  for (let m = 5; m <= 55; m += 5) {
    clock.t += 5 * MIN; // keep publishing so the drive isn't silent
    await publish(db, A, r.sessionId, clock.t);
    await core.onPublish(A, (await db.dump(`publish/${A}`)));
  }
  assert.ok((await db.dump(`feeds/${B}/${A}`)), "still visible before the hour is up");
  clock.t = (await db.dump(`grants/${A}/${B}`)).expiresAt;
  await core.sweep();
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "expired");
  assert.equal((await db.dump(`sessions/${A}`)), null, "no viewers left, so the session ends");
});

test("an expired grant is never refreshed by a late position", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "hour" });
  clock.t += LIMITS.hourShareMs - MIN;
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  clock.t += 2 * MIN; // past the hour, before any sweep
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "expired");
});

test("this drive ends when the publisher goes silent for 10 minutes", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "drive" });
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  clock.t += LIMITS.silentMs - 1;
  await core.sweep();
  assert.ok((await db.dump(`feeds/${B}/${A}`)), "9:59 of silence is still the same drive");
  clock.t += 1;
  await core.sweep();
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
  assert.equal((await db.dump(`sessions/${A}`)), null);
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "expired");
  assert.equal(Object.values((await db.dump(`endedSessions/${A}`)))[0].reason, "silent");
});

test("this drive ends at the 12-hour cap even while publishing", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "drive" });
  const start = clock.t;
  while (clock.t < start + LIMITS.maxDriveMs) {
    clock.t += 5 * MIN;
    await publish(db, A, r.sessionId, clock.t);
    await core.onPublish(A, (await db.dump(`publish/${A}`)));
  }
  await core.sweep();
  assert.equal((await db.dump(`sessions/${A}`)), null);
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
});

test("sharing stays on until it's stopped: no hour, no drive, no silence ends it", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "open" });
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  for (let day = 0; day < 10; day++) { clock.t += 24 * 60 * MIN; await core.sweep(); }
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "active", "ten silent days later it's still on");
  assert.ok((await db.dump(`incoming/${B}/${A}`)).expiresAt > clock.t);
  await publish(db, A, r.sessionId, clock.t, 43.1);
  assert.equal((await core.onPublish(A, (await db.dump(`publish/${A}`)))).delivered, 1, "and carries on where it left off");
  assert.equal((await db.dump(`feeds/${B}/${A}`)).lat, 43.1);

  await core.stopShare("uA", {});
  assert.equal((await db.dump(`sessions/${A}`)), null);
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "revoked");
});

test("one hour promised by an older app still ends after an hour, beside a share that stays on", async () => {
  const { core, db, clock, A, B, C } = await threeCars();
  await core.follow("uA", C);
  await core.startShare("uA", { recipients: [B], scope: "open" });
  await core.startShare("uA", { recipients: [C], scope: "hour" });
  clock.t += 61 * MIN;
  await core.sweep();
  assert.equal((await db.dump(`grants/${A}/${C}`)).state, "expired");
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "active");
});

test("an open invite nobody answers lapses after a day and leaves no session behind", async () => {
  const { core, db, clock, A, C } = await threeCars();
  const r = await core.startShare("uA", { recipients: [C], scope: "open" });
  assert.equal(r.results[C], "invited");
  clock.t += 23 * 60 * MIN;
  await core.sweep();
  assert.ok((await db.dump(`sessions/${A}`)), "still waiting");
  clock.t += 2 * 60 * MIN;
  await core.sweep();
  assert.equal((await db.dump(`grants/${A}/${C}`)).state, "expired");
  assert.equal((await db.dump(`sessions/${A}`)), null);
});

test("a share request says open; one from an older app still means this drive", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const ask = (id, extra) => core.onShareRequest(A, { id, uid: "uA", action: "start", ts: clock.t, recipients: { 0: B }, ...extra });
  await ask("r1");
  assert.equal((await db.dump(`grants/${A}/${B}`)).scope, "drive");
  await ask("r2", { scope: "open" });
  assert.equal((await db.dump(`grants/${A}/${B}`)).scope, "open");
});

test("positions from an old session are ignored", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "drive" });
  await core.stopShare("uA", {});
  const res = await core.onPublish(A, { lat: 1, lng: 1, ts: clock.t, sessionId: r.sessionId });
  assert.equal(res.ignored, true);
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
});

test("another device of the same car can't start a second publisher", async () => {
  const { core, db, A, B } = await threeCars();
  // Link a second device (the iPhone) to car A, as device linking will.
  await db.ref(`devices/uA2`).set({ acct: A, kind: "iphone" });
  await core.startShare("uA", { recipients: [B], scope: "drive" });
  await assert.rejects(core.startShare("uA2", { recipients: [B], scope: "drive" }), { reason: "publisher-elsewhere" });
  assert.equal((await db.dump(`sessions/${A}`)).publisher, "uA");
});

test("a block during a drive cuts the viewer off at the next position", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const r = await core.startShare("uA", { recipients: [B], scope: "drive" });
  await db.ref(`blocks/${B}/${A}`).set(1);
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "revoked");
});

test("ended grants and sessions are pruned", async () => {
  const { core, db, clock, A, B } = await threeCars();
  await core.startShare("uA", { recipients: [B], scope: "drive" });
  await core.stopShare("uA", {});
  clock.t += LIMITS.endedGrantKeepMs;
  await core.sweep();
  assert.equal((await db.dump(`grants/${A}/${B}`)), null);
  assert.ok((await db.dump(`endedSessions/${A}`)));
  clock.t += LIMITS.endedSessionKeepMs;
  await core.sweep();
  assert.equal((await db.dump(`endedSessions/${A}`)), null);
});

test("blocking ends sharing both ways, removes follows, and refuses new shares", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const ra = await core.startShare("uA", { recipients: [B], scope: "drive" });
  await core.startShare("uB", { recipients: [A], scope: "drive" });
  await publish(db, A, ra.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  await core.block("uB", A);
  assert.equal((await db.dump(`feeds/${B}/${A}`)), null);
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "blocked");
  assert.equal((await db.dump(`grants/${B}/${A}`)).state, "blocked");
  assert.equal((await db.dump(`follows/${A}/${B}`)), null);
  assert.equal((await db.dump(`follows/${B}/${A}`)), null);
  assert.equal((await db.dump(`profiles/${A}/followers`)), 1, "C still follows A");
  const again = await core.startShare("uA", { recipients: [B], scope: "drive" });
  assert.deepEqual(again.results, { [B]: "unavailable" });
  await assert.rejects(core.follow("uA", B), { reason: "unavailable" });
  assert.equal((await core.searchHandle("uA", "bob")).length, 0, "blocked cars don't appear in search");
  await core.unblock("uB", A);
  assert.equal((await core.searchHandle("uA", "bob")).length, 1);
});

test("reports keep the public profile, never location, and are rate-limited", async () => {
  const { core, db, A, C } = await threeCars();
  await core.report("uC", { acct: A, reason: "spam" });
  const reports = Object.values((await db.dump("reports")));
  assert.equal(reports.length, 1);
  assert.deepEqual(Object.keys(reports[0]).sort(), ["from", "handle", "reason", "target", "ts"]);
  for (let i = 1; i < 10; i++) await core.report("uC", { acct: A, reason: "other" });
  await assert.rejects(core.report("uC", { acct: A, reason: "other" }), { reason: "rate-limited" });
  assert.ok(C);
});

test("@name checks and searches are rate-limited per device", async () => {
  const { core } = await threeCars();
  for (let i = 0; i < 30; i++) await core.checkHandle(`free${i}x`, "uZ");
  await assert.rejects(core.checkHandle("one.more", "uZ"), { reason: "rate-limited" });
  for (let i = 0; i < 20; i++) await core.searchHandle("uA", "bo");
  await assert.rejects(core.searchHandle("uA", "bo"), { reason: "rate-limited" });
});

test("the name is optional and can be added later; only the first name is public", async () => {
  const { core, db } = await setup();
  const { acct, driverId } = await core.createAccount("u1", { handle: "noname", kind: "aaos" });
  assert.equal((await db.dump(`profiles/${acct}/driverFirst`)), null);
  await core.setName("u1", { firstName: " Michael ", lastName: "Antaran" });
  assert.equal((await db.dump(`profiles/${acct}/driverFirst`)), "Michael");
  assert.equal((await db.dump(`drivers/${acct}/${driverId}/last`)), "Antaran");
  assert.equal((await db.dump(`profiles/${acct}/last`)), null);
  await core.setName("u1", {});
  assert.equal((await db.dump(`profiles/${acct}/driverFirst`)), null);
});

test("removing a follower ends their follow but not any share", async () => {
  const { core, db, A, B } = await threeCars();
  await core.startShare("uA", { recipients: [B], scope: "drive" });
  await core.removeFollower("uA", B);
  assert.equal((await db.dump(`follows/${B}/${A}`)), null);
  assert.equal((await db.dump(`followers/${A}/${B}`)), null);
  assert.equal((await db.dump(`profiles/${A}/followers`)), 1, "C still follows A");
  assert.equal((await db.dump(`grants/${A}/${B}`)).state, "active", "sharing is its own choice");
});

test("+1 hour extends 1-hour shares, not past the 12-hour cap; This drive shares are unchanged", async () => {
  const { core, db, clock, A, B, C } = await threeCars();
  await core.follow("uA", C);
  const r = await core.startShare("uA", { recipients: [B], scope: "hour" });
  await core.startShare("uA", { recipients: [C], scope: "drive" });
  const before = (await db.dump(`grants/${A}/${B}`)).expiresAt;
  const driveBefore = (await db.dump(`grants/${A}/${C}`)).expiresAt;
  await publish(db, A, r.sessionId, clock.t);
  await core.onPublish(A, (await db.dump(`publish/${A}`)));
  const res = await core.extendShare("uA", {});
  assert.equal(res.until, before + 60 * MIN);
  assert.equal((await db.dump(`grants/${A}/${B}`)).expiresAt, before + 60 * MIN);
  assert.equal((await db.dump(`incoming/${B}/${A}`)).expiresAt, before + 60 * MIN);
  assert.equal((await db.dump(`feeds/${B}/${A}`)).expiresAt, before + 60 * MIN);
  assert.equal((await db.dump(`grants/${A}/${C}`)).expiresAt, driveBefore);
  for (let i = 0; i < 15; i++) await core.extendShare("uA", {});
  const capped = (await db.dump(`grants/${A}/${B}`)).expiresAt;
  assert.equal(capped, (await db.dump(`sessions/${A}`)).startedAt + LIMITS.maxDriveMs);
});

test("search index: handle, handle parts and first name; never the last name; follows a rename", async () => {
  const { core, db, A, C } = await threeCars();
  assert.equal(await core.backfillSearch(), true);
  assert.equal(await core.backfillSearch(), false, "runs once");
  const keys = Object.keys((await db.ref("search").get()).val() || {});
  assert.ok(keys.includes(`antaranfamily~${A}`));
  assert.ok(keys.includes(`michael~${A}`));
  assert.ok(keys.includes(`carol,car~${C}`), "dots stored as commas");
  assert.ok(keys.includes(`car~${C}`), "part after the dot");
  assert.ok(!keys.some((k) => k.startsWith("x~")), "no last names");
  const entry = (await db.ref(`search/michael~${A}`).get()).val();
  assert.deepEqual(Object.keys(entry).sort(), ["a", "f", "h", "n"]);

  const before = (await db.ref(`profiles/${A}`).get()).val();
  await core.setName("uA", { firstName: "Mike", lastName: "Y" });
  const after = (await db.ref(`profiles/${A}`).get()).val();
  await core.onProfile(A, before, after);
  assert.equal((await db.ref(`search/michael~${A}`).get()).val(), null, "old name token removed");
  assert.equal((await db.ref(`search/mike~${A}`).get()).val().h, "antaranfamily");
});

// ---- Securing an @name -----------------------------------------------------------------------

test("a new @name gets a 10-minute window; a QR code; a verified phone secures it", async () => {
  const { core, db, clock } = await setup();
  const A = await car(core, "uA", "newcar", "Ann");
  const acc = (await db.ref(`accounts/${A}`).get()).val();
  assert.equal(acc.secureBy, clock.t + 10 * MIN);
  const s1 = await core.startSecure("uA");
  assert.match(s1.code, /^[A-Z2-9]{8}$/);
  assert.ok(s1.url.endsWith(`/s/${s1.code}`));
  assert.equal((await core.startSecure("uA")).code, s1.code, "a live code is reused");
  await assert.rejects(core.completeSecure({ uid: "web1" }, s1.code), /phone/i, "needs a verified phone");
  const done = await core.completeSecure({ uid: "web1", phone: "+15551234567" }, s1.code.toLowerCase());
  assert.equal(done.handle, "newcar");
  const after = (await db.ref(`accounts/${A}`).get()).val();
  assert.ok(after.securedAt);
  assert.equal(after.secureBy, undefined);
  assert.equal(after.phone, "+15551234567");
  clock.t += 60 * MIN;
  assert.deepEqual(await core.releaseUnsecured(), []);
  assert.equal((await core.startSecure("uA")).secured, true);
});

test("an unsecured @name is released after 10 minutes, and everything about it goes", async () => {
  const { core, db, clock, A, B } = await threeCars();
  await db.ref(`accounts/${B}`).update({ securedAt: null, secureBy: clock.t + 10 * MIN });
  await core.backfillSearch();
  clock.t += 9 * MIN;
  assert.deepEqual((await core.releaseUnsecured()).sort(), []);
  clock.t += 2 * MIN;
  const released = await core.releaseUnsecured();
  assert.ok(released.includes(B));
  for (const p of [`accounts/${B}`, `profiles/${B}`, "handles/bobsride", `follows/${A}/${B}`, `followers/${A}/${B}`, "devices/uB"]) {
    assert.equal((await db.ref(p).get()).val(), null, p);
  }
  assert.equal((await db.ref(`profiles/${A}`).get()).val().followers, 1, "A lost B as a follower (C remains)");
  const keys = Object.keys((await db.ref("search").get()).val() || {});
  assert.ok(!keys.some((k) => k.endsWith(`~${B}`)), "gone from search");
  assert.ok((await db.ref(`accounts/${A}`).get()).val(), "the secured account stays");
  const again = await core.createAccount("uZ", { handle: "bobsride", kind: "aaos" });
  assert.ok(again.acct, "the @name is free again");
});

test("the window is paused while sharing and restarts, a full 10 minutes, after", async () => {
  const { core, db, clock, A, B } = await threeCars();
  await db.ref(`accounts/${A}`).update({ securedAt: null, secureBy: clock.t + 10 * MIN });
  await core.startShare("uA", { recipients: [B], scope: "drive" });
  clock.t += 30 * MIN;
  const r1 = await core.releaseUnsecured();
  assert.ok(!r1.includes(A), "never released mid-share");
  assert.equal((await db.ref(`accounts/${A}/secureBy`).get()).val(), null);
  await core.stopShare("uA", {});
  await core.releaseUnsecured();
  assert.equal((await db.ref(`accounts/${A}/secureBy`).get()).val(), clock.t + 10 * MIN);
  clock.t += 11 * MIN;
  assert.ok((await core.releaseUnsecured()).includes(A));
});

test("accounts from before the rule get a window from now; @mmoa1 is kept with its phone", async () => {
  const { core, db, clock } = await setup();
  const M = await car(core, "uM", "mmoa1", "M");
  const O = await car(core, "uO", "oldcar", "O");
  await db.ref(`accounts/${O}/secureBy`).remove();
  await core.releaseUnsecured();
  assert.equal((await db.ref(`accounts/${M}/phone`).get()).val(), "+13137174514");
  assert.equal((await db.ref(`accounts/${O}/secureBy`).get()).val(), clock.t + 10 * MIN);
  clock.t += 11 * MIN;
  const released = await core.releaseUnsecured();
  assert.deepEqual(released, [O]);
});

test("deleting an account ends its sharing and leaves nothing about it behind", async () => {
  const { core, db, clock, A, B, C } = await threeCars();
  await core.backfillSearch();
  await db.ref().update({
    [`accounts/${A}/phone`]: "+13135550123", [`phones/p13135550123/${A}`]: 1, [`phones/p13135550123/${C}`]: 1,
    [`shareResults/${A}`]: { id: "old" }, [`diag/${A}/uA`]: { at: 1 },
  });
  const s1 = await core.startShare("uA", { recipients: [B, C], scope: "drive" });
  await core.startShare("uB", { recipients: [A], scope: "drive" });
  await publish(db, A, s1.sessionId || (await db.ref(`sessions/${A}/id`).get()).val(), clock.t);
  await core.onPublish(A, (await db.ref(`publish/${A}`).get()).val());
  assert.ok((await db.ref(`feeds/${B}/${A}`).get()).val(), "B sees A before");

  assert.deepEqual(await core.deleteAccount("uA"), { deleted: true });
  const all = (await db.ref().get()).val();
  assert.ok(!JSON.stringify(all).includes(A), "its ID is nowhere in the database");
  assert.ok(!JSON.stringify(all).includes("antaranfamily"), "nor its @name");
  assert.equal(all.profiles[B].following, 0);
  assert.equal(all.profiles[C].following, 0);
  assert.ok(all.phones.p13135550123[C], "the number still secures the other @name");

  assert.deepEqual(await core.deleteAccount("uA"), { deleted: true }, "asking again is fine");
  assert.ok((await core.createAccount("uA", { handle: "antaranfamily" })).acct, "the same phone can start over");
});

test("a phone number's sign-in is deleted only with the last @name it secures", async () => {
  const { db } = await setup();
  const forgotten = [];
  let n = 0;
  const core = makeCore({ db, newId: () => `n${++n}`, forgetPhone: async (p) => { forgotten.push(p); throw new Error("auth is down"); } });
  for (const [uid, handle] of [["u1", "firstcar"], ["u2", "secondcar"]]) {
    const { acct } = await core.createAccount(uid, { handle });
    await db.ref().update({ [`accounts/${acct}/phone`]: "+13135550123", [`phones/p13135550123/${acct}`]: 1 });
  }
  await core.deleteAccount("u1");
  assert.deepEqual(forgotten, []);
  assert.deepEqual(await core.deleteAccount("u2"), { deleted: true }, "a failure there doesn't undo or hide the deletion");
  assert.deepEqual(forgotten, ["+13135550123"]);
});

// ---- "Wants to connect" notifications ----------------------------------------------------------

async function withPush(push) {
  const db = await makeTestDb();
  const clock = { t: Date.UTC(2026, 11, 15, 12, 0, 0) };
  const sent = [];
  let n = 0;
  const core = makeCore({
    db, now: () => clock.t, newId: () => `id${String(++n).padStart(4, "0")}`,
    push: push || (async (addresses, message) => { sent.push({ addresses, ...message }); return []; }),
  });
  const A = await car(core, "uA", "antaranfamily", "Michael", "iphone", { db });
  const B = await car(core, "uB", "bobsride", "Bob", "iphone", { db });
  await db.ref("fcmTokens/uB/phoneB").set(true);
  await db.ref("fcmTokens/uA/phoneA").set(true);
  return { db, clock, core, sent, A, B };
}

test("asking to connect notifies the other person's iPhone once, and saying yes notifies nobody", async () => {
  const { core, sent, A, B, clock } = await withPush();
  await core.follow("uA", B);
  assert.deepEqual(sent, [{
    addresses: ["phoneB"], title: "Michael wants to connect",
    body: "Open Convoy to approve @antaranfamily or say no thanks.", data: { type: "request", acct: A },
  }]);
  // The same request as a share offer, and asking again after a no, stay quiet.
  assert.equal((await core.startShare("uA", { recipients: [B], scope: "open" })).results[B], "invited");
  await core.removeFollower("uB", A);
  await core.follow("uA", B);
  assert.equal(sent.length, 1);
  await core.follow("uB", A);
  assert.equal(sent.length, 1, "yes isn't a request");

  await core.unfollow("uA", B); await core.unfollow("uB", A);
  clock.t += LIMITS.requestAlertMs;
  await core.follow("uA", B);
  assert.equal(sent.length, 2, "a month later it's news again");
});

test("a share offer alone notifies too; without a first name it says the @name", async () => {
  const { core, sent, B } = await withPush();
  await core.setName("uA", {});
  await core.startShare("uA", { recipients: [B], scope: "open" });
  assert.equal(sent.length, 1);
  assert.equal(sent[0].title, "@antaranfamily wants to connect");
  assert.equal(sent[0].body, "Open Convoy to approve or say no thanks.");
});

test("no notification for someone blocked, or a phone that never allowed them", async () => {
  const { core, db, sent, A, B } = await withPush();
  await core.block("uB", A);
  await assert.rejects(core.follow("uA", B), { reason: "unavailable" });
  await core.unblock("uB", A);
  await db.ref("fcmTokens/uB").remove();
  await core.follow("uA", B);
  assert.equal(sent.length, 0);
  assert.equal(await db.dump("requestAlerts"), null);
});

test("a failed notification doesn't fail the request, and an address that's gone is forgotten", async () => {
  const down = await withPush(async () => { throw new Error("push is down"); });
  assert.equal((await down.core.follow("uA", down.B)).following, true);
  const gone = await withPush(async (addresses) => addresses);
  await gone.core.follow("uA", gone.B);
  assert.equal(await gone.db.dump("fcmTokens/uB"), null);
  assert.ok(await gone.db.dump("fcmTokens/uA/phoneA"));
});

test("deleting an account forgets its notification address and what was sent about it", async () => {
  const { core, db, A, B, clock } = await withPush();
  await core.follow("uA", B);
  await core.unfollow("uA", B);
  await core.deleteAccount("uA");
  assert.ok(!JSON.stringify(await db.dump("")).includes(A));
  assert.equal(await db.dump("fcmTokens/uA"), null);

  const C = await car(core, "uC", "carol", "Carol", "iphone", { db });
  await core.follow("uC", B);
  assert.ok(await db.dump(`requestAlerts/${B}/${C}`));
  clock.t += LIMITS.requestAlertMs;
  await core.sweep();
  assert.equal(await db.dump("requestAlerts"), null, "old ones are pruned");
});

// ---- Getting a name back ----------------------------------------------------------------------

async function keptOnPhone() {
  const t = await setup();
  const me = { uid: "web1", phone: "+13135550123" };
  const A = (await t.core.createAccount("old", { handle: "mja13", firstName: "Michael", kind: "iphone" })).acct;
  await t.core.completeSecure(me, (await t.core.startSecure("old")).code);
  const B = await car(t.core, "uB", "bobsride", "Bob");
  await t.core.follow("old", B); await t.core.follow("uB", A);
  return { ...t, me, A, B };
}

test("a reinstalled phone gets its name back, people and all, with the number that keeps it", async () => {
  const { core, db, me, A, B } = await keptOnPhone();
  await core.startShare("old", { recipients: [B], scope: "open" });
  await assert.rejects(core.findNames({ uid: "new" }), /phone/i, "needs a checked number");
  const found = await core.findNames(me);
  assert.deepEqual(found.names, ["mja13"]);
  assert.deepEqual(await core.reclaimName("new", { code: found.code, handle: "@MJA13" }), { acct: A, handle: "mja13" });

  const all = (await db.ref().get()).val();
  assert.equal(all.devices.new.acct, A);
  assert.equal(all.devices.old, undefined, "the old phone lets go");
  assert.deepEqual(Object.keys(all.accountDevices[A]), ["new"]);
  assert.ok(all.follows[A][B], "its people stay");
  assert.ok(all.accounts[A].securedAt, "still kept with the number");
  assert.ok(!all.sessions || !all.sessions[A], "sharing from the old phone stopped");
  assert.notEqual(all.grants[A][B].state, "active");
  await assert.rejects(core.startShare("old", { recipients: [B], scope: "open" }), (e) => e.reason === "no-account");
  assert.equal((await core.startShare("new", { recipients: [B], scope: "open" })).results[B], "active");
  await assert.rejects(core.reclaimName("other", { code: found.code, handle: "mja13" }), (e) => e.reason === "expired", "a code works once");
});

test("only the number that keeps a name can take it back, on a phone with no name, within 10 minutes", async () => {
  const { core, db, clock, me, A } = await keptOnPhone();
  assert.deepEqual(await core.findNames({ uid: "web2", phone: "+13135559999" }), { names: [] });

  // Someone else's number, with a name of its own, can't take @mja13.
  await core.createAccount("uX", { handle: "xcar", kind: "iphone" });
  const x = { uid: "web2", phone: "+13135559999" };
  await core.completeSecure(x, (await core.startSecure("uX")).code);
  const theirs = await core.findNames(x);
  await assert.rejects(core.reclaimName("new", { code: theirs.code, handle: "mja13" }), (e) => e.reason === "not-yours");
  // A code that keeps a name is not a code that takes one.
  await core.createAccount("uY", { handle: "ycar", kind: "iphone" });
  await assert.rejects(core.reclaimName("new", { code: (await core.startSecure("uY")).code, handle: "mja13" }), (e) => e.reason === "expired");

  const mine = await core.findNames(me);
  await assert.rejects(core.reclaimName("uY", { code: mine.code, handle: "mja13" }), (e) => e.reason === "has-account");
  clock.t += 10 * MIN;
  await assert.rejects(core.reclaimName("new", { code: mine.code, handle: "mja13" }), (e) => e.reason === "expired");
  assert.equal((await db.ref("devices/old/acct").get()).val(), A, "nothing moved");
  await core.releaseUnsecured();
  assert.equal((await db.ref(`secureCodes/${mine.code}`).get()).val(), null, "unused codes are cleared");
});

test("a name that lives in a car isn't offered to a phone", async () => {
  const { core, me } = await keptOnPhone();
  await core.completeSecure(me, (await core.startSecure("uB")).code);
  const found = await core.findNames(me);
  assert.deepEqual(found.names, ["mja13"]);
  await assert.rejects(core.reclaimName("new", { code: found.code, handle: "bobsride" }), (e) => e.reason === "not-yours");
});

// ---- A car signing out, and in again with its phone number -----------------------------------

/** Michael's car @mja.car, kept with his number, connected to Bob, sharing with him. */
async function carKeptWithNumber() {
  const t = await setup();
  const me = { uid: "web", phone: "+13135550100" };
  const A = (await t.core.createAccount("car1", { handle: "mja.car", firstName: "Michael", kind: "aaos" })).acct;
  await t.core.completeSecure(me, (await t.core.startSecure("car1")).code);
  const B = await car(t.core, "uB", "bobsride", "Bob", "aaos", { db: t.db });
  await t.core.follow("car1", B); await t.core.follow("uB", A);
  return { ...t, me, A, B };
}

test("a car signs out: sharing stops, the @name and its people stay, kept with the number", async () => {
  const { core, db, A, B } = await carKeptWithNumber();
  await core.startShare("car1", { recipients: [B], scope: "open" });
  assert.deepEqual(await core.signOut("car1"), { signedOut: true });
  const all = (await db.ref().get()).val();
  assert.equal(all.devices && all.devices.car1, undefined, "the car has no name now");
  assert.ok(!all.sessions || !all.sessions[A], "sharing stopped");
  assert.notEqual(all.grants[A][B].state, "active");
  assert.ok(!all.feeds || !all.feeds[B] || !all.feeds[B][A], "Bob no longer sees it");
  assert.equal(all.accounts[A].handle, "mja.car");
  assert.ok(all.accounts[A].securedAt);
  assert.equal(all.accounts[A].kind, "aaos");
  assert.ok(all.follows[A][B], "its people stay");
  assert.ok(all.handles, "the @name is still taken");
  await core.releaseUnsecured();
  assert.ok((await db.ref(`accounts/${A}`).get()).val(), "the sweep leaves a signed-out name alone");
  assert.deepEqual(await core.signOut("car1"), { signedOut: true }, "asking twice is fine");
});

test("a name not kept with a number can't sign out, so it isn't lost", async () => {
  const { core, db } = await setup();
  const A = (await core.createAccount("car1", { handle: "newcar", kind: "aaos" })).acct;
  await assert.rejects(core.signOut("car1"), (e) => e.reason === "not-secured");
  assert.equal((await db.ref("devices/car1/acct").get()).val(), A);
});

test("a car signs in with the number's QR code and picks one of its car names, people and all", async () => {
  const { core, db, me, A, B } = await carKeptWithNumber();
  // The same number also keeps a phone name, which a car is never offered.
  await core.createAccount("phone1", { handle: "mja13", kind: "iphone" });
  await core.completeSecure(me, (await core.startSecure("phone1")).code);
  await core.signOut("car1");

  const { code, url } = await core.startCarSignIn("car2");
  assert.ok(url.endsWith(`/s/${code}?in`), "the page knows it's a sign-in");
  assert.deepEqual(await core.completeSecure(me, code), { signIn: true, names: ["mja.car"] });
  assert.deepEqual(await core.completeSecure({ uid: "x", phone: "+13135559999" }, code), { signIn: true, names: [] });
  await assert.rejects(core.pickCarName({ uid: "x", phone: "+13135559999" }, { code, handle: "mja.car" }), (e) => e.reason === "not-yours");
  await assert.rejects(core.pickCarName(me, { code, handle: "mja13" }), (e) => e.reason === "not-yours", "a phone name stays on the phone");
  assert.deepEqual(await core.pickCarName(me, { code, handle: "@MJA.car" }), { handle: "mja.car" });

  const all = (await db.ref().get()).val();
  assert.equal(all.devices.car2.acct, A);
  assert.deepEqual(Object.keys(all.accountDevices[A]), ["car2"]);
  assert.ok(all.follows[A][B]);
  assert.equal((await core.startShare("car2", { recipients: [B], scope: "open" })).results[B], "active");
  await assert.rejects(core.pickCarName(me, { code, handle: "mja.car" }), (e) => e.reason === "expired", "a code works once");
  // Signed-out car names are never offered to a phone either.
  assert.deepEqual((await core.findNames(me)).names, ["mja13"]);
});

test("a car name moves to the car that signs in; the other car lets go and stops sharing", async () => {
  const { core, db, me, A, B } = await carKeptWithNumber();
  await core.startShare("car1", { recipients: [B], scope: "open" });
  const { code } = await core.startCarSignIn("car2");
  await core.pickCarName(me, { code, handle: "mja.car" });
  const all = (await db.ref().get()).val();
  assert.equal(all.devices.car2.acct, A);
  assert.equal(all.devices.car1, undefined);
  assert.ok(!all.sessions || !all.sessions[A]);
});

test("car sign-in codes: only for a car with no name, last 10 minutes, and are cleared", async () => {
  const { core, db, clock, me } = await carKeptWithNumber();
  await assert.rejects(core.startCarSignIn("car1"), (e) => e.reason === "has-account");
  const { code } = await core.startCarSignIn("car2");
  // A car that made a new name meanwhile keeps it.
  await core.createAccount("car2", { handle: "other.car", kind: "aaos" });
  await assert.rejects(core.pickCarName(me, { code, handle: "mja.car" }), (e) => e.reason === "has-account");
  const late = await core.startCarSignIn("car3");
  clock.t += 10 * MIN;
  await assert.rejects(core.pickCarName(me, { code: late.code, handle: "mja.car" }), (e) => e.reason === "expired");
  await assert.rejects(core.completeSecure(me, late.code), (e) => e.reason === "expired");
  await core.releaseUnsecured();
  assert.equal((await db.ref(`secureCodes/${late.code}`).get()).val(), null);
  // A sign-in code can't take a phone name back, and a phone's code can't sign a car in.
  await assert.rejects(core.reclaimName("p9", { code, handle: "mja.car" }), (e) => e.reason === "expired");
});

// ---- Share requests (written by the car straight to the database) ----------------------------

test("a share request starts and stops this drive, answers once, and refuses stale or foreign requests", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const t0 = clock.t;
  const a1 = await core.onShareRequest(A, { id: "r1", uid: "uA", action: "start", ts: t0, recipients: { 0: B } });
  assert.equal(a1.error, undefined);
  assert.equal(a1.results[B], "active");
  assert.ok((await db.ref(`sessions/${A}`).get()).val(), "drive started");
  assert.equal((await db.ref(`shareResults/${A}`).get()).val().id, "r1");
  assert.equal((await core.onShareRequest(A, { id: "r1", uid: "uA", action: "start", ts: t0, recipients: { 0: B } })).id, "r1", "a retried trigger is answered from the record");

  const a2 = await core.onShareRequest(A, { id: "r2", uid: "uA", action: "stop", ts: clock.t });
  assert.equal(a2.error, undefined);
  assert.equal((await db.ref(`sessions/${A}`).get()).val(), null, "drive stopped");

  clock.t += 31 * MIN;
  assert.equal((await core.onShareRequest(A, { id: "r3", uid: "uA", action: "start", ts: t0, recipients: { 0: B } })).error, "stale");
  assert.equal((await core.onShareRequest(A, { id: "r4", uid: "uB", action: "start", ts: clock.t, recipients: { 0: A } })).error, "not-your-car");
});

test("a car with a wrong clock still shows as live: feed times fall back to the server's clock", async () => {
  const { core, db, clock, A, B } = await threeCars();
  const { sessionId } = await core.startShare("uA", { recipients: [B], scope: "drive" });
  await core.onPublish(A, { lat: 42.3, lng: -83.0, ts: clock.t - 3 * 60 * MIN, sessionId }); // car 3 h behind
  assert.equal((await db.ref(`feeds/${B}/${A}`).get()).val().ts, clock.t);
  await core.onPublish(A, { lat: 42.3, lng: -83.0, ts: clock.t + 2 * 60 * MIN, sessionId }); // car 2 h ahead
  assert.equal((await db.ref(`feeds/${B}/${A}`).get()).val().ts, clock.t);
  await core.onPublish(A, { lat: 42.3, lng: -83.0, ts: clock.t - 20e3, sessionId }); // a normal fix, 20 s old
  assert.equal((await db.ref(`feeds/${B}/${A}`).get()).val().ts, clock.t - 20e3);
});

test("a car picks its pin color from the palette; it's public on the profile", async () => {
  const { core, db, A } = await threeCars();
  assert.deepEqual(await core.setColor("uA", { color: "#e52592" }), { color: "#E52592" });
  assert.equal((await db.ref(`profiles/${A}/color`).get()).val(), "#E52592");
  await assert.rejects(core.setColor("uA", { color: "#123456" }), /colors shown/);
});

test("search can leave out your other phone names on the same number, but not your car", async () => {
  const { core, me, A } = await keptOnPhone();
  const C = (await core.createAccount("spare", { handle: "mja_old", firstName: "Michael", kind: "iphone" })).acct;
  await core.completeSecure(me, (await core.startSecure("spare")).code);
  const car2 = await car(core, "uCar", "mjacar", "Michael");
  await core.completeSecure(me, (await core.startSecure("uCar")).code);
  assert.deepEqual(await core.myOtherNames("old"), { accts: [C] }, "the spare phone name, not the car");
  assert.deepEqual(await core.myOtherNames("spare"), { accts: [A] });
  assert.ok(car2);
  await core.createAccount("lone", { handle: "nophone", kind: "iphone" });
  assert.deepEqual(await core.myOtherNames("lone"), { accts: [] }, "no number, nothing to leave out");
});

// ---- Opening Convoy asks people's phones for a fresh position -----------------------------------

async function withWake(wakeImpl) {
  const db = await makeTestDb();
  const clock = { t: Date.UTC(2026, 11, 23, 12, 0, 0) };
  const woken = [];
  let n = 0;
  const core = makeCore({
    db, now: () => clock.t, newId: () => `id${String(++n).padStart(4, "0")}`,
    wake: wakeImpl || (async (addresses, data) => { woken.push({ addresses, data }); return []; }),
  });
  const A = await car(core, "uA", "viewer", "Michael", "iphone", { db });
  const B = await car(core, "uB", "bobsride", "Bob", "iphone", { db });
  await db.ref("wakeTokens/uB/phoneB").set(true);
  await core.follow("uA", B);
  await core.follow("uB", A);
  return { db, clock, core, woken, A, B };
}

test("opening Convoy wakes the phone of someone sharing whose position is old, and nobody else", async () => {
  const { db, clock, core, woken, A, B } = await withWake();
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 0 }, "connected, but Bob isn't sharing: never asked");
  await core.startShare("uA", { recipients: [B], scope: "open" });
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 0 }, "sharing with Bob doesn't let me ask for his position");

  const { sessionId } = await core.startShare("uB", { recipients: [A], scope: "open" });
  await core.onPublish(B, { lat: 1, lng: 2, acc: 5, ts: clock.t, sessionId });
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 0 }, "already current");

  clock.t += 20 * 60000;
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 1 });
  assert.deepEqual(woken, [{ addresses: ["phoneB"], data: { type: "locate" } }]);
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 0 }, "not again within minutes, however often I look");
  clock.t += 6 * 60000;
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 1 });

  clock.t += 6 * 60000;
  await core.stopShare("uB", {});
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 0 }, "stopped sharing: never asked");
  assert.equal(woken.length, 2);
  await core.deleteAccount("uB");
  assert.equal(await db.dump("wakeTokens/uB"), null);
  assert.equal(await db.dump(`wakes/${B}`), null);
});

test("a blocked person's phone is never woken, and an address that's gone is forgotten", async () => {
  const { db, clock, core, A, B } = await withWake(async (a) => a);
  await core.startShare("uB", { recipients: [A], scope: "open" });
  clock.t += 20 * 60000;
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 0 }, "nobody there");
  assert.equal(await db.dump("wakeTokens/uB"), null);
  await db.ref("wakeTokens/uB/phoneB2").set(true);
  await core.block("uB", A);
  clock.t += 20 * 60000;
  assert.deepEqual(await core.refreshPeople("uA"), { asked: 0 });
  assert.ok(await db.dump("wakeTokens/uB/phoneB2"));
});

// ---- "Is sharing with you": asking someone to share back ----------------------------------------

test("sharing with someone who doesn't share back tells their iPhone once; their own share stays their choice", async () => {
  const { core, db, sent, A, B, clock } = await withPush();
  await core.follow("uA", B);
  await core.follow("uB", A);
  sent.length = 0;
  await core.startShare("uA", { recipients: [B], scope: "open" });
  assert.deepEqual(sent, [{
    addresses: ["phoneB"], title: "Michael is sharing with you",
    body: "Open Convoy to share back, so Michael sees you too.", data: { type: "shareback", acct: A },
  }]);
  assert.equal(await db.dump(`grants/${B}`), null, "nothing starts by itself");

  await core.stopShare("uA", {});
  await core.startShare("uA", { recipients: [B], scope: "open" });
  assert.equal(sent.length, 1, "pausing and sharing again isn't news");

  await core.startShare("uB", { recipients: [A], scope: "open" });
  assert.equal(sent.length, 1, "Michael already shares with Bob: nothing to ask");

  clock.t += LIMITS.requestAlertMs;
  await core.sweep();
  assert.equal(await db.dump("shareAlerts"), null);
  await core.stopShare("uB", {});
  await core.startShare("uB", { recipients: [A], scope: "open" });
  await core.deleteAccount("uA");
  assert.ok(!JSON.stringify(await db.dump("")).includes(A));
});

test("a car isn't asked to share back", async () => {
  const { core, db, sent, A } = await withPush();
  const C = await car(core, "uC", "familyvan", null, "aaos", { db });
  await db.ref("fcmTokens/uC/carC").set(true);
  await core.follow("uA", C);
  await core.follow("uC", A);
  sent.length = 0;
  await core.startShare("uA", { recipients: [C], scope: "open" });
  assert.equal(sent.length, 0);
});
