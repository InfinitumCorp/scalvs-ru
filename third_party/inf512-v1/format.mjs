const MAGIC = new Uint8Array([73, 78, 70, 53]);
const VERSION = 1;
const ALG_GCM = 1;
const ALG_XTS = 2;
const KDF_HKDF_SHA512 = 1;
const HEADER_LEN = 8;
const SALT_LEN = 32;
const GCM_NONCE_LEN = 12;
const GCM_TAG_LEN = 16;
const XTS_TWEAK_LEN = 16;
const XTS_MIN_LEN = 16;
const MAC_LEN = 64;
const MASTER_LEN = 64;
const FORMAT_ID = "inf512-v1";
function header(alg) {
  return Uint8Array.from([...MAGIC, VERSION, alg, KDF_HKDF_SHA512, 0]);
}
function infoString(product, purpose, id) {
  for (const p of [product, purpose, id]) {
    if (p.includes("|")) throw new Error("info components must not contain '|'");
  }
  return `${FORMAT_ID}|${product}|${purpose}|${id}`;
}
class Inf5Error extends Error {
}
function parseHeader(b) {
  if (b.length < HEADER_LEN) throw new Inf5Error("short envelope");
  for (let i = 0; i < 4; i++) if (b[i] !== MAGIC[i]) throw new Inf5Error("bad magic");
  if (b[4] !== VERSION) throw new Inf5Error("unsupported version");
  if (b[6] !== KDF_HKDF_SHA512 || b[7] !== 0) throw new Inf5Error("unsupported kdf/flags");
  if (b[5] !== ALG_GCM && b[5] !== ALG_XTS) throw new Inf5Error("unsupported alg");
  return { alg: b[5] };
}
export {
  ALG_GCM,
  ALG_XTS,
  FORMAT_ID,
  GCM_NONCE_LEN,
  GCM_TAG_LEN,
  HEADER_LEN,
  Inf5Error,
  KDF_HKDF_SHA512,
  MAC_LEN,
  MAGIC,
  MASTER_LEN,
  SALT_LEN,
  VERSION,
  XTS_MIN_LEN,
  XTS_TWEAK_LEN,
  header,
  infoString,
  parseHeader
};
