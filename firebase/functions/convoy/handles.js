"use strict";

/**
 * Public @handles. The handle is only a lookup key: every relationship points at the
 * account's permanent internal ID, so a handle can change later without breaking follows.
 *
 * Rules: 3–20 characters, lowercase letters, digits, "_" and ".", no "." at either end and
 * no "..". Input is trimmed, a leading "@" is dropped and letters are lowercased, so
 * "@Antaran.Family" and "antaran.family" are the same handle.
 */

const MIN = 3;
const MAX = 20;

// Names people could mistake for Convoy itself or for staff.
const RESERVED = new Set([
  "convoy", "convoyapp", "admin", "administrator", "support", "help", "staff", "team",
  "official", "security", "safety", "root", "system", "moderator", "mod", "null",
  "undefined", "me", "you", "everyone", "anonymous", "guest", "marvelapps",
]);

/** @returns {{ok: true, handle: string} | {ok: false, reason: string}} */
function normalizeHandle(raw) {
  if (typeof raw !== "string") return { ok: false, reason: "empty" };
  const handle = raw.trim().replace(/^@/, "").toLowerCase();
  if (!handle) return { ok: false, reason: "empty" };
  if (handle.length < MIN) return { ok: false, reason: "too-short" };
  if (handle.length > MAX) return { ok: false, reason: "too-long" };
  if (!/^[a-z0-9_.]+$/.test(handle)) return { ok: false, reason: "characters" };
  if (handle.startsWith(".") || handle.endsWith(".") || handle.includes("..")) {
    return { ok: false, reason: "dots" };
  }
  if (RESERVED.has(handle.replace(/[_.]/g, ""))) return { ok: false, reason: "reserved" };
  return { ok: true, handle };
}

/** A search prefix: same characters as a handle, at least 2 of them. */
function normalizePrefix(raw) {
  if (typeof raw !== "string") return null;
  const p = raw.trim().replace(/^@/, "").toLowerCase();
  if (p.length < 2 || p.length > MAX || !/^[a-z0-9_.]+$/.test(p)) return null;
  return p;
}

// Realtime Database keys can't hold "." — store handles with "." swapped for ",".
const handleKey = (handle) => handle.replace(/\./g, ",");
const keyToHandle = (key) => key.replace(/,/g, ".");

module.exports = { normalizeHandle, normalizePrefix, handleKey, keyToHandle, MIN, MAX };
