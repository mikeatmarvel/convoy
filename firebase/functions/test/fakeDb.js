"use strict";

/**
 * In-memory stand-in for the Admin SDK's Realtime Database, covering only what convoy/core.js
 * uses: ref().get/set/update/remove/transaction and orderByKey().startAt().endAt().limitToFirst().
 * Every call yields to the event loop first, so concurrent calls interleave the way real ones do;
 * a transaction's read-modify-write is atomic, as on the server.
 */

const clone = (v) => (v === undefined ? null : JSON.parse(JSON.stringify(v)));
const split = (path) => String(path || "").split("/").filter(Boolean);
const tick = () => new Promise((r) => setImmediate(r));

function prune(v) {
  if (v === null || v === undefined) return null;
  if (typeof v !== "object") return v;
  const out = {};
  for (const [k, c] of Object.entries(v)) {
    const p = prune(c);
    if (p !== null) out[k] = p;
  }
  return Object.keys(out).length ? out : null;
}

class FakeDb {
  constructor(data = {}) { this.data = prune(clone(data)) || {}; }

  read(parts) {
    let cur = this.data;
    for (const p of parts) {
      if (cur === null || typeof cur !== "object" || !(p in cur)) return null;
      cur = cur[p];
    }
    return clone(cur);
  }

  write(parts, value) {
    const v = prune(clone(value));
    if (!parts.length) { this.data = v || {}; return; }
    let cur = this.data;
    const trail = [];
    for (const p of parts.slice(0, -1)) {
      if (cur[p] === null || typeof cur[p] !== "object") cur[p] = {};
      trail.push([cur, p]);
      cur = cur[p];
    }
    const last = parts[parts.length - 1];
    if (v === null) delete cur[last]; else cur[last] = v;
    for (let i = trail.length - 1; i >= 0; i--) {
      const [parent, key] = trail[i];
      if (parent[key] && typeof parent[key] === "object" && !Object.keys(parent[key]).length) delete parent[key];
    }
  }

  ref(path) { return new FakeRef(this, split(path)); }
  dump(path) { return this.read(split(path)); }
}

const snap = (value) => ({ val: () => clone(value), exists: () => value !== null });

class FakeRef {
  constructor(db, parts) { this.db = db; this.parts = parts; this.q = null; }

  async get() {
    await tick();
    const v = this.db.read(this.parts);
    if (!this.q || v === null || typeof v !== "object") return snap(v);
    const keys = Object.keys(v).sort()
      .filter((k) => (this.q.start === undefined || k >= this.q.start) && (this.q.end === undefined || k <= this.q.end))
      .slice(0, this.q.limit ?? Infinity);
    return snap(keys.length ? Object.fromEntries(keys.map((k) => [k, v[k]])) : null);
  }

  async set(value) { await tick(); this.db.write(this.parts, value); }
  async remove() { return this.set(null); }

  async update(values) {
    await tick();
    for (const [rel, v] of Object.entries(values)) this.db.write([...this.parts, ...split(rel)], v);
  }

  async transaction(fn) {
    await tick();
    const cur = this.db.read(this.parts);
    const next = fn(clone(cur));
    if (next === undefined) return { committed: false, snapshot: snap(cur) };
    this.db.write(this.parts, next);
    return { committed: true, snapshot: snap(this.db.read(this.parts)) };
  }

  orderByKey() { const r = new FakeRef(this.db, this.parts); r.q = { ...(this.q || {}) }; return r; }
  startAt(k) { this.q.start = k; return this; }
  endAt(k) { this.q.end = k; return this; }
  limitToFirst(n) { this.q.limit = n; return this; }
}

module.exports = { FakeDb };
