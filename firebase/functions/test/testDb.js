"use strict";

/**
 * The database the backend tests run against.
 *  - Normally: the in-memory FakeDb (fast, no setup).
 *  - Under the Firebase emulator (FIREBASE_DATABASE_EMULATOR_HOST set, as `npm run test:emulator`
 *    does): the real Realtime Database emulator through the Admin SDK, so transactions, multi-path
 *    updates and queries behave exactly as in production. Each test starts from an empty database.
 */

const { FakeDb } = require("./fakeDb");

const host = process.env.FIREBASE_DATABASE_EMULATOR_HOST;
let app = null;

async function makeTestDb() {
  if (!host) return new FakeDb();
  const admin = require("firebase-admin");
  if (!app) {
    app = admin.initializeApp(
      { projectId: "demo-convoy", databaseURL: `http://${host}?ns=demo-convoy-core` },
      "convoy-core-tests",
    );
  }
  const db = app.database();
  await db.ref().set(null);
  return {
    ref: (path) => db.ref(path),
    dump: async (path) => (await db.ref(path).get()).val(),
  };
}

async function closeTestDb() {
  if (app) await app.delete();
  app = null;
}

module.exports = { makeTestDb, closeTestDb, usingEmulator: !!host };
