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
 *   accounts/{acct}               { handle, createdAt, reservedUntil, lastActiveAt, activeDriver }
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
 */

const { normalizeHandle, normalizePrefix, handleKey } = require("./handles");

const MINUTE = 60 * 1000;
const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;

const LIMITS = {
  reservationMs: 14 * DAY,   // an unverified @name is reserved this long before reminders start
  silentMs: 10 * MINUTE,     // no position for this long ends the drive
  maxDriveMs: 12 * HOUR,     // hard cap on one sharing session
  hourShareMs: HOUR,
  endedGrantKeepMs: DAY,     // ended grants stay this long for "Sharing ended" messages
  endedSessionKeepMs: 7 * DAY,
  maxRecipients: 50,
  searchResults: 10,
};

class ConvoyError extends Error {
  /** @param {string} code an HttpsError code  @param {string} reason a stable reason for clients */
  constructor(code, reason, message) {
    super(message || reason);
    this.code = code;
    this.reason = reason;
  }
}

const cleanText = (s, max) => (typeof s === "string" ? s.trim().replace(/\s+/g, " ").slice(0, max) : "");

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

function makeCore({ db, now = () => Date.now(), newId }) {
  const val = async (path) => (await db.ref(path).get()).val();

  async function accountOf(uid) {
    const d = await val(`devices/${uid}`);
    if (!d || !d.acct) throw new ConvoyError("failed-precondition", "no-account", "Create your @name first.");
    return { acct: d.acct, kind: d.kind };
  }

  const isBlocked = async (a, b) => !!(await val(`blocks/${a}/${b}`)) || !!(await val(`blocks/${b}/${a}`));
  const follows = async (a, b) => !!(await val(`follows/${a}/${b}`));
  const isConnection = async (a, b) => (await follows(a, b)) && (await follows(b, a));

  async function bump(path, by) {
    await db.ref(path).transaction((cur) => Math.max(0, (Number(cur) || 0) + by));
  }

  // ---- Identity ------------------------------------------------------------------------------

  async function checkHandle(raw) {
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
    if (!first) throw new ConvoyError("invalid-argument", "first-name", "Add your first name.");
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
        handle: n.handle, createdAt: t, reservedUntil: t + LIMITS.reservationMs, lastActiveAt: t, activeDriver: driverId,
      },
      [`profiles/${acct}`]: { handle: n.handle, driverFirst: first, followers: 0, following: 0 },
      [`vehicle/${acct}`]: cleanVehicle(input.vehicle, t),
      [`drivers/${acct}/${driverId}`]: { first, last },
      [`accountDevices/${acct}/${uid}`]: { kind, linkedAt: t },
    });
    return { acct, handle: n.handle, driverId };
  }

  // ---- Following ---------------------------------------------------------------------------

  /** Cars whose @name starts with the text typed. Never returns location or private details. */
  async function searchHandle(uid, raw) {
    const { acct: me } = await accountOf(uid);
    const p = normalizePrefix(raw);
    if (!p) return [];
    const key = handleKey(p);
    const snap = await db.ref("handles").orderByKey().startAt(key).endAt(`${key}`)
      .limitToFirst(LIMITS.searchResults + 1).get();
    const found = Object.values(snap.val() || {});
    const out = [];
    for (const acct of found) {
      if (acct === me || (await isBlocked(me, acct))) continue;
      const prof = await val(`profiles/${acct}`);
      if (!prof) continue;
      out.push({
        acct, handle: prof.handle, driverFirst: prof.driverFirst || null,
        followers: prof.followers || 0, following: await follows(me, acct), followsYou: await follows(acct, me),
      });
    }
    return out.sort((a, b) => a.handle.localeCompare(b.handle)).slice(0, LIMITS.searchResults);
  }

  async function follow(uid, target) {
    const { acct: me } = await accountOf(uid);
    if (typeof target !== "string" || !target) throw new ConvoyError("invalid-argument", "target");
    if (target === me) throw new ConvoyError("invalid-argument", "self", "That's you.");
    if (!(await val(`profiles/${target}`))) throw new ConvoyError("not-found", "not-found", "Car not found.");
    if (await isBlocked(me, target)) throw new ConvoyError("permission-denied", "unavailable", "You can't follow this car.");
    if (!(await follows(me, target))) {
      const t = now();
      await db.ref().update({ [`follows/${me}/${target}`]: t, [`followers/${target}/${me}`]: t });
      await Promise.all([bump(`profiles/${target}/followers`, 1), bump(`profiles/${me}/following`, 1)]);
    }
    // Following never shares location, in either direction.
    return { following: true, connected: await isConnection(me, target) };
  }

  async function unfollow(uid, target) {
    const { acct: me } = await accountOf(uid);
    if (await follows(me, target)) {
      await db.ref().update({ [`follows/${me}/${target}`]: null, [`followers/${target}/${me}`]: null });
      await Promise.all([bump(`profiles/${target}/followers`, -1), bump(`profiles/${me}/following`, -1)]);
    }
    return { following: false };
  }

  // ---- Sharing -----------------------------------------------------------------------------

  const feedEntry = (pub, session, grant, driverFirst) => ({
    lat: pub.lat, lng: pub.lng, acc: pub.acc ?? null, ts: pub.ts,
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

  async function activeGrantCount(acct) {
    const grants = (await val(`grants/${acct}`)) || {};
    return Object.values(grants).filter((g) => g && g.state === "active").length;
  }

  /**
   * Share location with chosen people for this drive or 1 hour. Each grant is one direction.
   * MVP: only connections (both follow each other) can receive a share; others come back as
   * "not-connection" until invitations are added.
   */
  async function startShare(uid, input = {}) {
    const { acct: me, kind } = await accountOf(uid);
    const scope = input.scope;
    if (scope !== "drive" && scope !== "hour") throw new ConvoyError("invalid-argument", "scope");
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
    const expiresAt = scope === "hour" ? Math.min(t + LIMITS.hourShareMs, sessionEnd) : sessionEnd;

    const results = {};
    const granted = [];
    for (const r of recipients) {
      if (r === me) { results[r] = "self"; continue; }
      if (!(await val(`profiles/${r}`)) || (await isBlocked(me, r))) { results[r] = "unavailable"; continue; }
      if (!(await isConnection(me, r))) { results[r] = "not-connection"; continue; }
      const grant = { state: "active", scope, sessionId: session.id, createdAt: t, expiresAt };
      updates[`grants/${me}/${r}`] = grant;
      updates[`incoming/${r}/${me}`] = { state: "active", scope, expiresAt, since: t };
      granted.push([r, grant]);
      results[r] = "active";
    }
    if (!granted.length) {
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
    return { sessionId: session.id, results };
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

  /** Runs every minute: expires grants, ends silent or over-long drives, prunes old records. */
  async function sweep() {
    const t = now();
    const ended = [];
    const sessions = (await val("sessions")) || {};
    for (const [acct, s] of Object.entries(sessions)) {
      if (!s) continue;
      if (t - (s.heartbeatAt || s.startedAt) >= LIMITS.silentMs) { await endSession(acct, "silent"); ended.push(acct); }
      else if (t - s.startedAt >= LIMITS.maxDriveMs) { await endSession(acct, "cap"); ended.push(acct); }
    }
    const grants = (await val("grants")) || {};
    const updates = {};
    const touched = new Set();
    for (const [owner, byViewer] of Object.entries(grants)) {
      for (const [viewer, g] of Object.entries(byViewer || {})) {
        if (!g) continue;
        if (g.state === "active" && g.expiresAt <= t) {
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
    checkHandle, createAccount, searchHandle, follow, unfollow, startShare, stopShare, onPublish, sweep,
    endSession, accountOf,
  };
}

module.exports = { makeCore, ConvoyError, LIMITS };
