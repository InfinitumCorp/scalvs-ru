// inf512-v1 at rest in this browser: everything src/store.js persists (agents, teams,
// Context Vault memories, wallet/ledger, billing) is sealed as an INF5 AES-256-GCM
// envelope before it reaches localStorage, under a 512-bit master key held by this
// browser profile. There is no "AES-512": inf512-v1 means 512-bit key material —
// HKDF-SHA-512 over the master, then AES-256-GCM — exactly like the reference web.ts
// (third_party/inf512-v1, mirrored to .mjs for the browser). Envelope bytes match the
// frozen format and its vectors.
//
// Key storage:
//   - IndexedDB holds one non-extractable AES-GCM 256 wrap key per browser profile.
//   - First run generates a random 64-byte inf512-v1 master (crypto.getRandomValues),
//     seals it under that wrap key and parks the blob in localStorage
//     ('scalvs.inf512.key'). localStorage alone therefore never contains key material
//     in the clear; clearing site data loses both halves together.
//   - Every persisted value is sealed with a fresh salt + nonce per write: each
//     envelope gets its own subkey, info = "inf512-v1|scalvs|<what>|local".
//
// Honest limits (see SECURITY-ENCRYPTION.md): localStorage is origin-scoped but
// readable by any script on the page, so this sealing protects the stored blob taken
// off the machine (a stolen backup, another origin's copy, a shared computer's disk)
// — not active XSS on ru.scalvs.app itself.
//
// Fallback: without IndexedDB + WebCrypto (or when parking the wrapped master fails)
// localMaster() returns null and the store keeps today's plaintext behaviour — one
// console warning, no behaviour change.

import { sealGcm, openGcm } from '../third_party/inf512-v1/web.mjs';

const KEY_STORE = 'scalvs-inf512';
const KEY_ID = 'wrap-key';
export const MASTER_SLOT = 'scalvs.inf512.key';
const enc = new TextEncoder();
const dec = new TextDecoder();
const b64url = (bytes) => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const unb64url = (s) => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/')), (c) => c.charCodeAt(0));

let warnedNoCrypto = false;
function warnOnce(text) {
  if (!warnedNoCrypto && typeof console !== 'undefined') {
    warnedNoCrypto = true;
    console.warn(`inf512-v1: ${text} The store keeps writing plaintext until it is available.`);
  }
}

function idb() {
  return typeof indexedDB !== 'undefined' ? indexedDB : null;
}

/** One non-extractable AES-GCM 256 wrap key per browser profile, via IndexedDB. */
async function wrapKey() {
  if (!idb()) return null; // no IndexedDB: caller falls back to plaintext behaviour
  const db = await new Promise((resolve, reject) => {
    const open = indexedDB.open(KEY_STORE, 1);
    open.onupgradeneeded = () => open.result.createObjectStore(KEY_ID);
    open.onsuccess = () => resolve(open.result);
    open.onerror = () => reject(open.error);
    open.onblocked = () => reject(new Error('indexeddb blocked'));
  });
  try {
    const existing = await new Promise((resolve, reject) => {
      const tx = db.transaction(KEY_ID, 'readonly');
      const req = tx.objectStore(KEY_ID).get(KEY_ID);
      req.onsuccess = () => resolve(req.result || null);
      req.onerror = () => reject(req.error);
    });
    if (existing) return existing;
    const key = await crypto.subtle.generateKey({ name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
    await new Promise((resolve, reject) => {
      const tx = db.transaction(KEY_ID, 'readwrite');
      tx.objectStore(KEY_ID).put(key, KEY_ID);
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error);
    });
    return key;
  } finally {
    db.close();
  }
}

/**
 * The browser's 64-byte inf512-v1 master: generated once, sealed under the IndexedDB
 * wrap key, parked in localStorage. Returns null when unavailable (private mode quirks),
 * in which case persistence falls back to plaintext behaviour with one warning.
 */
export async function localMaster(storage = typeof localStorage !== 'undefined' ? localStorage : null) {
  if (!storage || typeof crypto?.subtle?.encrypt !== 'function') {
    warnOnce('WebCrypto or IndexedDB is unavailable.');
    return null;
  }
  let wrap;
  try { wrap = await wrapKey(); } catch { warnOnce('IndexedDB is blocked.'); return null; }
  if (!wrap) { warnOnce('IndexedDB is unavailable.'); return null; }
  const parked = storage.getItem(MASTER_SLOT);
  if (parked) {
    try {
      const raw = await crypto.subtle.decrypt({ name: 'AES-GCM', iv: unb64url(parked).slice(0, 12) },
        wrap, unb64url(parked).slice(12));
      const master = new Uint8Array(raw);
      if (master.length === 64) return master;
    } catch { /* fall through: regenerate */ }
  }
  const master = crypto.getRandomValues(new Uint8Array(64));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, wrap, master));
  const blob = new Uint8Array(iv.length + ct.length);
  blob.set(iv); blob.set(ct, iv.length);
  try { storage.setItem(MASTER_SLOT, b64url(blob)); } catch { warnOnce('localStorage refused the wrapped master.'); return null; }
  return master;
}

/**
 * Seal a string for localStorage. Returns the INF5 envelope base64url, or null when no
 * master is available (caller stores the value as-is — behaviour unchanged).
 */
export async function sealLocal(what, text, master = null, storage = null) {
  const m = master ?? (await localMaster(storage ?? (typeof localStorage !== 'undefined' ? localStorage : null)));
  if (!m) return null;
  const info = `inf512-v1|scalvs|${what}|local`;
  return b64url(await sealGcm(m, info, enc.encode(text)));
}

/** Open a sealedLocal envelope; returns null when it cannot be opened (treated as absent). */
export async function openLocal(what, envelope, master = null, storage = null) {
  if (typeof envelope !== 'string') return null;
  let raw;
  try { raw = unb64url(envelope); } catch { return null; }
  if (!raw || raw.length < 4) return null;
  const m = master ?? (await localMaster(storage ?? (typeof localStorage !== 'undefined' ? localStorage : null)));
  if (!m) return null;
  try {
    return dec.decode(await openGcm(m, `inf512-v1|scalvs|${what}|local`, raw));
  } catch {
    return null;
  }
}
