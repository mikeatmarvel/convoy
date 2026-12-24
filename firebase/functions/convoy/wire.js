"use strict";

/** Cloud Functions entry points for the new identity, following and sharing backend. */

const { onCall, HttpsError } = require("firebase-functions/v2/https");
const { onValueWritten } = require("firebase-functions/v2/database");
const { onSchedule } = require("firebase-functions/v2/scheduler");
const admin = require("firebase-admin");
const { makeCore, ConvoyError } = require("./core");

let core;
function getCore() {
  if (!core) {
    const db = admin.database();
    core = makeCore({ db, newId: () => db.ref().push().key, forgetPhone, push, wake });
  }
  return core;
}

/**
 * Deletes the Firebase sign-in made when a number secured an @name. The phone and web app signs in
 * with the same phone numbers: if this one has anything there, its sign-in stays.
 */
async function forgetPhone(phone) {
  let user;
  try { user = await admin.auth().getUserByPhoneNumber(phone); } catch (e) {
    if (e.code === "auth/user-not-found") return;
    throw e;
  }
  const inPhoneApp = await Promise.all(["users", "userCircles", "owners", "visibleTo"]
    .map(async (p) => (await admin.database().ref(`${p}/${user.uid}`).get()).exists()));
  if (!inPhoneApp.includes(true)) await admin.auth().deleteUser(user.uid);
}

const GONE = new Set(["messaging/registration-token-not-registered", "messaging/invalid-registration-token"]);

/**
 * Sends a notification to iPhones and cars. An iPhone's address is a Firebase installation ID, which
 * Firebase takes in `tokens` too (its own `fids` field needs firebase-admin 14); a car's is an FCM token.
 * The category puts the iPhone app's buttons on it (RequestAlerts.swift). The tag lets the car app take
 * its notification away once the request is answered.
 * @returns {Promise<string[]>} the addresses that no longer exist
 */
async function push(addresses, { title, body, data }) {
  if (process.env.FUNCTIONS_EMULATOR === "true") { console.log(`not sent from the emulator: ${title}`); return []; }
  const res = await admin.messaging().sendEachForMulticast({
    tokens: addresses, notification: { title, body }, data,
    apns: { payload: { aps: { sound: "default", threadId: "requests", category: data.type } } },
    android: { priority: "high", notification: { tag: `${data.type}-${data.acct}` } },
  });
  const codes = res.responses.map((r) => (r.success ? null : (r.error && r.error.code) || "unknown"));
  // Anything else, such as "messaging/third-party-auth-error" (Apple's push key), needs a look.
  const odd = codes.filter((c) => c && !GONE.has(c));
  if (odd.length) console.error(`notification not sent: ${odd.join(", ")}`);
  return addresses.filter((_, i) => GONE.has(codes[i]));
}

/**
 * Wakes Convoy on an iPhone without showing anything: iOS runs it for a few seconds and it sends where
 * it is (LocationService.answer). iOS decides if and when; a late one is no use, so it lapses.
 * @returns {Promise<string[]>} the addresses that no longer exist
 */
async function wake(addresses, data) {
  if (process.env.FUNCTIONS_EMULATOR === "true") { console.log("no silent push from the emulator"); return []; }
  const res = await admin.messaging().sendEachForMulticast({
    tokens: addresses, data,
    apns: {
      headers: { "apns-push-type": "background", "apns-priority": "5", "apns-expiration": String(Math.floor(Date.now() / 1000) + 120) },
      payload: { aps: { contentAvailable: true } },
    },
  });
  const codes = res.responses.map((r) => (r.success ? null : (r.error && r.error.code) || "unknown"));
  const odd = codes.filter((c) => c && !GONE.has(c));
  if (odd.length) console.error(`silent push not sent: ${odd.join(", ")}`);
  return addresses.filter((_, i) => GONE.has(codes[i]));
}

function uidOf(req) {
  if (!req.auth || !req.auth.uid) throw new HttpsError("unauthenticated", "Sign in first.");
  return req.auth.uid;
}

/** Wraps a core call so its errors reach the app with a stable `reason`. */
const callable = (fn) => onCall(async (req) => {
  try {
    return await fn(getCore(), uidOf(req), req.data || {});
  } catch (e) {
    if (e instanceof ConvoyError) throw new HttpsError(e.code, e.message, { reason: e.reason });
    throw e;
  }
});

exports.startSecure = callable((c, uid) => c.startSecure(uid));

/** The same, for someone signed in with a verified phone number (Firebase phone auth). */
const phoneCallable = (fn) => onCall(async (req) => {
  try {
    const uid = uidOf(req);
    return await fn(getCore(), { uid, phone: req.auth.token && req.auth.token.phone_number }, req.data || {});
  } catch (e) {
    if (e instanceof ConvoyError) throw new HttpsError(e.code, e.message, { reason: e.reason });
    throw e;
  }
});

// From the car's web page or the iPhone app.
exports.completeSecure = phoneCallable((c, who, d) => c.completeSecure(who, d.code));
// Getting a kept name back on a new or reinstalled phone.
exports.findNames = phoneCallable((c, who) => c.findNames(who));
exports.reclaimName = callable((c, uid, d) => c.reclaimName(uid, d));
exports.myOtherNames = callable((c, uid) => c.myOtherNames(uid));
// A car signing out of its @name, and in again with the phone number that keeps it.
exports.signOut = callable((c, uid) => c.signOut(uid));
exports.startCarSignIn = callable((c, uid) => c.startCarSignIn(uid));
exports.pickCarName = phoneCallable((c, who, d) => c.pickCarName(who, d));

exports.checkHandle = callable((c, uid, d) => c.checkHandle(d.handle, uid));
exports.createAccount = callable((c, uid, d) => c.createAccount(uid, d));
exports.deleteAccount = callable((c, uid) => c.deleteAccount(uid));
exports.searchHandle = callable(async (c, uid, d) => ({ results: await c.searchHandle(uid, d.query) }));
exports.follow = callable((c, uid, d) => c.follow(uid, d.acct));
exports.unfollow = callable((c, uid, d) => c.unfollow(uid, d.acct));
exports.startShare = callable((c, uid, d) => c.startShare(uid, d));
exports.refreshPeople = callable((c, uid) => c.refreshPeople(uid));
exports.stopShare = callable((c, uid, d) => c.stopShare(uid, d));
exports.extendShare = callable((c, uid, d) => c.extendShare(uid, d));
exports.acceptInvite = callable((c, uid, d) => c.acceptInvite(uid, d));
exports.declineInvite = callable((c, uid, d) => c.declineInvite(uid, d));
exports.block = callable((c, uid, d) => c.block(uid, d.acct));
exports.unblock = callable((c, uid, d) => c.unblock(uid, d.acct));
exports.report = callable((c, uid, d) => c.report(uid, d));
exports.setColor = callable((c, uid, d) => c.setColor(uid, d));
exports.setName = callable((c, uid, d) => c.setName(uid, d));
exports.removeFollower = callable((c, uid, d) => c.removeFollower(uid, d.acct));

// A publisher device wrote a position: copy it to each authorized viewer's feed.
// Kept warm (one instance always running): these sit between the driver's tap and the map.
const WARM = { minInstances: 1 };

// The car asked to start or stop sharing (written straight to the database; see core.onShareRequest).
exports.onShareRequest = onValueWritten({ ref: "/shareRequests/{acct}", ...WARM }, async (event) => {
  if (!event.data.after.exists()) return;
  await getCore().onShareRequest(event.params.acct, event.data.after.val());
});

exports.onPublish = onValueWritten({ ref: "/publish/{acct}", ...WARM }, async (event) => {
  if (!event.data.after.exists()) return;
  await getCore().onPublish(event.params.acct, event.data.after.val());
});

// Keeps the public search index (search/) in step with profiles.
exports.onProfile = onValueWritten("/profiles/{acct}", async (event) => {
  await getCore().onProfile(event.params.acct, event.data.before.val(), event.data.after.val());
});

// End shares that have an end, prune old records.
exports.sweep = onSchedule("every 1 minutes", async () => {
  await getCore().sweep();
});
