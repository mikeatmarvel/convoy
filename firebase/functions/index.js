// Convoy — backend.
//
// Accounts are phone numbers (Firebase phone auth). Cars never log in: they sign in anonymously
// and get linked to a phone number by scanning a QR code (claimCar).
//
// Circles work like Life360: people join with an invite code, and each member decides per
// circle whether to share their phone's location. Car owners can add their cars to a circle.
//
// Rules can't loop over circles, so these functions keep a per-viewer index:
//   visibleTo/{viewerUid}/{targetId} = { t: "p" | "c", name? }
// Database rules let a viewer (and that viewer's cars) read presence/locations only for
// targets in this index.

const { onCall, HttpsError } = require("firebase-functions/v2/https");
const { onValueWritten } = require("firebase-functions/v2/database");
const { onSchedule } = require("firebase-functions/v2/scheduler");
const admin = require("firebase-admin");

admin.initializeApp();
const db = admin.database();
const TS = admin.database.ServerValue.TIMESTAMP;

const CODE_TTL_MS = 10 * 60 * 1000;
const INVITE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";

// ---------------------------------------------------------------------------------------------
// Helpers

function requirePhoneUser(req) {
  const uid = req.auth && req.auth.uid;
  const provider = req.auth && req.auth.token && req.auth.token.firebase && req.auth.token.firebase.sign_in_provider;
  if (!uid || provider !== "phone") throw new HttpsError("unauthenticated", "Sign in with your phone number first.");
  return uid;
}

function cleanName(name, max = 40) {
  if (typeof name !== "string") return null;
  const n = name.replace(/\s+/g, " ").trim().slice(0, max);
  return n.length ? n : null;
}

const val = async (path) => (await db.ref(path).get()).val();

function randomCode(len) {
  let s = "";
  for (let i = 0; i < len; i++) s += INVITE_ALPHABET[Math.floor(Math.random() * INVITE_ALPHABET.length)];
  return s;
}

async function requireMember(circleId, uid) {
  const m = await val(`circleMembers/${circleId}/${uid}`);
  if (!m) throw new HttpsError("permission-denied", "You're not in that circle.");
  return m;
}

function metersBetween(a, b) {
  const R = 6371000, rad = Math.PI / 180;
  const dLat = (b.lat - a.lat) * rad, dLng = (b.lng - a.lng) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLng / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
}

// ---------------------------------------------------------------------------------------------
// Visibility index

async function recomputeUser(uid) {
  const circles = Object.keys((await val(`userCircles/${uid}`)) || {});
  const vis = {};
  let selfSharing = false;
  let selfName = null;
  for (const c of circles) {
    const [members, cars] = await Promise.all([val(`circleMembers/${c}`), val(`circleCars/${c}`)]);
    for (const [m, info] of Object.entries(members || {})) {
      if (m === uid) { selfSharing = selfSharing || !!info.sharing; selfName = info.name; continue; }
      if (info.sharing) vis[m] = { t: "p", name: info.name || "Member" };
    }
    for (const car of Object.keys(cars || {})) vis[car] = { t: "c" };
  }
  // The viewer's own phone is included so their cars can show it. Phones skip their own entry.
  if (selfSharing) vis[uid] = { t: "p", name: selfName || "Me", self: true };
  await db.ref(`visibleTo/${uid}`).set(Object.keys(vis).length ? vis : null);
}

async function recomputeCircle(circleId) {
  const members = Object.keys((await val(`circleMembers/${circleId}`)) || {});
  await Promise.all(members.map(recomputeUser));
}

exports.onMemberWrite = onValueWritten("/circleMembers/{c}/{uid}", async (event) => {
  await recomputeCircle(event.params.c);
  if (!event.data.after.exists()) await recomputeUser(event.params.uid);
});

exports.onCircleCarWrite = onValueWritten("/circleCars/{c}/{carId}", async (event) => {
  await recomputeCircle(event.params.c);
});

// ---------------------------------------------------------------------------------------------
// Profile & circles

exports.setProfile = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const name = cleanName(req.data && req.data.name);
  if (!name) throw new HttpsError("invalid-argument", "Enter your name.");
  const updates = { [`users/${uid}/name`]: name };
  const circles = Object.keys((await val(`userCircles/${uid}`)) || {});
  circles.forEach((c) => { updates[`circleMembers/${c}/${uid}/name`] = name; });
  await db.ref().update(updates);
  return { name };
});

async function newCircle(uid, name, sharing) {
  const me = (await val(`users/${uid}/name`)) || "Me";
  const circleId = db.ref("circles").push().key;
  let code;
  for (let i = 0; i < 10; i++) {
    code = randomCode(6);
    const res = await db.ref(`invites/${code}`).transaction((cur) => (cur === null ? circleId : undefined));
    if (res.committed) break;
    code = null;
  }
  if (!code) throw new HttpsError("internal", "Try again.");
  await db.ref().update({
    [`circles/${circleId}`]: { name, inviteCode: code, createdBy: uid, createdAt: TS },
    [`circleMembers/${circleId}/${uid}`]: { name: me, role: "admin", sharing: !!sharing, notify: true, joinedAt: TS },
    [`userCircles/${uid}/${circleId}`]: true,
  });
  return { circleId, inviteCode: code };
}

exports.createCircle = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const name = cleanName(req.data && req.data.name) || "My circle";
  return newCircle(uid, name, req.data && req.data.sharing);
});

exports.joinCircle = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const code = String((req.data && req.data.code) || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  const circleId = await val(`invites/${code}`);
  if (!circleId) throw new HttpsError("not-found", "Invite code not found.");
  const existing = await val(`circleMembers/${circleId}/${uid}`);
  if (!existing) {
    const me = (await val(`users/${uid}/name`)) || "Member";
    await db.ref().update({
      [`circleMembers/${circleId}/${uid}`]: { name: me, role: "member", sharing: !!(req.data && req.data.sharing), notify: true, joinedAt: TS },
      [`userCircles/${uid}/${circleId}`]: true,
    });
  }
  return { circleId, name: await val(`circles/${circleId}/name`) };
});

exports.leaveCircle = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const circleId = String((req.data && req.data.circleId) || "");
  await requireMember(circleId, uid);

  const updates = {
    [`circleMembers/${circleId}/${uid}`]: null,
    [`userCircles/${uid}/${circleId}`]: null,
    [`placeState/${circleId}/${uid}`]: null,
  };
  const cars = (await val(`circleCars/${circleId}`)) || {};
  for (const [carId, info] of Object.entries(cars)) {
    if (info.addedBy === uid) {
      updates[`circleCars/${circleId}/${carId}`] = null;
      updates[`carCircles/${carId}/${circleId}`] = null;
      updates[`placeState/${circleId}/${carId}`] = null;
    }
  }
  const members = Object.keys((await val(`circleMembers/${circleId}`)) || {});
  if (members.length <= 1) {
    const circle = (await val(`circles/${circleId}`)) || {};
    Object.assign(updates, {
      [`circles/${circleId}`]: null,
      [`circleCars/${circleId}`]: null,
      [`places/${circleId}`]: null,
      [`activity/${circleId}`]: null,
      [`placeState/${circleId}`]: null,
    });
    if (circle.inviteCode) updates[`invites/${circle.inviteCode}`] = null;
    for (const carId of Object.keys(cars)) updates[`carCircles/${carId}/${circleId}`] = null;
  }
  await db.ref().update(updates);
  return { ok: true };
});

exports.shareCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const { circleId, carId, share } = req.data || {};
  await requireMember(String(circleId), uid);
  if ((await val(`cars/${carId}/owner`)) !== uid) throw new HttpsError("permission-denied", "That car isn't yours.");
  await db.ref().update({
    [`circleCars/${circleId}/${carId}`]: share ? { addedBy: uid } : null,
    [`carCircles/${carId}/${circleId}`]: share ? true : null,
    ...(share ? {} : { [`placeState/${circleId}/${carId}`]: null }),
  });
  return { ok: true };
});

// ---------------------------------------------------------------------------------------------
// Cars

async function unshareCarEverywhere(carId, updates) {
  const circles = Object.keys((await val(`carCircles/${carId}`)) || {});
  circles.forEach((c) => {
    updates[`circleCars/${c}/${carId}`] = null;
    updates[`placeState/${c}/${carId}`] = null;
  });
  updates[`carCircles/${carId}`] = null;
}

exports.claimCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const code = String((req.data && req.data.code) || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (code.length !== 8) throw new HttpsError("invalid-argument", "That code doesn't look right.");

  const claimRef = db.ref(`claims/${code}`);
  const claim = (await claimRef.get()).val();
  if (!claim) throw new HttpsError("not-found", "Code not found. Tap “New code” on the car.");
  const { carId, createdAt, name } = claim;
  if (!carId || Date.now() - createdAt > CODE_TTL_MS) {
    await claimRef.remove();
    throw new HttpsError("deadline-exceeded", "That code expired. Tap “New code” on the car.");
  }

  const prevOwner = await val(`cars/${carId}/owner`);
  const finalName = cleanName(req.data && req.data.name) || cleanName(name) || "My car";
  const updates = {};
  if (prevOwner && prevOwner !== uid) {
    updates[`owners/${prevOwner}/cars/${carId}`] = null;
    await unshareCarEverywhere(carId, updates); // a sold car leaves the old owner's circles
  }
  updates[`cars/${carId}/owner`] = uid;
  updates[`cars/${carId}/name`] = finalName;
  updates[`cars/${carId}/addedAt`] = TS;
  updates[`owners/${uid}/cars/${carId}`] = true;
  updates[`claims/${code}`] = null; // the car listens for this delete as its "added" signal

  // First car from a QR scan: give the person a "Family" circle so the car has somewhere to show up,
  // instead of making them stop and set one up first.
  let circleId = req.data && req.data.shareWithCircle;
  let createdCircle = null;
  if (!circleId && req.data && req.data.ensureCircle) {
    const mine = Object.keys((await val(`userCircles/${uid}`)) || {});
    if (mine.length) {
      circleId = mine[0];
    } else {
      createdCircle = await newCircle(uid, "Family", false);
      circleId = createdCircle.circleId;
    }
  }
  if (circleId && (await val(`circleMembers/${circleId}/${uid}`))) {
    updates[`circleCars/${circleId}/${carId}`] = { addedBy: uid };
    updates[`carCircles/${carId}/${circleId}`] = true;
  }
  await db.ref().update(updates);
  return {
    carId,
    name: finalName,
    movedFromAnotherAccount: Boolean(prevOwner && prevOwner !== uid),
    circleId: circleId || null,
    createdCircle: createdCircle ? { name: "Family", inviteCode: createdCircle.inviteCode } : null,
  };
});

exports.removeCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  if ((await val(`cars/${carId}/owner`)) !== uid) throw new HttpsError("permission-denied", "That car isn't on your account.");
  const updates = {
    [`owners/${uid}/cars/${carId}`]: null,
    [`cars/${carId}/owner`]: null,
    [`cars/${carId}/addedAt`]: null,
    [`locations/${carId}`]: null,
  };
  await unshareCarEverywhere(carId, updates);
  await db.ref().update(updates);
  return { ok: true };
});

exports.expireClaims = onSchedule("every 60 minutes", async () => {
  const old = await db.ref("claims").orderByChild("createdAt").endAt(Date.now() - CODE_TTL_MS).get();
  const updates = {};
  old.forEach((c) => { updates[c.key] = null; });
  if (Object.keys(updates).length) await db.ref("claims").update(updates);
});

// ---------------------------------------------------------------------------------------------
// Places: "Mom arrived at Home", "Blazer left School"

const EXIT_HYSTERESIS_M = 50;

async function checkPlaces(subjectId, kind, loc) {
  if (!loc || typeof loc.lat !== "number" || typeof loc.lng !== "number") return;
  if (typeof loc.acc === "number" && loc.acc > 200) return; // too fuzzy to call it

  let circles = [];
  if (kind === "p") {
    for (const c of Object.keys((await val(`userCircles/${subjectId}`)) || {})) {
      const m = await val(`circleMembers/${c}/${subjectId}`);
      if (m && m.sharing) circles.push({ c, name: m.name || "Someone" });
    }
  } else {
    const name = (await val(`cars/${subjectId}/name`)) || "A car";
    circles = Object.keys((await val(`carCircles/${subjectId}`)) || {}).map((c) => ({ c, name }));
  }

  for (const { c, name } of circles) {
    const places = (await val(`places/${c}`)) || {};
    if (!Object.keys(places).length) continue;
    const state = (await val(`placeState/${c}/${subjectId}`)) || {};
    const stateUpdates = {};
    const events = [];

    for (const [placeId, p] of Object.entries(places)) {
      const d = metersBetween(loc, p);
      const wasInside = state[placeId];
      const isInside = wasInside ? d <= p.radius + EXIT_HYSTERESIS_M : d <= p.radius;
      if (wasInside === undefined) { stateUpdates[placeId] = isInside; continue; } // first fix: no alert
      if (isInside !== wasInside) {
        stateUpdates[placeId] = isInside;
        events.push({ type: isInside ? "arrived" : "left", placeId, placeName: p.name });
      }
    }
    if (Object.keys(stateUpdates).length) await db.ref(`placeState/${c}/${subjectId}`).update(stateUpdates);

    for (const e of events) {
      await db.ref(`activity/${c}`).push({ ...e, kind, subjectId, subjectName: name, ts: TS });
      const verb = e.type === "arrived" ? "arrived at" : "left";
      await notifyCircle(c, subjectId, `${name} ${verb} ${e.placeName}`);
    }
  }
}

async function notifyCircle(circleId, exceptUid, body) {
  const members = (await val(`circleMembers/${circleId}`)) || {};
  const circleName = (await val(`circles/${circleId}/name`)) || "Convoy";
  const tokenOwners = [];
  const tokens = [];
  for (const [uid, m] of Object.entries(members)) {
    if (uid === exceptUid || m.notify === false) continue;
    for (const t of Object.keys((await val(`fcmTokens/${uid}`)) || {})) { tokens.push(t); tokenOwners.push(uid); }
  }
  if (!tokens.length) return;
  const res = await admin.messaging().sendEachForMulticast({
    tokens,
    notification: { title: circleName, body },
    data: { circleId },
  });
  const cleanup = {};
  res.responses.forEach((r, i) => {
    const code = r.error && r.error.code;
    if (code === "messaging/registration-token-not-registered" || code === "messaging/invalid-registration-token") {
      cleanup[`fcmTokens/${tokenOwners[i]}/${tokens[i]}`] = null;
    }
  });
  if (Object.keys(cleanup).length) await db.ref().update(cleanup);
}

exports.onPresenceWrite = onValueWritten("/presence/{uid}", async (event) => {
  await checkPlaces(event.params.uid, "p", event.data.after.val());
});

exports.onCarLocationWrite = onValueWritten("/locations/{carId}", async (event) => {
  await checkPlaces(event.params.carId, "c", event.data.after.val());
});
