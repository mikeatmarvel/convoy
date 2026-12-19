// Convoy — backend.
//
// Accounts are phone numbers (Firebase phone auth). Cars never log in: they sign in anonymously
// and get linked to a phone number by scanning a QR code (claimCar).
//
// Convoys (stored as "circles") work like Life360: people join with an invite code, and each member decides per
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
const { ServerValue } = require("firebase-admin/database");

admin.initializeApp();
const db = admin.database();
// The modular import: the emulator wraps admin.database, which hides ServerValue on firebase-admin 13.
const TS = ServerValue.TIMESTAMP;

const CODE_TTL_MS = 10 * 60 * 1000;   // a car's pairing QR / code
const INVITE_TTL_MS = 60 * 60 * 1000;  // a convoy invite code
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
  if (!m) throw new HttpsError("permission-denied", "You're not in that convoy.");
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
  const names = {};
  const add = (id, entry, c) => {
    vis[id] = vis[id] || entry;
    vis[id].in = Object.assign(vis[id].in || {}, { [c]: true });
  };
  // People who chose to hide their location from this viewer.
  const hiddenBy = async (m) => !!(await val(`hiddenFrom/${m}/${uid}`));
  for (const c of circles) {
    const [members, cars, circleName] = await Promise.all([
      val(`circleMembers/${c}`), val(`circleCars/${c}`), val(`circles/${c}/name`),
    ]);
    names[c] = circleName || "Convoy";
    for (const [m, info] of Object.entries(members || {})) {
      if (m === uid) { selfSharing = selfSharing || !!info.sharing; selfName = info.name; continue; }
      if (info.sharing && !(await hiddenBy(m))) add(m, { t: "p", name: info.name || "Member" }, c);
    }
    for (const car of Object.keys(cars || {})) {
      if (!vis[car]) {
        // "Angelo's Nissan Rogue": the owner's first name, so people know whose car it is.
        const owner = await val(`cars/${car}/owner`);
        const ownerName = owner && owner !== uid ? await val(`users/${owner}/name`) : null;
        add(car, ownerName ? { t: "c", ownerName: String(ownerName).split(" ")[0] } : { t: "c" }, c);
      } else add(car, vis[car], c);
    }
  }
  // Cars this viewer (a person or a car) follows: they scanned or typed the car's code.
  for (const car of Object.keys((await val(`followedCars/${uid}`)) || {})) {
    const showOnCar = !!(await val(`carFollowers/${car}/${uid}/showOnCar`));
    if (vis[car]) { vis[car].followed = true; if (showOnCar) vis[car].showOnCar = true; continue; }
    const owner = await val(`cars/${car}/owner`);
    const ownerName = owner && owner !== uid ? await val(`users/${owner}/name`) : null;
    vis[car] = { t: "c", followed: true, in: {}, ...(showOnCar ? { showOnCar: true } : {}), ...(ownerName ? { ownerName: String(ownerName).split(" ")[0] } : {}) };
  }
  // A car shows the people who follow it and turned on "Show me on this car".
  for (const [f, info] of Object.entries((await val(`carFollowers/${uid}`)) || {})) {
    if (!info || !info.showOnCar || info.kind === "c" || vis[f]) continue;
    if (await hiddenBy(f)) continue;
    vis[f] = { t: "p", name: info.name || "Someone", follower: true, in: {} };
  }
  // The viewer's own phone is included so their cars can show it. Phones skip their own entry.
  if (selfSharing) vis[uid] = { t: "p", name: selfName || "Me", self: true };
  await db.ref().update({
    [`visibleTo/${uid}`]: Object.keys(vis).length ? vis : null,
    [`convoyNames/${uid}`]: Object.keys(names).length ? names : null, // the car's "Showing:" switcher
  });
}

async function recomputeCircle(circleId) {
  const members = Object.keys((await val(`circleMembers/${circleId}`)) || {});
  await Promise.all(members.map(recomputeUser));
  const cars = Object.keys((await val(`circleCars/${circleId}`)) || {});
  await Promise.all(cars.map(refreshCarViewers));
}

/**
 * carViewers/{carId}: for the car's own "Who can see this car" screen. One entry per convoy the car
 * is in, with that convoy's name and its people's first names (the owner shows as "You").
 */
async function refreshCarViewers(carId) {
  const owner = await val(`cars/${carId}/owner`);
  const out = {};
  // Everyone who follows the car (scanned or typed its code): people and other cars.
  const followers = (await val(`carFollowers/${carId}`)) || {};
  if (Object.keys(followers).length) {
    out._followers = Object.fromEntries(Object.entries(followers).map(([id, f]) => [id, { name: f.name || "Someone", kind: f.kind || "p" }]));
  }
  for (const c of Object.keys((await val(`carCircles/${carId}`)) || {})) {
    const [circle, members] = await Promise.all([val(`circles/${c}`), val(`circleMembers/${c}`)]);
    if (!circle) continue;
    const names = Object.entries(members || {})
      .map(([uid, m]) => (uid === owner ? "You" : String((m && m.name) || "Member").split(" ")[0]))
      .sort((a, b) => (a === "You" ? -1 : b === "You" ? 1 : a.localeCompare(b)));
    out[c] = { name: circle.name || "Convoy", people: names.join(", "), count: names.length };
  }
  out._v = 1; // marks "computed", so an empty list means "no one", not "not built yet"
  await db.ref(`carViewers/${carId}`).set(out);
}

exports.onMemberWrite = onValueWritten("/circleMembers/{c}/{uid}", async (event) => {
  await recomputeCircle(event.params.c);
  if (!event.data.after.exists()) await recomputeUser(event.params.uid);
});

exports.onCircleCarWrite = onValueWritten("/circleCars/{c}/{carId}", async (event) => {
  await recomputeCircle(event.params.c);
  await refreshCarViewers(event.params.carId); // also covers a car just taken out of this convoy
});

// The car's own "Who can see this car" switches. Only the owner's convoys; the car must be on an account.
exports.onCarConvoyRequest = onValueWritten("/carConvoyRequest/{carId}/{c}", async (event) => {
  if (!event.data.after.exists()) return;
  const { carId, c } = event.params;
  const on = event.data.after.val() === true;
  const owner = await val(`cars/${carId}/owner`);
  const updates = { [`carConvoyRequest/${carId}/${c}`]: null };
  if (owner && (await val(`userCircles/${owner}/${c}`))) {
    updates[`circleCars/${c}/${carId}`] = on ? { addedBy: owner } : null;
    updates[`carCircles/${carId}/${c}`] = on ? true : null;
    if (!on) updates[`placeState/${c}/${carId}`] = null;
  }
  await db.ref().update(updates);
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

/** A fresh invite code for a convoy, good for INVITE_TTL_MS. The convoy's previous code stops working. */
async function newInviteCode(circleId) {
  let code = null;
  for (let i = 0; i < 10 && !code; i++) {
    const c = randomCode(6);
    const res = await db.ref(`invites/${c}`).transaction((cur) => (cur === null ? { circleId, createdAt: Date.now() } : undefined));
    if (res.committed) code = c;
  }
  if (!code) throw new HttpsError("internal", "Try again.");
  const old = await val(`circles/${circleId}/inviteCode`);
  const updates = { [`circles/${circleId}/inviteCode`]: code, [`circles/${circleId}/inviteCreatedAt`]: TS };
  if (old && old !== code) updates[`invites/${old}`] = null;
  await db.ref().update(updates);
  return code;
}

async function newCircle(uid, name, sharing) {
  const me = (await val(`users/${uid}/name`)) || "Me";
  const circleId = db.ref("circles").push().key;
  await db.ref().update({
    [`circles/${circleId}`]: { name, createdBy: uid, createdAt: TS },
    [`circleMembers/${circleId}/${uid}`]: { name: me, role: "admin", sharing: !!sharing, notify: true, joinedAt: TS },
    [`userCircles/${uid}/${circleId}`]: true,
  });
  const code = await newInviteCode(circleId);
  return { circleId, inviteCode: code };
}

// Any member can make a new invite code. Codes work for 1 hour.
exports.newInvite = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const circleId = String((req.data && req.data.circleId) || "");
  await requireMember(circleId, uid);
  return { inviteCode: await newInviteCode(circleId), expiresInMs: INVITE_TTL_MS };
});

exports.createCircle = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const name = cleanName(req.data && req.data.name) || "My convoy";
  return newCircle(uid, name, req.data && req.data.sharing);
});

exports.joinCircle = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const code = String((req.data && req.data.code) || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  const invite = await val(`invites/${code}`);
  // Old-style codes (a bare convoy id) never expired; they're no longer accepted.
  if (!invite || typeof invite !== "object") throw new HttpsError("not-found", "Invite code not found.");
  if (Date.now() - (invite.createdAt || 0) > INVITE_TTL_MS) {
    throw new HttpsError("deadline-exceeded", "That invite code expired. Ask for a new one; codes work for 1 hour.");
  }
  const circleId = invite.circleId;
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

// The convoys a car could be in, for the "Who can see this car?" picker: the owner's own convoys
// plus any convoy the car joined through an approved request.
async function convoysForCar(uid, carId) {
  const mine = Object.keys((await val(`userCircles/${uid}`)) || {});
  const current = (await val(`carCircles/${carId}`)) || {};
  const ids = [...new Set([...mine, ...Object.keys(current)])];
  return Promise.all(ids.map(async (c) => {
    const [name, members, cars] = await Promise.all([val(`circles/${c}/name`), val(`circleMembers/${c}`), val(`circleCars/${c}`)]);
    return {
      id: c,
      name: name || "Convoy",
      people: Object.keys(members || {}).length,
      cars: Object.keys(cars || {}).filter((k) => k !== carId).length,
      checked: !!current[c],
      member: mine.includes(c),
    };
  }));
}

async function sharedConvoys(a, b) {
  const mine = Object.keys((await val(`userCircles/${a}`)) || {});
  const theirs = (await val(`userCircles/${b}`)) || {};
  return mine.filter((c) => theirs[c]);
}

async function pushTo(uid, title, body, data = {}) {
  const tokens = Object.keys((await val(`fcmTokens/${uid}`)) || {});
  if (!tokens.length) return;
  await admin.messaging().sendEachForMulticast({ tokens, notification: { title, body }, data }).catch(() => {});
}

// ---------------------------------------------------------------------------------------------
// Following. A car with Convoy has its own ID and GPS from the moment it starts; it needs no owner.
// Scanning its QR (or typing its code) shares the car with whoever did it: a person's phone or
// another car. The car lists its followers and can remove any of them.

async function followCar(carId, viewerId, viewerName, kind) {
  const already = !!(await val(`carFollowers/${carId}/${viewerId}`));
  await db.ref().update({
    [`carFollowers/${carId}/${viewerId}`]: { name: viewerName, kind, at: TS },
    [`followedCars/${viewerId}/${carId}`]: true,
  });
  await recomputeUser(viewerId);
  return !already;
}

async function unfollowCar(carId, viewerId) {
  await db.ref().update({
    [`carFollowers/${carId}/${viewerId}`]: null,
    [`followedCars/${viewerId}/${carId}`]: null,
  });
  await Promise.all([recomputeUser(viewerId), recomputeUser(carId)]);
}

/** Reads a car's pairing code. Returns the claim or throws the phone-facing error. */
async function readClaim(code) {
  const claimRef = db.ref(`claims/${code}`);
  const claim = (await claimRef.get()).val();
  if (!claim) throw new HttpsError("not-found", "Code not found. Tap + on the car for a new one.");
  if (!claim.carId || Date.now() - claim.createdAt > CODE_TTL_MS) {
    await claimRef.remove();
    throw new HttpsError("deadline-exceeded", "That code expired. Tap + on the car for a new one.");
  }
  return claim;
}

// Scanning a car's QR on a phone: the car is shared with this person. Nobody becomes its owner.
exports.claimCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const code = String((req.data && req.data.code) || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (code.length !== 8) throw new HttpsError("invalid-argument", "That code doesn't look right.");
  const claim = await readClaim(code);
  const carId = claim.carId;
  const me = String((await val(`users/${uid}/name`)) || "Someone").split(" ")[0];
  const isNew = await followCar(carId, uid, me, "p");
  // A car seen for the first time takes the name it sent with its code.
  const name = (await val(`cars/${carId}/name`)) || cleanName(claim.name) || "Car";
  if (!(await val(`cars/${carId}/name`))) await db.ref(`cars/${carId}/name`).set(name);
  await db.ref(`claims/${code}`).update({ result: isNew ? "followed" : "already", by: me });
  await db.ref(`claims/${code}`).remove(); // the car listens for this delete as its "done" signal
  await refreshCarViewers(carId);
  return { status: "following", carId, name, isNew, owned: !!(await val(`cars/${carId}/owner`)) };
});

// "Stop following" on the phone.
exports.unfollowCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  await unfollowCar(carId, uid);
  await refreshCarViewers(carId);
  return { ok: true };
});

// "Show me on this car": a follower lets the car show their location too. Off by default.
exports.setShowOnCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  const on = !!(req.data && req.data.on);
  if (!(await val(`carFollowers/${carId}/${uid}`))) throw new HttpsError("not-found", "You don't follow this car.");
  await db.ref(`carFollowers/${carId}/${uid}/showOnCar`).set(on || null);
  await Promise.all([recomputeUser(carId), recomputeUser(uid)]);
  return { ok: true, on };
});

// Every car gets a name of its own the first time it starts: its model plus a word, like
// "Nissan Rogue Falcon". Names are unique across Convoy, so two Rogues never look alike.
const NAME_WORDS = ("Falcon Otter Comet Maple Harbor Summit Willow Canyon Aspen Cedar Ember Raven Pebble Juniper " +
  "Breeze Atlas Nova Orbit Meadow Ridge Sparrow Fox Heron Bison Lynx Marlin Puma Wren Robin Koi Panda Moose Tiger " +
  "Badger Beacon Harvest Glacier Prairie Lagoon Sierra Delta Tango Echo Jasper Indigo Copper Saffron Cobalt Onyx " +
  "Pine Birch Spruce Coral Dune Mesa Bayou Thunder Rocket Pilot Scout Ranger Voyager").split(" ");
const GENERIC_NAMES = new Set(["", "car", "my car"]);

async function reserveName(base) {
  const start = Math.floor(Math.random() * NAME_WORDS.length);
  for (let n = 0; n < 6; n++) {
    for (let i = 0; i < NAME_WORDS.length; i++) {
      const word = NAME_WORDS[(start + i) % NAME_WORDS.length] + (n ? ` ${n + 1}` : "");
      const name = `${base} ${word}`.slice(0, 40);
      const key = name.toLowerCase().replace(/[.#$\[\]\/]/g, "_");
      const r = await db.ref(`carNameIndex/${key}`).transaction((cur) => (cur ? undefined : true));
      if (r.committed) return name;
    }
  }
  return `${base} ${Date.now().toString(36).slice(-4).toUpperCase()}`;
}

exports.onCarModel = onValueWritten("/cars/{carId}/model", async (event) => {
  if (!event.data.after.exists()) return;
  const { carId } = event.params;
  const current = await val(`cars/${carId}/name`);
  if (current && !GENERIC_NAMES.has(String(current).trim().toLowerCase())) return;
  // "2026 Nissan Rogue" → "Nissan Rogue"; nothing reported → "Car".
  const model = String(event.data.after.val() || "").replace(/^\s*\d{4}\s+/, "").trim().slice(0, 28);
  const name = await reserveName(model || "Car");
  const done = await db.ref(`cars/${carId}/name`).transaction((cur) =>
    cur && !GENERIC_NAMES.has(String(cur).trim().toLowerCase()) ? undefined : name);
  if (done.committed) await refreshCarViewers(carId);
});

// The car removes a follower from its own screen.
exports.onCarRemoveFollower = onValueWritten("/carFollowerRemove/{carId}/{viewerId}", async (event) => {
  if (!event.data.after.exists()) return;
  const { carId, viewerId } = event.params;
  await db.ref(`carFollowerRemove/${carId}/${viewerId}`).remove();
  await unfollowCar(carId, viewerId);
  await refreshCarViewers(carId);
});

// Optional ownership: a follower says "This is my car" to name it, pick its color, share it with
// their convoys and remove it when it's sold. Only a car with no owner can be taken this way.
exports.ownCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  if (!(await val(`carFollowers/${carId}/${uid}`))) throw new HttpsError("permission-denied", "Scan the car first.");
  const owner = await val(`cars/${carId}/owner`);
  if (owner && owner !== uid) throw new HttpsError("failed-precondition", "This car already has an owner.");
  if (!owner) {
    await db.ref().update({
      [`cars/${carId}/owner`]: uid,
      [`cars/${carId}/addedAt`]: TS,
      [`owners/${uid}/cars/${carId}`]: true,
    });
  }
  await recomputeUser(uid);
  await refreshCarViewers(carId);
  return { ok: true, carId, convoys: await convoysForCar(uid, carId) };
});

// (Previous flow, kept for reference: scanning used to make you the owner.)
// Scanning a car's QR. Three outcomes, each with its own screen on the phone:
//   status "mine"        – the car is (now) on your account → "Who can see this car?"
//   status "member"      – it's on the account of someone in one of your convoys → ask them to share it
//   status "other"       – it's on a stranger's account → explicit "Move to my account?" (confirmMove)
// A car is never moved off someone's account without that confirmation, and they're told when it is.
exports.claimCarOwnership = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const data = req.data || {};
  const code = String(data.code || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (code.length !== 8) throw new HttpsError("invalid-argument", "That code doesn't look right.");

  const claimRef = db.ref(`claims/${code}`);
  const claim = (await claimRef.get()).val();
  if (!claim) throw new HttpsError("not-found", "Code not found. Tap + on the car for a new one.");
  const { carId, createdAt, name } = claim;
  if (!carId || Date.now() - createdAt > CODE_TTL_MS) {
    await claimRef.remove();
    throw new HttpsError("deadline-exceeded", "That code expired. Tap + on the car for a new one.");
  }

  const prevOwner = await val(`cars/${carId}/owner`);
  const carName = (await val(`cars/${carId}/name`)) || cleanName(name) || "This car";

  if (prevOwner && prevOwner !== uid && !data.confirmMove) {
    // Don't touch anything yet; the code stays valid so the person can confirm or ask.
    const shared = await sharedConvoys(uid, prevOwner);
    if (shared.length) {
      const ownerName = (await val(`circleMembers/${shared[0]}/${prevOwner}/name`)) || "The owner";
      const current = (await val(`carCircles/${carId}`)) || {};
      const mine = await Promise.all(Object.keys((await val(`userCircles/${uid}`)) || {}).map(async (c) => ({
        id: c, name: (await val(`circles/${c}/name`)) || "Convoy", checked: !!current[c],
      })));
      return { status: "member", carId, name: carName, ownerName, convoys: mine };
    }
    return { status: "other", carId, name: carName };
  }

  const finalName = prevOwner === uid ? carName : (cleanName(data.name) || cleanName(name) || "My car");
  const updates = {};
  const moved = Boolean(prevOwner && prevOwner !== uid);
  if (moved) {
    updates[`owners/${prevOwner}/cars/${carId}`] = null;
    await unshareCarEverywhere(carId, updates); // a sold car leaves the old owner's convoys
    await clearCarHides(carId, updates);
  }
  updates[`cars/${carId}/owner`] = uid;
  updates[`cars/${carId}/name`] = finalName;
  if (prevOwner !== uid) updates[`cars/${carId}/addedAt`] = TS;
  updates[`owners/${uid}/cars/${carId}`] = true;

  // Same physical car added again under a new sign-in (reinstall, cleared data): retire the old
  // entry so it doesn't show up twice, and keep its convoys for the new one.
  let inheritedConvoys = {};
  let readded = false;
  let keptName = null;
  const device = await val(`cars/${carId}/device`);
  if (device && prevOwner !== uid) {
    for (const oldId of Object.keys((await val(`owners/${uid}/cars`)) || {})) {
      if (oldId === carId || (await val(`cars/${oldId}/device`)) !== device) continue;
      readded = true;
      keptName = keptName || (await val(`cars/${oldId}/name`));
      inheritedConvoys = { ...inheritedConvoys, ...((await val(`carCircles/${oldId}`)) || {}) };
      updates[`owners/${uid}/cars/${oldId}`] = null;
      updates[`cars/${oldId}/owner`] = null;
      updates[`cars/${oldId}/addedAt`] = null;
      updates[`locations/${oldId}`] = null;
      await unshareCarEverywhere(oldId, updates);
    }
  }
  if (keptName) updates[`cars/${carId}/name`] = keptName;
  updates[`claims/${code}`] = null; // the car listens for this delete as its "done" signal
  // Tell the car what happened before the claim disappears, so it shows the right message.
  await claimRef.child("result").set(moved ? "moved" : (prevOwner === uid || readded) ? "already" : "added");

  // A brand-new car with nowhere to show up: give it a "Family" convoy, or the person's only convoy,
  // pre-checked. The phone then asks "Who can see this car?" so nothing is decided silently.
  let createdCircle = null;
  for (const c of Object.keys(inheritedConvoys)) {
    updates[`circleCars/${c}/${carId}`] = { addedBy: uid };
    updates[`carCircles/${carId}/${c}`] = true;
  }
  if (prevOwner !== uid && !readded) {
    const mine = Object.keys((await val(`userCircles/${uid}`)) || {});
    let preselect = null;
    if (!mine.length && data.ensureCircle) {
      createdCircle = await newCircle(uid, "Family", false);
      preselect = createdCircle.circleId;
    } else if (mine.length === 1) {
      preselect = mine[0];
    }
    if (preselect) {
      updates[`circleCars/${preselect}/${carId}`] = { addedBy: uid };
      updates[`carCircles/${carId}/${preselect}`] = true;
    }
  }
  await db.ref().update(updates);
  if (moved) await pushTo(prevOwner, "Convoy", `${carName} was moved to another account.`);

  return {
    status: "mine",
    carId,
    name: keptName || finalName,
    isNew: prevOwner !== uid && !readded,
    movedFromAnotherAccount: moved,
    createdCircle: createdCircle ? { name: "Family", inviteCode: createdCircle.inviteCode } : null,
    convoys: await convoysForCar(uid, carId),
  };
});

// The phone's "Who can see this car?" list, opened from the car's details.
exports.carConvoys = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  if ((await val(`cars/${carId}/owner`)) !== uid) throw new HttpsError("permission-denied", "That car isn't on your account.");
  return { convoys: await convoysForCar(uid, carId) };
});

// Save the picker: the car is in exactly the checked convoys. Owner only. You can add it to your own
// convoys, and remove it from any convoy (including ones it joined through a request).
exports.setCarConvoys = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  const want = new Set(((req.data && req.data.convoyIds) || []).map(String));
  if ((await val(`cars/${carId}/owner`)) !== uid) throw new HttpsError("permission-denied", "That car isn't on your account.");
  const mine = (await val(`userCircles/${uid}`)) || {};
  const current = (await val(`carCircles/${carId}`)) || {};
  const updates = {};
  for (const c of want) {
    if (current[c]) continue;
    if (!mine[c]) throw new HttpsError("permission-denied", "You can only add it to your own convoys.");
    updates[`circleCars/${c}/${carId}`] = { addedBy: uid };
    updates[`carCircles/${carId}/${c}`] = true;
  }
  for (const c of Object.keys(current)) {
    if (want.has(c)) continue;
    updates[`circleCars/${c}/${carId}`] = null;
    updates[`carCircles/${carId}/${c}`] = null;
    updates[`placeState/${c}/${carId}`] = null;
  }
  if (Object.keys(updates).length) await db.ref().update(updates);
  return { ok: true };
});

// "Ask Sarah to share Sedan with Hockey carpool." Only between people who already share a convoy.
exports.requestCarShare = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  const convoyId = String((req.data && req.data.convoyId) || "");
  const me = await requireMember(convoyId, uid);
  const owner = await val(`cars/${carId}/owner`);
  if (!owner || owner === uid) throw new HttpsError("failed-precondition", "That car is already yours.");
  if (!(await sharedConvoys(uid, owner)).length) throw new HttpsError("permission-denied", "You can only ask people in your convoys.");
  if (await val(`carCircles/${carId}/${convoyId}`)) return { ok: true, already: true };
  const [carName, convoyName] = await Promise.all([val(`cars/${carId}/name`), val(`circles/${convoyId}/name`)]);
  const requestId = `${carId}_${convoyId}`;
  await db.ref(`carRequests/${owner}/${requestId}`).set({
    carId, carName: carName || "Your car", convoyId, convoyName: convoyName || "a convoy",
    from: uid, fromName: me.name || "Someone", at: TS,
  });
  await pushTo(owner, "Convoy", `${me.name || "Someone"} asked you to share ${carName || "your car"} with ${convoyName || "a convoy"}.`, { requestId });
  return { ok: true };
});

exports.answerCarShare = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const requestId = String((req.data && req.data.requestId) || "");
  const r = await val(`carRequests/${uid}/${requestId}`);
  if (!r) throw new HttpsError("not-found", "That request is gone.");
  const updates = { [`carRequests/${uid}/${requestId}`]: null };
  const approve = !!(req.data && req.data.approve);
  const stillMine = (await val(`cars/${r.carId}/owner`)) === uid;
  const convoyExists = !!(await val(`circles/${r.convoyId}/name`));
  if (approve && stillMine && convoyExists) {
    updates[`circleCars/${r.convoyId}/${r.carId}`] = { addedBy: uid, requestedBy: r.from };
    updates[`carCircles/${r.carId}/${r.convoyId}`] = true;
  }
  await db.ref().update(updates);
  if (approve && stillMine && convoyExists) {
    const ownerName = (await val(`users/${uid}/name`)) || "The owner";
    await notifyCircle(r.convoyId, uid, `${ownerName} shared ${r.carName} with ${r.convoyName}.`);
  }
  return { ok: true };
});

// Hide (or show again) my location from one person, across every convoy we share.
// Hide (or show again) my location from one person or one car, across every convoy we share.
exports.setHiddenFrom = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const target = String((req.data && req.data.uid) || "");
  const hidden = !!(req.data && req.data.hidden);
  if (!target || target === uid) throw new HttpsError("invalid-argument", "Pick someone else.");
  const carOwner = await val(`cars/${target}/owner`);
  if (carOwner) {
    if (carOwner === uid) throw new HttpsError("invalid-argument", "That's your own car.");
    if (!(await val(`visibleTo/${uid}/${target}`))) throw new HttpsError("permission-denied", "That car isn't in your convoys.");
    await db.ref().update({
      [`hiddenFrom/${uid}/${target}`]: hidden ? true : null,
      [`hiddenFromCar/${target}/${uid}`]: hidden ? true : null, // the car reads this to drop you
    });
    return { ok: true };
  }
  if (!(await sharedConvoys(uid, target)).length) throw new HttpsError("permission-denied", "You're not in a convoy together.");
  await db.ref(`hiddenFrom/${uid}/${target}`).set(hidden ? true : null);
  await recomputeUser(target);
  return { ok: true };
});

/** A car that changes hands starts clean: nobody's old "hide from this car" carries over. */
async function clearCarHides(carId, updates) {
  for (const who of Object.keys((await val(`hiddenFromCar/${carId}`)) || {})) updates[`hiddenFrom/${who}/${carId}`] = null;
  updates[`hiddenFromCar/${carId}`] = null;
}

/** Take a car off its owner's account and off every map it was on. */
async function detachCar(carId, owner, updates) {
  updates[`owners/${owner}/cars/${carId}`] = null;
  updates[`cars/${carId}/owner`] = null;
  updates[`cars/${carId}/addedAt`] = null;
  updates[`locations/${carId}`] = null;
  updates[`carViewers/${carId}`] = null;
  await unshareCarEverywhere(carId, updates);
  await clearCarHides(carId, updates);
}

// ---------------------------------------------------------------------------------------------
// A car adds another car. Cars can't scan, so the driver types the other car's code (shown under
// its QR). The new car joins the same account and the same convoys as this car, so the two cars
// see each other. A car on someone else's account can't be taken from a car: that needs a phone.

exports.onCarAddRequest = onValueWritten("/carAddRequest/{carId}", async (event) => {
  if (!event.data.after.exists()) return;
  const carId = event.params.carId;
  const code = String((event.data.after.val() || {}).code || "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  const answer = async (result, name = null) =>
    db.ref().update({ [`carAddRequest/${carId}`]: null, [`carAddResult/${carId}`]: { result, name, ts: TS } });

  const claim = code.length === 8 ? await val(`claims/${code}`) : null;
  if (!claim || !claim.carId) return answer("not_found");
  if (Date.now() - claim.createdAt > CODE_TTL_MS) {
    await db.ref(`claims/${code}`).remove();
    return answer("expired");
  }
  const other = claim.carId;
  if (other === carId) return answer("self");
  const myName = (await val(`cars/${carId}/name`)) || "Car";
  const otherName = (await val(`cars/${other}/name`)) || cleanName(claim.name) || "Car";
  if (!(await val(`cars/${other}/name`))) await db.ref(`cars/${other}/name`).set(otherName);
  // The two cars share with each other.
  const isNew = await followCar(other, carId, myName, "c");
  await followCar(carId, other, otherName, "c");
  await db.ref(`claims/${code}`).update({ result: isNew ? "followed" : "already", by: myName });
  await db.ref(`claims/${code}`).remove();
  await Promise.all([refreshCarViewers(carId), refreshCarViewers(other)]);
  await answer(isNew ? "added" : "already", otherName);
});

// ---------------------------------------------------------------------------------------------
// Where a car's location comes from. The car's own GPS (the Convoy car app's background service)
// always wins. The owner's phone fills in only as a last resort: when the car hasn't reported for
// CAR_SILENT_MS (no data plan, no signal), or for a car that can't run Convoy itself
// (kind "projection": CarPlay / Android Auto), where the phone is the only source.

const CAR_SILENT_MS = 10 * 60 * 1000;

exports.onPhoneCarFix = onValueWritten("/carFixFromPhone/{carId}", async (event) => {
  if (!event.data.after.exists()) return;
  const carId = event.params.carId;
  const fix = event.data.after.val() || {};
  await db.ref(`carFixFromPhone/${carId}`).remove();
  const [kind, current] = await Promise.all([val(`cars/${carId}/kind`), val(`locations/${carId}`)]);
  const carIsSilent = !current || current.source === "phone" || Date.now() - (current.ts || 0) > CAR_SILENT_MS;
  if (kind !== "projection" && !carIsSilent) return; // the car is reporting; its GPS wins
  await db.ref(`locations/${carId}`).set({
    lat: fix.lat, lng: fix.lng,
    acc: typeof fix.acc === "number" ? fix.acc : null,
    speed: typeof fix.speed === "number" ? fix.speed : null,
    ts: fix.ts, source: "phone",
  });
});

// ---------------------------------------------------------------------------------------------
// Preset messages from a car: to one person, one car, or a whole convoy. Presets only (no free text
// while driving), so the server holds the wording.

const PRESETS = [
  "Need a rest stop soon",
  "Need gas soon",
  "Let's stop for food",
  "Slow down, I'm falling behind",
  "All good here",
];

exports.onCarMessage = onValueWritten("/outbox/{carId}/{mid}", async (event) => {
  if (!event.data.after.exists()) return;
  const { carId, mid } = event.params;
  const msg = event.data.after.val() || {};
  await db.ref(`outbox/${carId}/${mid}`).remove();
  const text = PRESETS[msg.preset];
  const owner = await val(`cars/${carId}/owner`);
  if (!text || !owner) return;
  const carName = (await val(`cars/${carId}/name`)) || "A car";
  const ownerName = String((await val(`users/${owner}/name`)) || "").split(" ")[0];
  const from = ownerName ? `${ownerName}'s ${carName}` : carName;
  const to = String(msg.to || "");
  const canSee = async (id) => id === owner || !!(await val(`visibleTo/${owner}/${id}`)) || !!(await val(`owners/${owner}/cars/${id}`));
  const toCar = async (id) => {
    if (id === carId) return;
    await db.ref(`inbox/${id}`).push({ from, text, ts: TS });
  };

  if (msg.kind === "p" && (await canSee(to))) {
    await pushTo(to, from, text);
  } else if (msg.kind === "c" && (await canSee(to))) {
    await toCar(to);
  } else if (msg.kind === "convoy" && (await val(`userCircles/${owner}/${to}`))) {
    const [members, cars, name] = await Promise.all([val(`circleMembers/${to}`), val(`circleCars/${to}`), val(`circles/${to}/name`)]);
    await Promise.all([
      ...Object.keys(members || {}).map((uid) => pushTo(uid, `${from} → ${name || "Convoy"}`, text)),
      ...Object.keys(cars || {}).map(toCar),
    ]);
  }
});

// "Sold this car?" on the car itself: it leaves the owner's account and every phone and car that saw
// it, with no code. The new owner adds it like any car.
exports.onReleaseCar = onValueWritten("/releaseCar/{carId}", async (event) => {
  if (!event.data.after.exists()) return;
  const carId = event.params.carId;
  const owner = await val(`cars/${carId}/owner`);
  const updates = { [`releaseCar/${carId}`]: null };
  let name = null;
  if (owner) {
    name = (await val(`cars/${carId}/name`)) || "Your car";
    await detachCar(carId, owner, updates);
    for (const id of Object.keys((await val(`carRequests/${owner}`)) || {})) if (id.startsWith(`${carId}_`)) updates[`carRequests/${owner}/${id}`] = null;
  }
  await db.ref().update(updates);
  if (owner) await pushTo(owner, "Convoy", `${name} was removed from your account from the car.`);
});

exports.removeCar = onCall(async (req) => {
  const uid = requirePhoneUser(req);
  const carId = String((req.data && req.data.carId) || "");
  if ((await val(`cars/${carId}/owner`)) !== uid) throw new HttpsError("permission-denied", "That car isn't on your account.");
  const updates = {};
  await detachCar(carId, uid, updates);
  for (const id of Object.keys((await val(`carRequests/${uid}`)) || {})) if (id.startsWith(`${carId}_`)) updates[`carRequests/${uid}/${id}`] = null;
  await db.ref().update(updates);
  return { ok: true };
});

exports.expireClaims = onSchedule("every 60 minutes", async () => {
  const invites = (await val("invites")) || {};
  const gone = {};
  for (const [code, inv] of Object.entries(invites)) {
    if (typeof inv !== "object" || Date.now() - (inv.createdAt || 0) > INVITE_TTL_MS) gone[`invites/${code}`] = null;
  }
  if (Object.keys(gone).length) await db.ref().update(gone);
  const old = await db.ref("claims").orderByChild("createdAt").endAt(Date.now() - CODE_TTL_MS).get();
  const updates = {};
  old.forEach((c) => { updates[c.key] = null; });
  if (Object.keys(updates).length) await db.ref("claims").update(updates);
});

// ---------------------------------------------------------------------------------------------
// Places: "Mom arrived at Home", "Sedan left School"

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
      const hidden = kind === "p" ? Object.keys((await val(`hiddenFrom/${subjectId}`)) || {}) : [];
      await notifyCircle(c, subjectId, `${name} ${verb} ${e.placeName}`, hidden);
    }
  }
}

async function notifyCircle(circleId, exceptUid, body, skip = []) {
  const members = (await val(`circleMembers/${circleId}`)) || {};
  const circleName = (await val(`circles/${circleId}/name`)) || "Convoy";
  const tokenOwners = [];
  const tokens = [];
  for (const [uid, m] of Object.entries(members)) {
    if (uid === exceptUid || m.notify === false || skip.includes(uid)) continue;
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
  // Cars added before carViewers existed: build it once.
  if (event.data.after.exists() && !(await val(`carViewers/${event.params.carId}/_v`))) {
    await refreshCarViewers(event.params.carId);
  }
  await checkPlaces(event.params.carId, "c", event.data.after.val());
});

// ---- New identity, following and sharing backend (see convoy/core.js) ------------------------
// Runs beside the old convoy functions until the apps move over, then those are removed.
Object.assign(exports, require("./convoy/wire"));
