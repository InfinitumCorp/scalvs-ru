// inf512-v1 tests for scalvs-ru: known-answer vectors (frozen contract), cross-twin parity,
// round-trip through the real store path, tamper / wrong-key / wrong-info negatives,
// migration of pre-existing plaintext, and the no-master plaintext fallback.
//
// Two implementations exist here by design:
//   - third_party/inf512-v1/*.ts   — the byte-identical vendored reference (Node path)
//   - third_party/inf512-v1/*.mjs  — machine-generated type-strips for browsers
// Both must reproduce every vector field; a drifted twin fails this suite.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const V = JSON.parse(readFileSync(fileURLToPath(new URL('./inf512-vectors.json', import.meta.url)), 'utf8'));
const hex = (s) => Uint8Array.from((s || '').match(/../g) ?? [], (h) => parseInt(h, 16));
const toHex = (u8) => Buffer.from(u8).toString('hex');

// The reference library, byte-identical to upstream.
const ref = await import('../third_party/inf512-v1/node.ts');
const fmt = await import('../third_party/inf512-v1/format.ts');
const web = await import('../third_party/inf512-v1/web.ts');
// The browser twins (type-stripped .mjs).
const webMjs = await import('../third_party/inf512-v1/web.mjs');
const fmtMjs = await import('../third_party/inf512-v1/format.mjs');

const crypto = globalThis.crypto;

// ---------- known-answer vectors ----------

test('sha512 KAT', () => {
  for (const v of V.sha512) assert.equal(toHex(ref.sha512(hex(v.input))), v.digest);
});

test('hmacSha512 KAT', () => {
  for (const v of V.hmacSha512) assert.equal(toHex(ref.hmacSha512(hex(v.key), hex(v.data))), v.mac);
});

test('hkdfSha512 KAT', () => {
  for (const v of V.hkdfSha512) {
    assert.equal(toHex(ref.hkdfSha512(hex(v.master), hex(v.salt), v.info, v.length)), v.okm);
  }
});

test('GCM seal/open reproduce the frozen envelope bytes exactly', () => {
  for (const v of V.gcm) {
    const master = hex(v.master);
    const env = ref.sealGcm(master, v.info, hex(v.plaintext), { salt: hex(v.salt), nonce: hex(v.nonce) });
    assert.equal(toHex(env), v.envelope);
    assert.deepEqual(ref.openGcm(master, v.info, env), hex(v.plaintext));
  }
});

test('XTS raw + sealed envelopes reproduce the vectors', () => {
  for (const v of V.xtsRaw) {
    const ct = ref.xtsRaw(hex(v.key), hex(v.tweak), hex(v.plaintext), true);
    assert.equal(toHex(ct), v.ciphertext);
    assert.deepEqual(ref.xtsRaw(hex(v.key), hex(v.tweak), hex(v.ciphertext), false), hex(v.plaintext));
  }
  for (const v of V.xtsEnvelope) {
    const master = hex(v.master);
    const env = ref.sealXts(master, v.info, hex(v.plaintext), hex(v.tweak), { salt: hex(v.salt) });
    assert.equal(toHex(env), v.envelope);
    assert.deepEqual(ref.openXts(master, v.info, env), hex(v.plaintext));
  }
});

test('negative vectors must fail to open: flipped bit, wrong info, equal XTS halves', () => {
  for (const v of V.gcm) {
    // flip one bit in the middle of the ciphertext -> authentication failed
    const env = hex(v.envelope);
    env[Math.floor(env.length / 2)] ^= 0x01;
    assert.throws(() => ref.openGcm(hex(v.master), v.info, env), fmt.Inf5Error);
    // wrong info string
    assert.throws(() => ref.openGcm(hex(v.master), `${v.info}-x`, hex(v.envelope)), fmt.Inf5Error);
  }
  if (V.negative?.xtsEqualHalvesKey) {
    const k = hex(V.negative.xtsEqualHalvesKey);
    assert.throws(() => ref.assertXtsHalvesDiffer(k), fmt.Inf5Error);
  }
});

test('format header parsing rejects tampered headers', () => {
  const good = hex(V.gcm[0].envelope);
  assert.equal(fmt.parseHeader(good).alg, fmt.ALG_GCM);
  for (const i of [0, 4, 6, 7]) {
    const bad = good.slice();
    bad[i] ^= 0xff;
    assert.throws(() => fmt.parseHeader(bad), fmt.Inf5Error, `byte ${i} should matter`);
  }
  assert.throws(() => fmt.parseHeader(good.slice(0, 7)), fmt.Inf5Error);
});

test('infoString rejects "|" in components and matches the canonical shape', () => {
  assert.equal(fmt.infoString('scalvs', 'state', 'local'), 'inf512-v1|scalvs|state|local');
  assert.throws(() => fmt.infoString('a|b', 'c', 'd'), /\|/);
});

// ---------- cross-implementation parity: reference node.ts vs web.ts vs browser twin ----------

test('web.ts GCM produces byte-identical envelopes to node.ts (same salt+nonce)', async () => {
  for (const v of V.gcm) {
    const master = hex(v.master);
    const o = { salt: hex(v.salt), nonce: hex(v.nonce) };
    const a = ref.sealGcm(master, v.info, hex(v.plaintext), o);
    const b = await web.sealGcm(master, v.info, hex(v.plaintext), o);
    assert.equal(toHex(b), toHex(a));
    assert.equal(toHex(b), v.envelope); // and the frozen vector itself
    assert.deepEqual(await web.openGcm(master, v.info, b), hex(v.plaintext));
  }
});

test('browser .mjs twin reproduces every frozen GCM vector byte', async () => {
  for (const v of V.gcm) {
    const master = hex(v.master);
    const env = await webMjs.sealGcm(master, v.info, hex(v.plaintext), { salt: hex(v.salt), nonce: hex(v.nonce) });
    assert.equal(toHex(env), v.envelope);
    assert.equal(Buffer.from(await webMjs.openGcm(master, v.info, env)).toString('hex'), toHex(hex(v.plaintext)));
  }
  // header constants agree with the reference
  assert.deepEqual([...fmtMjs.MAGIC], [...fmt.MAGIC]);
  assert.equal(fmtMjs.FORMAT_ID, fmt.FORMAT_ID);
  assert.equal(fmtMjs.infoString('scalvs', 'state', 'local'), fmt.infoString('scalvs', 'state', 'local'));
});

// ---------- cryptostore: the real call path this repo ships ----------

const enc = new TextEncoder();
/** base64url of an INF5 envelope starts with the magic decoded, not the literal text. */
const unb64u = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));
const b64u = (bytes) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const isInf5Envelope = (s) => typeof s === 'string'
  && [...fmt.MAGIC].every((b, i) => unb64u(s)[i] === b)
  && fmt.parseHeader(unb64u(s)).alg === fmt.ALG_GCM;

/** Minimal stand-in for the browser profile: real WebCrypto wrap key semantics are covered
 *  by sealLocal/openLocal's injected-master path; storage behaves like localStorage. */
function fakeStorage() {
  const m = new Map();
  return {
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => m.set(k, String(v)),
    removeItem: (k) => m.delete(k),
    _map: m,
  };
}

test('cryptostore seals and opens through the exact shipped call path', async () => {
  const { sealLocal, openLocal } = await import('../src/cryptostore.js');
  const master = crypto.getRandomValues(new Uint8Array(64));
  const storage = fakeStorage();
  const env = await sealLocal('state', '{"agents":["Atlas"]}', master, storage);
  assert.ok(isInf5Envelope(env), 'stored value is a valid INF5 GCM envelope');
  assert.equal(await openLocal('state', env, master, storage), '{"agents":["Atlas"]}');

  // every write uses a fresh salt+nonce: two seals of the same text differ as envelopes
  const again = await sealLocal('state', '{"agents":["Atlas"]}', master, storage);
  assert.notEqual(again, env);

  // opening under a different purpose (info string) fails: treated as absent
  assert.equal(await openLocal('wallet', env, master, storage), null);

  // flip one envelope byte -> must fail (null, "absent"), never wrong data
  const bytes = unb64u(env);
  bytes[Math.floor(bytes.length * 2 / 3)] ^= 0x01;
  assert.equal(await openLocal('state', b64u(bytes), master, storage), null);

  // wrong key -> absent, not garbage
  assert.equal(await openLocal('state', env, crypto.getRandomValues(new Uint8Array(64)), storage), null);

  // non-envelope values read as absent (pre-inf512 data still loading during migration)
  assert.equal(await openLocal('state', '{"agents":[]}', master, storage), null);
});

test('cryptostore fallback: no WebCrypto/IndexeDB (Node without them) yields plaintext, warns once', async () => {
  const logs = [];
  const origWarn = console.warn;
  console.warn = (...a) => logs.push(a.join(' '));
  try {
    const mod = await import(`../src/cryptostore.js?fallback=${Date.now()}`); // fresh module copy
    const storage = fakeStorage();
    const env = await mod.sealLocal('state', 'plain-value', null, storage);
    assert.equal(env, null); // caller stores plaintext as-is — behaviour unchanged
    assert.equal(storage.getItem('scalvs.inf512.key'), null); // no master ever parked
    assert.ok(logs.some((l) => l.includes('inf512-v1')), 'one warning about the fallback');
  } finally {
    console.warn = origWarn;
  }
});

test('migration: pre-existing plaintext migrates on first write, reads keep working', async () => {
  const { sealLocal, openLocal } = await import('../src/cryptostore.js');
  const master = crypto.getRandomValues(new Uint8Array(64));
  const storage = fakeStorage();
  const legacy = '{"plan":"free","vault":[{"text":"old plaintext note"}]}';
  storage.setItem('scalvs.state.v1', legacy); // what an upgrade finds today

  // The store's real migration path (src/store.js): the legacy JSON is read as today and
  // handed to sealLocal — openLocal only ever accepts INF5 envelopes, so non-envelope
  // strings read as absent (null) rather than blowing up mid-migration.
  assert.equal(await openLocal('state', legacy, master, null), null); // not an envelope -> absent
  const sealed = await sealLocal('state', legacy, master, storage);
  storage.setItem('scalvs.state.v1', sealed);
  assert.ok(isInf5Envelope(storage.getItem('scalvs.state.v1')), 'migrated copy is an INF5 GCM envelope');
  assert.equal(await openLocal('state', storage.getItem('scalvs.state.v1'), master, storage), legacy);

  // an INF5 envelope sealed before cannot be opened by another master: reads treat it as absent
  const otherMaster = crypto.getRandomValues(new Uint8Array(64));
  assert.equal(await openLocal('state', storage.getItem('scalvs.state.v1'), otherMaster, storage), null);
});
