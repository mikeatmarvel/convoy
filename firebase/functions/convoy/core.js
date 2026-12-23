"use strict";

/**
 * Convoy identity, following and sharing: the server-side rules.
 *
 * Everything here takes a Realtime Database handle with the Admin SDK's shape (ref(path).get /
 * set / update / remove / transaction), a clock and an ID maker, so the same code runs in Cloud
 * Functions and in the tests against an in-memory database and a fake clock.
 *
 * Paths (see database.rules.json for who can read what):
 *   handles/{handleKey}           acct                                    server only
 *   profiles/{acct}               { handle, driverFirst, followers, following }   any signed-in user
 *   accounts/{acct}               { handle, kind, createdAt, secureBy | securedAt+phone, lastActiveAt, activeDriver }
 *                                 kind "aaos": a car's name, which only ever goes to a car
 *   vehicle/{acct}                { make, model, year, source }
 *   drivers/{acct}/{driverId}     { first, last }
 *   devices/{uid}                 { acct, kind }          accountDevices/{acct}/{uid} { kind, linkedAt }
 *   follows/{acct}/{target}       ts                      followers/{target}/{acct}   ts
 *   blocks/{acct}/{target}        ts
 *   grants/{owner}/{viewer}       { state, scope, sessionId, createdAt, expiresAt, endedAt? }
 *   incoming/{viewer}/{owner}     { state, scope, expiresAt, since }
 *   sessions/{acct}               { id, driverId, publisher, source, startedAt, heartbeatAt }
 *   endedSessions/{acct}/{id}     the same plus { endedAt, reason }, kept 7 days
 *   publish/{acct}                { lat, lng, acc, ts, sessionId }        written by the publisher device
 *   feeds/{viewer}/{owner}        { lat, lng, acc, ts, source, driverFirst, expiresAt }   server only
 *   fcmTokens/{uid}/{address}     true                    where to send this phone's notifications; the phone writes its own
 *   shareAlerts/{acct}/{from}     ts                      server only: when acct was last told that from is sharing with them
 *   wakeTokens/{uid}/{address}    true                    where to reach a sharing iPhone with a silent "send where you are now"
 *   wakes/{acct}                  ts                      server only: when acct's phone was last asked
 *   requestAlerts/{acct}/{from}   ts                      server only: when acct was last told that from wants to connect
 */

const { normalizeHandle, normalizePrefix, handleKey } = require("./handles");

const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

const LIMITS = {
  secureMs: 10 * MINUTE,     // a new @name must be secured (phone verified) within this, or it's released
  // Only shares started by app builds that still offer "This drive" and "1 hour" (see startShare):
  silentMs: 10 * MINUTE,     // no position for this long ends the drive
  maxDriveMs: 12 * HOUR,     // hard cap on one drive
  hourShareMs: HOUR,
  endedGrantKeepMs: DAY,     // ended grants stay this long for "Sharing ended" messages
  endedSessionKeepMs: 7 * DAY,
  maxRecipients: 50,
  searchResults: 10,
  inviteMs: DAY,             // an unanswered share invite lapses after this
  staleMs: 90 * 1000,        // a position older than this is worth asking for again
  wakeEveryMs: 5 * MINUTE,   // ask one phone at most this often, however many people look: iOS drops the rest
  requestAlertMs: 30 * DAY,  // at most one notification about the same person wanting to connect in this long
};

// Per device unless noted: [max calls, window].
const RATE = {
  checkHandle: [30, MINUTE],
  search: [20, MINUTE],
  invite: [20, DAY],         // invites to people who aren't connections, per account
  report: [10, DAY],
  follow: [60, HOUR],
  refresh: [120, HOUR],      // opening Convoy, which asks people's phones for a fresh position
  secure: [20, HOUR],        // new secure codes, per device
};

/** Where the car's QR code points: the web page that verifies a phone number for a code. */
const SECURE_URL = "https://convoy-c1dbd.web.app/s/";
// No 0/O, 1/I/L: codes are read off a car screen and may be typed by hand.
const CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
const MAX_ACCOUNTS_PER_PHONE = 5;
// Pin colors a driver can pick (design system palette; the car app shows the same eight).
const PIN_COLORS = ["#1A73E8", "#D93025", "#188038", "#F29900", "#9334E6", "#12B5CB", "#E52592", "#5F6368"];
// Owner-approved: these @names were set up before phone verification existed.
const PRESECURED = { mmoa1: "+13137174514", angeloq: "+12489807858" };

// Sharing is on until it's stopped. Every grant still carries an end time, because the apps hide a
// share that is past its own; this one never comes (the last second of the year 9999).
const NEVER = 253402300799000;
const isOpen = (g) => !!g && g.scope === "open" && (g.state === "active" || g.state === "invited");

class ConvoyError extends Error {
  /** @param {string} code an HttpsError code  @param {string} reason a stable reason for clients */
  constructor(code, reason, message) {
    super(message || reason);
    this.code = code;
    this.reason = reason;
  }
}

const cleanText = (s, max) => (typeof s === "string" ? s.trim().replace(/\s+/g, " ").slice(0, max) : "");

/** "+1 313…" as a database key: "p1313…". */
const phoneKeyOf = (phone) => phone.replace(/[^0-9+]/g, "").replace("+", "p");

function cleanVehicle(v, now) {
  if (!v || typeof v !== "object") return null;
  const make = cleanText(v.make, 30);
  const model = cleanText(v.model, 40);
  const yearNum = Number(v.year);
  const maxYear = new Date(now).getUTCFullYear() + 2;
  const year = Number.isInteger(yearNum) && yearNum >= 1950 && yearNum <= maxYear ? yearNum : null;
  if (!make && !model && !year) return null;
  return { make, model, year, source: v.source === "car" ? "car" : "manual" };
}

/**
 * @param {(phone: string) => Promise<void>} [forgetPhone] called when a deleted account was the
 *   last one secured by this number, to delete the number's own sign-in
 * @param {(addresses: string[], message: {title: string, body: string, data: Object<string, string>}) => Promise<string[]>} [push]
 *   sends a notification to phones, and answers with the addresses that no longer exist
 * @param {(addresses: string[], data: Object<string, string>) => Promise<string[]>} [wake]
 *   reaches phones without showing anything, and answers with the addresses that no longer exist
 */
function makeCore({ db, now = () => Date.now(), newId, randomCode, forgetPhone, push, wake }) {
  const makeCode = randomCode || (() => {
    const crypto = require("node:crypto");
    let c = "";
    for (let i = 0; i < 8; i++) c += CODE_ALPHABET[crypto.randomInt(CODE_ALPHABET.length)];
    return c;
  });
  const val = async (path) => (await db.ref(path).get()).val();

  async function accountOf(uid) {
    const d = await val(`devices/${uid}`);
    if (!d || !d.acct) throw new ConvoyError("failed-precondition", "no-account", "Create your @name first.");
    return { acct: d.acct, kind: d.kind };
  }

  const isBlocked = async (a, b) => {
    const [ab, ba] = await Promise.all([val(`blocks/${a}/${b}`), val(`blocks/${b}/${a}`)]);
    return !!ab || !!ba;
  };
  const follows = async (a, b) => !!(await val(`follows/${a}/${b}`));
  const isConnection = async (a, b) => (await follows(a, b)) && (await follows(b, a));

  /** Counts a call against a limit; refuses with "rate-limited" once it's used up. */
  async function rateLimit(key, action, uses = 1) {
    const [max, windowMs] = RATE[action];
    const t = now();
    let allowed = true;
    await db.ref(`rateLimits/${key}/${action}`).transaction((cur) => {
      const fresh = !cur || t - cur.start >= windowMs;
      const count = (fresh ? 0 : cur.count) + uses;
      if (count > max) { allowed = false; return undefined; }
      allowed = true;
      return { start: fresh ? t : cur.start, count };
    });
    if (!allowed) throw new ConvoyError("resource-exhausted", "rate-limited", "Too many tries. Wait a bit and try again.");
  }

  async function bump(path, by) {
    // Never recreate a deleted profile just to count on it.
    const parent = path.split("/").slice(0, 2).join("/");
    if (!(await val(parent))) return;
    await db.ref(path).transaction((cur) => Math.max(0, (Number(cur) || 0) + by));
  }

  // ---- Identity ------------------------------------------------------------------------------

  async function checkHandle(raw, uid) {
    if (uid) await rateLimit(uid, "checkHandle");
    const n = normalizeHandle(raw);
    if (!n.ok) return { available: false, reason: n.reason };
    const taken = await val(`handles/${handleKey(n.handle)}`);
    return taken ? { available: false, handle: n.handle, reason: "taken" } : { available: true, handle: n.handle };
  }

  /**
   * Makes the car identity: a permanent account ID, the @name, the first driver and the vehicle.
   * One account per device; the @name is claimed atomically, so of two racing calls one wins.
   */
  async function createAccount(uid, input = {}) {
    const n = normalizeHandle(input.handle);
    if (!n.ok) throw new ConvoyError("invalid-argument", n.reason, "That @name can't be used.");
    const first = cleanText(input.firstName, 30);
    const last = cleanText(input.lastName, 40);
    // The name is optional: without one, others see only the @name. It can be added later (setName).
    const kind = input.kind === "aaos" ? "aaos" : "iphone";
    const t = now();
    const acct = newId();

    const device = await db.ref(`devices/${uid}`).transaction((cur) => (cur ? undefined : { acct, kind, linkedAt: t }));
    if (!device.committed) throw new ConvoyError("already-exists", "has-account", "This device already has an @name.");

    const handle = await db.ref(`handles/${handleKey(n.handle)}`).transaction((cur) => (cur ? undefined : acct));
    if (!handle.committed) {
      await db.ref(`devices/${uid}`).remove();
      throw new ConvoyError("already-exists", "taken", "That @name is taken.");
    }

    const driverId = newId();
    await db.ref().update({
      [`accounts/${acct}`]: {
        handle: n.handle, kind, createdAt: t, secureBy: t + LIMITS.secureMs, lastActiveAt: t, activeDriver: driverId,
      },
      [`profiles/${acct}`]: { handle: n.handle, driverFirst: first || null, followers: 0, following: 0 },
      [`vehicle/${acct}`]: cleanVehicle(input.vehicle, t),
      [`drivers/${acct}/${driverId}`]: { first: first || null, last: last || null },
      [`accountDevices/${acct}/${uid}`]: { kind, linkedAt: t },
    });
    return { acct, handle: n.handle, driverId };
  }

  /** The car's pin color on everyone's map. One of the design system's pin colors. */
  async function setColor(uid, input = {}) {
    const { acct } = await accountOf(uid);
    const color = String(input.color || "").toUpperCase();
    if (!PIN_COLORS.includes(color)) throw new ConvoyError("invalid-argument", "color", "Pick one of the colors shown.");
    await db.ref(`profiles/${acct}/color`).set(color);
    return { color };
  }

  /** Add or change the current driver's name. Only the first name is ever shown to others. */
  async function setName(uid, input = {}) {
    const { acct } = await accountOf(uid);
    const first = cleanText(input.firstName, 30);
    const last = cleanText(input.lastName, 40);
    const account = await val(`accounts/${acct}`);
    const driverId = account && account.activeDriver;
    if (!driverId) throw new ConvoyError("failed-precondition", "no-driver");
    await db.ref().update({
      [`drivers/${acct}/${driverId}`]: { first: first || null, last: last || null },
      [`profiles/${acct}/driverFirst`]: first || null,
    });
    return { firstName: first || null };
  }

  // ---- Share requests ------------------------------------------------------------------------
  //
  // The car starts and stops sharing by writing `shareRequests/{acct}` straight to the database
  // over its open connection (instant, and queued while offline) instead of calling a function.
  // This trigger does the work with the same checks as the callables and answers in
  // `shareResults/{acct}` { id, results?, error?, at }.

  const STALE_REQUEST_MS = 30 * MINUTE;

  async function onShareRequest(acct, req) {
    if (!req || typeof req.id !== "string" || typeof req.uid !== "string") return null;
    const done = await val(`shareResults/${acct}`);
    if (done && done.id === req.id) return done; // already answered (retried trigger)
    const t = now();
    const answer = { id: req.id, at: t };
    try {
      const device = await val(`devices/${req.uid}`);
      if (!device || device.acct !== acct) throw new ConvoyError("permission-denied", "not-your-car");
      // A request queued offline for a long time is not what the driver wants now.
      // Only a request clearly older than 30 minutes (queued while offline) is stale. A car clock
      // that runs ahead is ignored; the car corrects its clock with the server's offset anyway.
      if (typeof req.ts !== "number" || t - req.ts > STALE_REQUEST_MS) throw new ConvoyError("failed-precondition", "stale");
      if (req.action === "start") {
        const recipients = Object.values(req.recipients || {});
        // Builds from before on/off sharing send no scope: they told the driver "this drive".
        const r = await startShare(req.uid, { recipients, scope: req.scope || "drive" });
        answer.results = r.results || {};
      } else if (req.action === "stop") {
        await stopShare(req.uid, {});
      } else {
        throw new ConvoyError("invalid-argument", "action");
      }
    } catch (e) {
      answer.error = e instanceof ConvoyError ? e.reason : "failed";
      if (!(e instanceof ConvoyError)) console.error("share request failed", e);
    }
    await db.ref(`shareResults/${acct}`).set(answer);
    // One line per request in the function log (firebase functions:log --only onShareRequest).
    console.log(`shareRequest ${acct} ${req.action} by ${req.uid}: ${answer.error || JSON.stringify(answer.results || {})} (car clock ${typeof req.ts === "number" ? Math.round((req.ts - t) / 1000) + " s" : "?"} vs server)`);
    return answer;
  }

  // ---- Securing an @name ---------------------------------------------------------------------
  //
  // A new @name must be secured within 10 minutes: the car shows a QR code, the driver's phone
  // opens it and verifies a phone number by SMS. Unsecured accounts are released by the sweep:
  // the @name becomes free again and everything about the account is deleted.
  //
  //   accounts/{acct}  { secureBy } until secured, then { securedAt, phone }   (phone stays private)
  //   secureCodes/{code}  { acct, expiresAt }, or { phoneKey, expiresAt } to get a name back     phones/{phoneKey}/{acct}  ts      server only

  /** A code (and its link) for the car to show as a QR code. Reuses a live one. */
  async function startSecure(uid) {
    const { acct } = await accountOf(uid);
    const account = (await val(`accounts/${acct}`)) || {};
    if (account.securedAt) return { secured: true };
    const t = now();
    if (account.secureCode) {
      const existing = await val(`secureCodes/${account.secureCode}`);
      if (existing && existing.acct === acct && existing.expiresAt > t) {
        return { secured: false, code: account.secureCode, url: SECURE_URL + account.secureCode, secureBy: account.secureBy || null };
      }
    }
    await rateLimit(uid, "secure");
    let code = null;
    for (let i = 0; i < 5 && !code; i++) {
      const c = makeCode();
      const tx = await db.ref(`secureCodes/${c}`).transaction((cur) => (cur ? undefined : { acct, expiresAt: (account.secureBy || t + LIMITS.secureMs) }));
      if (tx.committed) code = c;
    }
    if (!code) throw new ConvoyError("unavailable", "try-again", "Try again.");
    await db.ref(`accounts/${acct}/secureCode`).set(code);
    return { secured: false, code, url: SECURE_URL + code, secureBy: account.secureBy || null };
  }

  /**
   * Called from the web page by a phone signed in with a verified phone number.
   * @param {{uid: string, phone: string|undefined}} who
   */
  async function completeSecure(who, rawCode) {
    if (!who || !who.phone) throw new ConvoyError("unauthenticated", "phone-required", "Add your phone number first.");
    const code = String(rawCode || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
    if (!code) throw new ConvoyError("invalid-argument", "bad-code", "That code isn't valid.");
    const t = now();
    const entry = await val(`secureCodes/${code}`);
    if (!entry || entry.expiresAt <= t) throw new ConvoyError("not-found", "expired", "That took too long. Show a new code in the car.");
    if (entry.carSignIn) return { signIn: true, names: await carNamesOf(who) };
    const account = await val(`accounts/${entry.acct}`);
    if (!account) throw new ConvoyError("not-found", "released", "That name went back to being free. Choose it again in the car.");
    const phoneKey = phoneKeyOf(who.phone);
    if (!account.securedAt) {
      const owned = Object.keys((await val(`phones/${phoneKey}`)) || {});
      if (!owned.includes(entry.acct) && owned.length >= MAX_ACCOUNTS_PER_PHONE) {
        throw new ConvoyError("resource-exhausted", "too-many", "This number already keeps 5 names, the most it can.");
      }
      await db.ref().update({
        [`accounts/${entry.acct}/securedAt`]: t,
        [`accounts/${entry.acct}/phone`]: who.phone,
        [`accounts/${entry.acct}/secureBy`]: null,
        [`accounts/${entry.acct}/secureCode`]: null,
        [`phones/${phoneKey}/${entry.acct}`]: t,
        [`secureCodes/${code}`]: null,
      });
    }
    return { handle: account.handle, secured: true };
  }

  /**
   * Getting a name back after a reinstall or on a new phone. First, whoever just verified a phone
   * number learns which iPhone names it keeps, with a code that lets one device take one of them.
   * A name that lives in a car stays there: the phone and the car each have their own.
   * @param {{uid: string, phone: string|undefined}} who
   */
  async function findNames(who) {
    if (!who || !who.phone) throw new ConvoyError("unauthenticated", "phone-required", "Add your phone number first.");
    await rateLimit(who.uid, "secure");
    const t = now();
    const phoneKey = phoneKeyOf(who.phone);
    const owned = Object.keys((await val(`phones/${phoneKey}`)) || {});
    const rows = await Promise.all(owned.map(async (acct) => {
      const [account, inCar] = await Promise.all([val(`accounts/${acct}`), livesInCar(acct)]);
      return account && account.securedAt && !inCar && account.kind !== "aaos" ? account.handle : null;
    }));
    const names = rows.filter(Boolean).sort();
    if (!names.length) {
      // Checking a number that keeps nothing shouldn't leave a sign-in behind for it.
      if (!owned.length && forgetPhone) { try { await forgetPhone(who.phone); } catch (e) { console.error("phone sign-in not deleted", e); } }
      return { names };
    }
    for (let i = 0; i < 5; i++) {
      const code = makeCode();
      const tx = await db.ref(`secureCodes/${code}`).transaction((cur) => (cur ? undefined : { phoneKey, expiresAt: t + LIMITS.secureMs }));
      if (tx.committed) return { names, code };
    }
    throw new ConvoyError("unavailable", "try-again", "Try again.");
  }

  /**
   * The person's other phone names kept with the same number, so search can leave them out: you
   * don't add yourself. Cars stay findable, so a phone can still add its own car.
   */
  async function myOtherNames(uid) {
    const { acct: me } = await accountOf(uid);
    const phone = await val(`accounts/${me}/phone`);
    if (!phone) return { accts: [] };
    const owned = Object.keys((await val(`phones/${phoneKeyOf(phone)}`)) || {}).filter((a) => a !== me);
    const kept = await Promise.all(owned.map(async (a) => ((await livesInCar(a)) ? null : a)));
    return { accts: kept.filter(Boolean).sort() };
  }

  const livesInCar = async (acct) =>
    Object.values((await val(`accountDevices/${acct}`)) || {}).some((d) => d && d.kind === "aaos");

  /** A car's name: made in a car, or in one now. It only ever goes to a car, never to a phone. */
  const isCarName = async (acct) => (await val(`accounts/${acct}/kind`)) === "aaos" || (await livesInCar(acct));

  /** The car names this verified number keeps, sorted. */
  async function carNamesOf(who) {
    const owned = Object.keys((await val(`phones/${phoneKeyOf(who.phone)}`)) || {});
    const rows = await Promise.all(owned.map(async (acct) => {
      const account = await val(`accounts/${acct}`);
      return account && account.securedAt && (await isCarName(acct)) ? account.handle : null;
    }));
    return rows.filter(Boolean).sort();
  }

  /**
   * Then this device takes the name, people and all. The phone it was on before lets go of it, and
   * any sharing from there stops: nobody sees the new phone until its owner shares again.
   */
  async function reclaimName(uid, input = {}) {
    const t = now();
    const code = String(input.code || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
    const entry = code && (await val(`secureCodes/${code}`));
    if (!entry || !entry.phoneKey || entry.expiresAt <= t) throw new ConvoyError("not-found", "expired", "That took too long. Try again.");
    const n = normalizeHandle(input.handle);
    const acct = n.ok && (await val(`handles/${handleKey(n.handle)}`));
    if (!acct || !(await val(`phones/${entry.phoneKey}/${acct}`)) || (await isCarName(acct))) {
      throw new ConvoyError("permission-denied", "not-yours", "That name isn't kept with this number.");
    }
    const device = await db.ref(`devices/${uid}`).transaction((cur) => (
      cur && cur.acct !== acct ? undefined : { acct, kind: "iphone", linkedAt: t }));
    if (!device.committed) throw new ConvoyError("already-exists", "has-account", "This iPhone already has a name.");

    const others = Object.keys((await val(`accountDevices/${acct}`)) || {}).filter((d) => d !== uid);
    const session = await val(`sessions/${acct}`);
    if (session && session.publisher !== uid) await endSession(acct, "moved");
    const updates = {
      [`accountDevices/${acct}/${uid}`]: { kind: "iphone", linkedAt: t },
      [`accounts/${acct}/lastActiveAt`]: t,
      [`shareRequests/${acct}`]: null, [`shareResults/${acct}`]: null,
      [`secureCodes/${code}`]: null,
    };
    for (const d of others) {
      updates[`devices/${d}`] = null; updates[`accountDevices/${acct}/${d}`] = null; updates[`fcmTokens/${d}`] = null; updates[`wakeTokens/${d}`] = null;
    }
    await db.ref().update(updates);
    return { acct, handle: n.handle };
  }

  // ---- Signing a car out and in ---------------------------------------------------------------
  //
  // A car's @name stays kept with its phone number when the car signs out, so it can sign in again
  // (this car or another) by scanning a QR code with that phone. The name is on one car at a time.

  /** A code (and its link) for a car with no name to show as a QR code: "Sign in with your phone". */
  async function startCarSignIn(uid) {
    const d = await val(`devices/${uid}`);
    if (d && d.acct) throw new ConvoyError("already-exists", "has-account", "Sign out first.");
    await rateLimit(uid, "secure");
    const t = now();
    for (let i = 0; i < 5; i++) {
      const code = makeCode();
      const tx = await db.ref(`secureCodes/${code}`).transaction((cur) => (cur ? undefined : { carSignIn: uid, expiresAt: t + LIMITS.secureMs }));
      if (tx.committed) return { code, url: SECURE_URL + code + "?in" };
    }
    throw new ConvoyError("unavailable", "try-again", "Try again.");
  }

  /**
   * From the web page, after the number is verified: puts one of the number's car names on the car
   * that showed the code. Another car that had it lets go, and any sharing from there stops.
   * @param {{uid: string, phone: string|undefined}} who
   */
  async function pickCarName(who, input = {}) {
    if (!who || !who.phone) throw new ConvoyError("unauthenticated", "phone-required", "Add your phone number first.");
    const t = now();
    const code = String(input.code || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
    const entry = code && (await val(`secureCodes/${code}`));
    if (!entry || !entry.carSignIn || entry.expiresAt <= t) throw new ConvoyError("not-found", "expired", "That took too long. Show a new code in the car.");
    const n = normalizeHandle(input.handle);
    const acct = n.ok && (await val(`handles/${handleKey(n.handle)}`));
    const account = acct && (await val(`accounts/${acct}`));
    if (!account || !account.securedAt || !(await val(`phones/${phoneKeyOf(who.phone)}/${acct}`)) || !(await isCarName(acct))) {
      throw new ConvoyError("permission-denied", "not-yours", "That name isn't kept with this number.");
    }
    const car = entry.carSignIn;
    const device = await db.ref(`devices/${car}`).transaction((cur) => (
      cur && cur.acct !== acct ? undefined : { acct, kind: "aaos", linkedAt: t }));
    if (!device.committed) throw new ConvoyError("already-exists", "has-account", "That car already has a name. Sign out there first.");

    const others = Object.keys((await val(`accountDevices/${acct}`)) || {}).filter((d) => d !== car);
    const session = await val(`sessions/${acct}`);
    if (session && session.publisher !== car) await endSession(acct, "moved");
    const updates = {
      [`accountDevices/${acct}/${car}`]: { kind: "aaos", linkedAt: t },
      [`accounts/${acct}/kind`]: "aaos",
      [`accounts/${acct}/lastActiveAt`]: t,
      [`shareRequests/${acct}`]: null, [`shareResults/${acct}`]: null,
      [`secureCodes/${code}`]: null,
    };
    for (const d of others) { updates[`devices/${d}`] = null; updates[`accountDevices/${acct}/${d}`] = null; }
    await db.ref().update(updates);
    return { handle: account.handle };
  }

  /**
   * The car lets go of its @name. The name, its people and its settings stay, kept with the phone
   * number, ready to sign in again. Sharing from the car stops. A name that isn't kept with a number
   * yet can't sign out: it would be lost, so the car asks to keep it first.
   */
  async function signOut(uid) {
    const d = await val(`devices/${uid}`);
    if (!d || !d.acct) return { signedOut: true };
    const acct = d.acct;
    const account = (await val(`accounts/${acct}`)) || {};
    if (!account.securedAt) throw new ConvoyError("failed-precondition", "not-secured", "Keep your @name first.");
    if ((await val(`sessions/${acct}`)) || (await activeGrantCount(acct)) > 0) await endSession(acct, "signed-out", "revoked");
    await db.ref().update({
      [`devices/${uid}`]: null,
      [`accountDevices/${acct}/${uid}`]: null,
      [`accounts/${acct}/kind`]: d.kind === "aaos" ? "aaos" : (account.kind || null),
      [`shareRequests/${acct}`]: null, [`shareResults/${acct}`]: null,
    });
    return { signedOut: true };
  }

  /**
   * Accounts secured by the owner's say-so before the web page existed: @handle → phone number.
   * Applied once each by the sweep (marked in meta/presecured).
   */
  async function applyPresecured() {
    for (const [handle, phone] of Object.entries(PRESECURED)) {
      if (await val(`meta/presecured/${handleKey(handle)}`)) continue;
      const acct = await val(`handles/${handleKey(handle)}`);
      const t = now();
      const updates = { [`meta/presecured/${handleKey(handle)}`]: t };
      if (acct && (await val(`accounts/${acct}`))) {
        Object.assign(updates, {
          [`accounts/${acct}/securedAt`]: t, [`accounts/${acct}/phone`]: phone, [`accounts/${acct}/secureBy`]: null,
          [`phones/${phoneKeyOf(phone)}/${acct}`]: t,
        });
      }
      await db.ref().update(updates);
    }
  }

  /**
   * The person deleted their account: everything about it goes, for good, and the @name is free
   * again. Any sharing ends at once. Asking again (a retry after a lost answer) is fine.
   * Reports made about or by the account are kept, as a safety record.
   */
  async function deleteAccount(uid) {
    const d = await val(`devices/${uid}`);
    if (!d || !d.acct) return { deleted: true };
    const phone = await val(`accounts/${d.acct}/phone`);
    await releaseAccount(d.acct, "deleted");
    if (phone && forgetPhone && !(await val(`phones/${phoneKeyOf(phone)}`))) {
      // The account is already gone, so a failure here mustn't look like the deletion failed.
      try { await forgetPhone(phone); } catch (e) { console.error("phone sign-in not deleted", e); }
    }
    return { deleted: true };
  }

  /** Deletes an account and frees its @name: not secured in time, or deleted by its owner. */
  async function releaseAccount(acct, reason = "not-secured") {
    const account = await val(`accounts/${acct}`);
    if (!account) return false;
    const t = now();
    const [profile, devices, following, followers, grants, incoming, alerts, shareAlerts] = await Promise.all([
      val(`profiles/${acct}`), val(`accountDevices/${acct}`), val(`follows/${acct}`), val(`followers/${acct}`),
      val(`grants/${acct}`), val(`incoming/${acct}`), val("requestAlerts"), val("shareAlerts"),
    ]);
    if (await val(`sessions/${acct}`)) await endSession(acct, "released");
    const updates = {
      [`accounts/${acct}`]: null, [`profiles/${acct}`]: null, [`vehicle/${acct}`]: null, [`drivers/${acct}`]: null,
      [`accountDevices/${acct}`]: null, [`follows/${acct}`]: null, [`followers/${acct}`]: null, [`blocks/${acct}`]: null,
      [`grants/${acct}`]: null, [`incoming/${acct}`]: null, [`feeds/${acct}`]: null, [`publish/${acct}`]: null,
      [`endedSessions/${acct}`]: null, [`shareRequests/${acct}`]: null, [`shareResults/${acct}`]: null,
      [`diag/${acct}`]: null, [`rateLimits/${acct}`]: null, [`requestAlerts/${acct}`]: null, [`shareAlerts/${acct}`]: null, [`wakes/${acct}`]: null,
      // No record of a person who asked to be deleted.
      [`releasedAccounts/${acct}`]: reason === "deleted" ? null : { handle: account.handle, reason, at: t },
    };
    if (account.phone) updates[`phones/${phoneKeyOf(account.phone)}/${acct}`] = null;
    if (account.handle && (await val(`handles/${handleKey(account.handle)}`)) === acct) updates[`handles/${handleKey(account.handle)}`] = null;
    if (account.secureCode) updates[`secureCodes/${account.secureCode}`] = null;
    for (const uid of Object.keys(devices || {})) { updates[`devices/${uid}`] = null; updates[`fcmTokens/${uid}`] = null; updates[`wakeTokens/${uid}`] = null; }
    for (const [to, byFrom] of Object.entries(alerts || {})) if (to !== acct && byFrom[acct]) updates[`requestAlerts/${to}/${acct}`] = null;
    for (const [to, byFrom] of Object.entries(shareAlerts || {})) if (to !== acct && byFrom[acct]) updates[`shareAlerts/${to}/${acct}`] = null;
    for (const target of Object.keys(following || {})) updates[`followers/${target}/${acct}`] = null;
    for (const src of Object.keys(followers || {})) updates[`follows/${src}/${acct}`] = null;
    for (const viewer of Object.keys(grants || {})) { updates[`incoming/${viewer}/${acct}`] = null; updates[`feeds/${viewer}/${acct}`] = null; }
    for (const owner of Object.keys(incoming || {})) updates[`grants/${owner}/${acct}`] = null;
    if (profile) Object.assign(updates, indexUpdates(acct, profile, null));
    await db.ref().update(updates);
    await Promise.all([
      ...Object.keys(following || {}).map((target) => bump(`profiles/${target}/followers`, -1)),
      ...Object.keys(followers || {}).map((src) => bump(`profiles/${src}/following`, -1)),
    ]);
    return true;
  }

  /**
   * Releases accounts past their secure window. The window never runs while the account is
   * sharing: it's paused (secureBy cleared) and starts again, a full 10 minutes, once sharing
   * ends. Accounts from before the rule get their first window the same way.
   */
  async function releaseUnsecured() {
    const t = now();
    await applyPresecured();
    const [accounts, sessions, codes] = await Promise.all([val("accounts"), val("sessions"), val("secureCodes")]);
    const released = [];
    const updates = {};
    // Codes from findNames that nobody used.
    for (const [code, c] of Object.entries(codes || {})) if (c && (c.phoneKey || c.carSignIn) && c.expiresAt <= t) updates[`secureCodes/${code}`] = null;
    for (const [acct, a] of Object.entries(accounts || {})) {
      if (!a || a.securedAt) continue;
      const sharing = !!(sessions && sessions[acct]);
      if (sharing) { if (a.secureBy) updates[`accounts/${acct}/secureBy`] = null; continue; }
      if (!a.secureBy) { updates[`accounts/${acct}/secureBy`] = t + LIMITS.secureMs; continue; }
      if (a.secureBy <= t) { await releaseAccount(acct); released.push(acct); }
    }
    if (Object.keys(updates).length) await db.ref().update(updates);
    return released;
  }

  // ---- Following ---------------------------------------------------------------------------

  /** Cars whose @name starts with the text typed. Never returns location or private details. */
  async function searchHandle(uid, raw) {
    const { acct: me } = await accountOf(uid);
    await rateLimit(uid, "search");
    const p = normalizePrefix(raw);
    if (!p) return [];
    const key = handleKey(p);
    const snap = await db.ref("handles").orderByKey().startAt(key).endAt(`${key}`)
      .limitToFirst(LIMITS.searchResults + 1).get();
    const found = Object.values(snap.val() || {}).filter((acct) => acct !== me);
    // All lookups at once: one round of reads instead of five per result.
    const rows = await Promise.all(found.map(async (acct) => {
      const [blocked, prof, following, followsYou] = await Promise.all([
        isBlocked(me, acct), val(`profiles/${acct}`), follows(me, acct), follows(acct, me),
      ]);
      if (blocked || !prof) return null;
      return { acct, handle: prof.handle, driverFirst: prof.driverFirst || null, followers: prof.followers || 0, following, followsYou };
    }));
    const out = rows.filter(Boolean);
    return out.sort((a, b) => a.handle.localeCompare(b.handle)).slice(0, LIMITS.searchResults);
  }

  async function follow(uid, target) {
    const { acct: me } = await accountOf(uid);
    if (typeof target !== "string" || !target) throw new ConvoyError("invalid-argument", "target");
    if (target === me) throw new ConvoyError("invalid-argument", "self", "That's you.");
    const [exists, blocked, already] = await Promise.all([val(`profiles/${target}`), isBlocked(me, target), follows(me, target)]);
    if (!exists) throw new ConvoyError("not-found", "not-found", "Car not found.");
    if (blocked) throw new ConvoyError("permission-denied", "unavailable", "You can't follow this car.");
    if (!already) {
      await rateLimit(uid, "follow");
      const t = now();
      await db.ref().update({ [`follows/${me}/${target}`]: t, [`followers/${target}/${me}`]: t });
      await Promise.all([bump(`profiles/${target}/followers`, 1), bump(`profiles/${me}/following`, 1)]);
      // Following someone who already follows you is saying yes to them, not asking.
      if (!(await follows(target, me))) await alertRequest(me, target);
    }
    // Following never shares location, in either direction.
    return { following: true, connected: await isConnection(me, target) };
  }

  /**
   * Tells someone's iPhone that `from` wants to connect. One notification per person asking, however
   * often they ask or share, so it can't be used to pester. Never fails the request itself.
   */
  async function alertRequest(from, to) {
    await tell(from, to, "requestAlerts", (prof, at) => ({
      title: `${prof.driverFirst || at} wants to connect`,
      body: prof.driverFirst ? `Open Convoy to approve ${at} or say no thanks.` : "Open Convoy to approve or say no thanks.",
      data: { type: "request", acct: from }, // not "from": Firebase keeps that name for itself
    }));
  }

  /**
   * Tells someone's iPhone that `from` is sharing with them, when they don't share back: seeing each
   * other takes a yes from both, and theirs is one tap. The same person at most once a month.
   */
  async function alertShareBack(from, to) {
    const back = await val(`grants/${to}/${from}`).catch(() => null);
    if (back && (back.state === "active" || back.state === "invited")) return;
    await tell(from, to, "shareAlerts", (prof, at) => ({
      title: `${prof.driverFirst || at} is sharing with you`,
      body: `Open Convoy to share back, so ${prof.driverFirst || at} sees you too.`,
      data: { type: "shareback", acct: from },
    }), true);
  }

  /** One notification about `from` to the phones (and cars) of `to`, unless `log` says it's too soon. */
  async function tell(from, to, log, message, iphonesOnly = false) {
    if (!push) return;
    try {
      const devices = (await val(`accountDevices/${to}`)) || {};
      const uids = Object.keys(devices).filter((u) => !iphonesOnly || devices[u].kind === "iphone");
      const byUid = await Promise.all(uids.map(async (u) => [u, Object.keys((await val(`fcmTokens/${u}`)) || {})]));
      const addresses = byUid.flatMap(([, a]) => a);
      if (!addresses.length) return;
      const prof = await val(`profiles/${from}`);
      if (!prof) return;
      const t = now();
      const first = await db.ref(`${log}/${to}/${from}`).transaction((cur) => (cur && t - cur < LIMITS.requestAlertMs ? undefined : t));
      if (!first.committed) return;
      const gone = await push(addresses, message(prof, `@${prof.handle}`));
      const updates = {};
      for (const [u, list] of byUid) for (const a of list) if ((gone || []).includes(a)) updates[`fcmTokens/${u}/${a}`] = null;
      if (Object.keys(updates).length) await db.ref().update(updates);
    } catch (e) { console.error("notification not sent", e); }
  }

  async function unfollow(uid, target) {
    const { acct: me } = await accountOf(uid);
    if (await follows(me, target)) {
      await db.ref().update({ [`follows/${me}/${target}`]: null, [`followers/${target}/${me}`]: null });
      await Promise.all([bump(`profiles/${target}/followers`, -1), bump(`profiles/${me}/following`, -1)]);
    }
    return { following: false };
  }

  /** Remove someone who follows this car. They can follow again unless blocked. Shares are untouched. */
  async function removeFollower(uid, follower) {
    const { acct: me } = await accountOf(uid);
    if (typeof follower !== "string" || !follower) throw new ConvoyError("invalid-argument", "target");
    if (await follows(follower, me)) {
      await db.ref().update({ [`follows/${follower}/${me}`]: null, [`followers/${me}/${follower}`]: null });
      await Promise.all([bump(`profiles/${me}/followers`, -1), bump(`profiles/${follower}/following`, -1)]);
    }
    return { removed: true };
  }

  // ---- Sharing -----------------------------------------------------------------------------

  // A position's time comes from the car. If it's far from the server's clock (a car with a wrong
  // clock), trust the server's: viewers judge "Live" against the server clock too.
  const CLOCK_SLACK_MS = 5 * MINUTE;
  const fixTime = (ts) => {
    const t = now();
    return typeof ts === "number" && Math.abs(t - ts) <= CLOCK_SLACK_MS ? Math.min(ts, t) : t;
  };
  const feedEntry = (pub, session, grant, driverFirst) => ({
    lat: pub.lat, lng: pub.lng, acc: pub.acc ?? null, ts: fixTime(pub.ts),
    source: session.source, driverFirst: driverFirst || null, expiresAt: grant.expiresAt,
  });

  /** Ends one grant: the viewer's feed entry and incoming row go at once. */
  function endGrantUpdates(owner, viewer, grant, state, t) {
    return {
      [`grants/${owner}/${viewer}`]: { ...grant, state, endedAt: t },
      [`incoming/${viewer}/${owner}`]: null,
      [`feeds/${viewer}/${owner}`]: null,
    };
  }

  /**
   * Ends the drive's sharing session: every grant from it ends, every feed and the last position
   * are deleted. `grantState` is "expired" when time or the drive ran out, "revoked" when the
   * sharer stopped.
   */
  async function endSession(acct, reason, grantState = "expired") {
    const session = await val(`sessions/${acct}`);
    const grants = (await val(`grants/${acct}`)) || {};
    const t = now();
    const updates = {};
    for (const [viewer, g] of Object.entries(grants)) {
      if (g && (g.state === "active" || g.state === "invited") && (!session || g.sessionId === session.id)) {
        Object.assign(updates, endGrantUpdates(acct, viewer, g, grantState, t));
      }
    }
    updates[`publish/${acct}`] = null;
    updates[`sessions/${acct}`] = null;
    if (session) updates[`endedSessions/${acct}/${session.id}`] = { ...session, endedAt: t, reason };
    await db.ref().update(updates);
  }

  /** Active grants plus invites still waiting for an answer: a drive with either keeps going. */
  async function activeGrantCount(acct) {
    const grants = (await val(`grants/${acct}`)) || {};
    return Object.values(grants).filter((g) => g && (g.state === "active" || g.state === "invited")).length;
  }

  /**
   * Share location with chosen people until it's stopped (scope "open"). Each grant is one direction.
   * "drive" and "hour" are what older app builds send. People who picked those were promised an end,
   * so it's kept: an hour, or the end of the drive (10 minutes of silence, 12 hours at most).
   * A connection (both follow each other), or someone already sharing with you ("Share mine"),
   * gets the share at once. Anyone else gets an invite and sees nothing until they accept.
   */
  async function startShare(uid, input = {}) {
    const { acct: me, kind } = await accountOf(uid);
    const scope = input.scope;
    if (scope !== "open" && scope !== "drive" && scope !== "hour") throw new ConvoyError("invalid-argument", "scope");
    const recipients = [...new Set(Array.isArray(input.recipients) ? input.recipients.filter((r) => typeof r === "string" && r) : [])];
    if (!recipients.length) throw new ConvoyError("invalid-argument", "recipients", "Choose who to share with.");
    if (recipients.length > LIMITS.maxRecipients) throw new ConvoyError("invalid-argument", "too-many");

    const t = now();
    let session = await val(`sessions/${me}`);
    if (session && session.publisher !== uid) {
      throw new ConvoyError("failed-precondition", "publisher-elsewhere", "This car is already sharing from another device.");
    }
    const updates = {};
    if (!session) {
      const account = await val(`accounts/${me}`);
      session = {
        id: newId(), driverId: (account && account.activeDriver) || null, publisher: uid,
        source: kind === "aaos" ? "car" : "phone", startedAt: t, heartbeatAt: t,
      };
      updates[`sessions/${me}`] = session;
    }
    const sessionEnd = session.startedAt + LIMITS.maxDriveMs;
    const expiresAt = scope === "open" ? NEVER : scope === "hour" ? Math.min(t + LIMITS.hourShareMs, sessionEnd) : sessionEnd;

    const results = {};
    const granted = [];
    const invitees = [];
    // Every recipient's checks at once: one round of reads, not five per person.
    const checks = await Promise.all(recipients.map(async (r) => {
      if (r === me) return { r, self: true };
      const [profile, blocked, theirs, connected, existing] = await Promise.all([
        val(`profiles/${r}`), isBlocked(me, r), val(`grants/${r}/${me}`), isConnection(me, r), val(`grants/${me}/${r}`),
      ]);
      return { r, profile, blocked, theirs, connected, existing };
    }));
    for (const { r, self, profile, blocked, theirs, connected, existing } of checks) {
      if (self) { results[r] = "self"; continue; }
      if (!profile || blocked) { results[r] = "unavailable"; continue; }
      const sharingWithMe = !!theirs && (theirs.state === "active" || theirs.state === "invited");
      if (connected || sharingWithMe) {
        const grant = { state: "active", scope, sessionId: session.id, createdAt: t, expiresAt };
        updates[`grants/${me}/${r}`] = grant;
        updates[`incoming/${r}/${me}`] = { state: "active", scope, expiresAt, since: t };
        granted.push([r, grant]);
        results[r] = "active";
      } else {
        if (existing && existing.state === "invited" && existing.sessionId === session.id) { results[r] = "invited"; continue; }
        invitees.push(r);
      }
    }
    if (invitees.length) {
      // Invites to people who aren't connections are limited, to stop spam.
      try { await rateLimit(me, "invite", invitees.length); } catch (e) {
        for (const r of invitees) results[r] = "rate-limited";
        invitees.length = 0;
      }
      for (const r of invitees) {
        updates[`grants/${me}/${r}`] = {
          state: "invited", scope, sessionId: session.id, createdAt: t, expiresAt, inviteExpiresAt: t + LIMITS.inviteMs,
        };
        updates[`incoming/${r}/${me}`] = { state: "invited", scope, expiresAt, since: t };
        results[r] = "invited";
      }
    }
    if (!granted.length && !invitees.length) {
      // Nothing to share: don't leave a session (and position writes) running for no one.
      if (updates[`sessions/${me}`]) delete updates[`sessions/${me}`];
      if (Object.keys(updates).length) await db.ref().update(updates);
      return { sessionId: null, results };
    }
    // Viewers see the latest position straight away if the drive is already publishing.
    const pub = await val(`publish/${me}`);
    if (pub && pub.sessionId === session.id) {
      const prof = await val(`profiles/${me}`);
      for (const [r, grant] of granted) updates[`feeds/${r}/${me}`] = feedEntry(pub, session, grant, prof && prof.driverFirst);
    }
    await db.ref().update(updates);
    await Promise.all([...invitees.map((r) => alertRequest(me, r)), ...granted.map(([r]) => alertShareBack(me, r))]);
    return { sessionId: session.id, results };
  }

  /**
   * Someone opened Convoy: ask the phones of the people sharing with them, right now, for a fresh
   * position. Nobody has to touch those phones. Only a running share is asked, only its own
   * publishing phone, and the phone answers the usual way (publish), so this shows nobody anything
   * they couldn't already see. People whose position is current aren't disturbed.
   */
  async function refreshPeople(uid) {
    const { acct: me } = await accountOf(uid);
    if (!wake) return { asked: 0 };
    await rateLimit(uid, "refresh");
    const t = now();
    const incoming = (await val(`incoming/${me}`)) || {};
    const owners = Object.keys(incoming).filter((o) => incoming[o] && incoming[o].state === "active" && incoming[o].expiresAt > t);
    const asked = await Promise.all(owners.map(async (owner) => {
      try {
        const [feed, grant, session, blocked] = await Promise.all([
          val(`feeds/${me}/${owner}`), val(`grants/${owner}/${me}`), val(`sessions/${owner}`), isBlocked(me, owner),
        ]);
        if (blocked || !session || !grant || grant.state !== "active" || grant.expiresAt <= t) return false;
        if (feed && t - feed.ts < LIMITS.staleMs) return false;
        const addresses = Object.keys((await val(`wakeTokens/${session.publisher}`)) || {});
        if (!addresses.length) return false;
        const turn = await db.ref(`wakes/${owner}`).transaction((cur) => (cur && t - cur < LIMITS.wakeEveryMs ? undefined : t));
        if (!turn.committed) return false;
        const gone = (await wake(addresses, { type: "locate" })) || [];
        const updates = {};
        for (const a of addresses) if (gone.includes(a)) updates[`wakeTokens/${session.publisher}/${a}`] = null;
        if (Object.keys(updates).length) await db.ref().update(updates);
        return addresses.length > gone.length;
      } catch (e) { console.error("phone not asked", e); return false; }
    }));
    return { asked: asked.filter(Boolean).length };
  }

  /** The viewer accepts a share invite: from now on they see the sharer, one direction only. */
  async function acceptInvite(uid, input = {}) {
    const { acct: me } = await accountOf(uid);
    const owner = typeof input.owner === "string" ? input.owner : "";
    const g = owner && (await val(`grants/${owner}/${me}`));
    const t = now();
    if (!g || g.state !== "invited" || (g.inviteExpiresAt && g.inviteExpiresAt <= t) || g.expiresAt <= t) {
      throw new ConvoyError("failed-precondition", "invite-gone", "This invite has ended.");
    }
    if (await isBlocked(me, owner)) throw new ConvoyError("permission-denied", "unavailable");
    const grant = { ...g, state: "active", acceptedAt: t };
    delete grant.inviteExpiresAt;
    const updates = {
      [`grants/${owner}/${me}`]: grant,
      [`incoming/${me}/${owner}`]: { state: "active", scope: g.scope, expiresAt: g.expiresAt, since: t },
    };
    const [session, pub, prof] = await Promise.all([val(`sessions/${owner}`), val(`publish/${owner}`), val(`profiles/${owner}`)]);
    if (session && pub && pub.sessionId === session.id && session.id === g.sessionId) {
      updates[`feeds/${me}/${owner}`] = feedEntry(pub, session, grant, prof && prof.driverFirst);
    }
    await db.ref().update(updates);
    return { accepted: true };
  }

  async function declineInvite(uid, input = {}) {
    const { acct: me } = await accountOf(uid);
    const owner = typeof input.owner === "string" ? input.owner : "";
    const g = owner && (await val(`grants/${owner}/${me}`));
    if (g && g.state === "invited") await db.ref().update(endGrantUpdates(owner, me, g, "declined", now()));
    if (owner && (await activeGrantCount(owner)) === 0 && (await val(`sessions/${owner}`))) await endSession(owner, "no-recipients");
    return { declined: true };
  }

  // ---- Blocking and reporting --------------------------------------------------------------

  /** Block: ends sharing both ways at once, removes follows both ways, and refuses new ones. */
  async function block(uid, target) {
    const { acct: me } = await accountOf(uid);
    if (typeof target !== "string" || !target || target === me) throw new ConvoyError("invalid-argument", "target");
    const t = now();
    const updates = { [`blocks/${me}/${target}`]: t };
    for (const [owner, viewer] of [[me, target], [target, me]]) {
      const g = await val(`grants/${owner}/${viewer}`);
      if (g && (g.state === "active" || g.state === "invited")) Object.assign(updates, endGrantUpdates(owner, viewer, g, "blocked", t));
      if (await follows(owner, viewer)) {
        updates[`follows/${owner}/${viewer}`] = null;
        updates[`followers/${viewer}/${owner}`] = null;
      }
    }
    const unfollowed = [[me, target], [target, me]].filter(([a, b]) => updates[`follows/${a}/${b}`] === null);
    await db.ref().update(updates);
    await Promise.all(unfollowed.flatMap(([a, b]) => [bump(`profiles/${b}/followers`, -1), bump(`profiles/${a}/following`, -1)]));
    for (const owner of [me, target]) {
      if ((await val(`sessions/${owner}`)) && (await activeGrantCount(owner)) === 0) await endSession(owner, "no-recipients");
    }
    return { blocked: true };
  }

  async function unblock(uid, target) {
    const { acct: me } = await accountOf(uid);
    await db.ref(`blocks/${me}/${target}`).remove();
    return { blocked: false };
  }

  const REPORT_REASONS = new Set(["spam", "harassment", "impersonation", "other"]);

  async function report(uid, input = {}) {
    const { acct: me } = await accountOf(uid);
    const target = typeof input.acct === "string" ? input.acct : "";
    if (!target || target === me || !(await val(`profiles/${target}`))) throw new ConvoyError("invalid-argument", "target");
    const reason = REPORT_REASONS.has(input.reason) ? input.reason : "other";
    await rateLimit(me, "report");
    const prof = await val(`profiles/${target}`);
    // The report keeps the public profile as it was, never any location.
    await db.ref(`reports/${newId()}`).set({ from: me, target, handle: prof.handle, reason, ts: now() });
    return { reported: true };
  }

  /**
   * Older app builds only: add time to this drive's 1-hour shares (an hour by default), never past the 12-hour cap on one
   * drive. "This drive" shares already last until the drive ends, so they don't change.
   */
  async function extendShare(uid, input = {}) {
    const { acct: me } = await accountOf(uid);
    const session = await val(`sessions/${me}`);
    if (!session) throw new ConvoyError("failed-precondition", "not-sharing", "You're not sharing.");
    const addMs = Math.min(Math.max(Number(input.minutes) || 60, 15), 180) * MINUTE;
    const t = now();
    const cap = session.startedAt + LIMITS.maxDriveMs;
    const grants = (await val(`grants/${me}`)) || {};
    const updates = {};
    let until = null;
    for (const [viewer, g] of Object.entries(grants)) {
      if (!g || g.scope !== "hour" || g.sessionId !== session.id || (g.state !== "active" && g.state !== "invited")) continue;
      const expiresAt = Math.min(Math.max(g.expiresAt, t) + addMs, cap);
      updates[`grants/${me}/${viewer}/expiresAt`] = expiresAt;
      if (await val(`incoming/${viewer}/${me}`)) updates[`incoming/${viewer}/${me}/expiresAt`] = expiresAt;
      if (await val(`feeds/${viewer}/${me}`)) updates[`feeds/${viewer}/${me}/expiresAt`] = expiresAt;
      until = Math.max(until || 0, expiresAt);
    }
    if (until === null) return { extended: false };
    await db.ref().update(updates);
    return { extended: true, until, capped: until >= cap };
  }

  /** Stop sharing with one viewer, or with everyone (no viewer given). */
  async function stopShare(uid, input = {}) {
    const { acct: me } = await accountOf(uid);
    const viewer = typeof input.viewer === "string" && input.viewer ? input.viewer : null;
    if (!viewer) {
      await endSession(me, "stopped", "revoked");
      return { stopped: "all" };
    }
    const g = await val(`grants/${me}/${viewer}`);
    if (g && (g.state === "active" || g.state === "invited")) {
      await db.ref().update(endGrantUpdates(me, viewer, g, "revoked", now()));
    }
    if ((await activeGrantCount(me)) === 0) await endSession(me, "no-recipients", "revoked");
    return { stopped: viewer };
  }

  /**
   * A position arrived at publish/{acct}. Rules already limit writes to the session's publisher;
   * this copies it to every viewer with an active, unexpired grant and nobody else.
   */
  async function onPublish(acct, pub) {
    if (!pub) return { delivered: 0 };
    const session = await val(`sessions/${acct}`);
    if (!session || pub.sessionId !== session.id) return { delivered: 0, ignored: true };
    const t = now();
    const grants = (await val(`grants/${acct}`)) || {};
    const prof = await val(`profiles/${acct}`);
    const updates = { [`sessions/${acct}/heartbeatAt`]: t };
    let delivered = 0;
    for (const [viewer, g] of Object.entries(grants)) {
      if (!g || g.state !== "active" || g.sessionId !== session.id) continue;
      if (g.expiresAt <= t) { Object.assign(updates, endGrantUpdates(acct, viewer, g, "expired", t)); continue; }
      if (await isBlocked(acct, viewer)) { Object.assign(updates, endGrantUpdates(acct, viewer, g, "revoked", t)); continue; }
      updates[`feeds/${viewer}/${acct}`] = feedEntry(pub, session, g, prof && prof.driverFirst);
      delivered++;
    }
    await db.ref().update(updates);
    if (!delivered && (await activeGrantCount(acct)) === 0) await endSession(acct, "no-recipients");
    return { delivered };
  }

  // ---- Search index -------------------------------------------------------------------------
  //
  // `search/{token}~{acct}` = {a, h, f, n}: a public, read-only typeahead index the apps query
  // directly (prefix on the key), so search answers in one database round trip with no function
  // in the way. Tokens: the handle, each part of it after "." or "_", and the first name and its
  // words. Last names are never indexed. Kept in step with profiles by the onProfile trigger.

  function searchTokens(handle, first) {
    const out = new Set();
    const clean = (x) => String(x || "").normalize("NFKD").replace(/[\u0300-\u036f]/g, "").toLowerCase();
    if (handle) {
      const h = clean(handle);
      out.add(handleKey(h));
      h.split(/[._]/).slice(1).forEach((part) => { if (part.length >= 2) out.add(handleKey(part)); });
    }
    if (first) {
      const f = clean(first);
      const whole = f.replace(/[^a-z0-9]/g, "");
      if (whole) out.add(whole);
      f.split(/[^a-z0-9]+/).forEach((w) => { if (w.length >= 2) out.add(w); });
    }
    return [...out].filter((t) => t && t.length <= 40);
  }

  function indexUpdates(acct, before, after) {
    const updates = {};
    const was = before && before.handle ? searchTokens(before.handle, before.driverFirst) : [];
    const now_ = after && after.handle ? searchTokens(after.handle, after.driverFirst) : [];
    for (const t of was) if (!now_.includes(t)) updates[`search/${t}~${acct}`] = null;
    for (const t of now_) {
      updates[`search/${t}~${acct}`] = { a: acct, h: after.handle, f: after.driverFirst || null, n: after.followers || 0 };
    }
    return updates;
  }

  /** Called whenever profiles/{acct} changes. */
  async function onProfile(acct, before, after) {
    const same = before && after && before.handle === after.handle && (before.driverFirst || null) === (after.driverFirst || null) &&
      (before.followers || 0) === (after.followers || 0);
    if (same) return;
    const updates = indexUpdates(acct, before, after);
    if (Object.keys(updates).length) await db.ref().update(updates);
  }

  /** One-time fill of the index for accounts made before it existed. */
  async function backfillSearch() {
    if (await val("meta/searchIndex")) return false;
    const profiles = (await val("profiles")) || {};
    const updates = { "meta/searchIndex": 1 };
    for (const [acct, p] of Object.entries(profiles)) Object.assign(updates, indexUpdates(acct, null, p));
    await db.ref().update(updates);
    return true;
  }

  /**
   * Runs every minute: ends shares that have an end, prunes old records. A session with an open
   * share in it is never ended for silence or length: a phone out of battery or a car parked for
   * the weekend carries on where it left off.
   */
  async function sweep() {
    await backfillSearch();
    await releaseUnsecured();
    const t = now();
    const ended = [];
    const sessions = (await val("sessions")) || {};
    const grants = (await val("grants")) || {};
    for (const [acct, s] of Object.entries(sessions)) {
      if (!s || Object.values(grants[acct] || {}).some(isOpen)) continue;
      if (t - (s.heartbeatAt || s.startedAt) >= LIMITS.silentMs) { await endSession(acct, "silent"); ended.push(acct); }
      else if (t - s.startedAt >= LIMITS.maxDriveMs) { await endSession(acct, "cap"); ended.push(acct); }
    }
    const updates = {};
    const touched = new Set();
    for (const [owner, byViewer] of Object.entries(grants)) {
      for (const [viewer, g] of Object.entries(byViewer || {})) {
        if (!g) continue;
        if (g.state === "active" && g.expiresAt <= t) {
          Object.assign(updates, endGrantUpdates(owner, viewer, g, "expired", t));
          touched.add(owner);
        } else if (g.state === "invited" && ((g.inviteExpiresAt && g.inviteExpiresAt <= t) || g.expiresAt <= t)) {
          Object.assign(updates, endGrantUpdates(owner, viewer, g, "expired", t));
          touched.add(owner);
        } else if (g.state !== "active" && g.state !== "invited" && g.endedAt && t - g.endedAt >= LIMITS.endedGrantKeepMs) {
          updates[`grants/${owner}/${viewer}`] = null;
        }
      }
    }
    const old = (await val("endedSessions")) || {};
    for (const [acct, byId] of Object.entries(old)) {
      for (const [id, s] of Object.entries(byId || {})) {
        if (s && t - s.endedAt >= LIMITS.endedSessionKeepMs) updates[`endedSessions/${acct}/${id}`] = null;
      }
    }
    for (const log of ["requestAlerts", "shareAlerts"]) {
      for (const [to, byFrom] of Object.entries((await val(log)) || {})) {
        for (const [from, at] of Object.entries(byFrom || {})) if (t - at >= LIMITS.requestAlertMs) updates[`${log}/${to}/${from}`] = null;
      }
    }
    if (Object.keys(updates).length) await db.ref().update(updates);
    for (const owner of touched) {
      if (sessions[owner] && !ended.includes(owner) && (await activeGrantCount(owner)) === 0) {
        await endSession(owner, "no-recipients");
        ended.push(owner);
      }
    }
    return { endedSessions: ended };
  }

  return {
    checkHandle, createAccount, searchHandle, follow, unfollow, refreshPeople, startShare, stopShare, onPublish, sweep,
    extendShare, acceptInvite, declineInvite, block, unblock, report, setName, setColor, removeFollower, endSession, accountOf,
    onProfile, backfillSearch, searchTokens, onShareRequest, startSecure, completeSecure, findNames, myOtherNames, reclaimName, startCarSignIn, pickCarName, signOut, deleteAccount, releaseAccount, releaseUnsecured,
  };
}

module.exports = { makeCore, ConvoyError, LIMITS, RATE };
