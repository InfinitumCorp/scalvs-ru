# Security: inf512-v1 encryption in scalvs-ru

**There is no "AES-512".** inf512-v1 means *512-bit key material*: a 512-bit master key,
AES-256-GCM, and SHA-512-based HKDF (reference: `third_party/inf512-v1`, vendored unmodified
from `InfinitumCorp/infinitum-crypto`, commit `6d7b7751354059ee594cf3635e9cdf07780da371`).

## What is covered

Everything this product persists is browser state; it is sealed at rest as an inf512-v1
AES-256-GCM envelope before it reaches `localStorage`:

| Data | Where | Protection |
|---|---|---|
| Full app state — agents (instructions), teams, Context Vault memories, wallet/ledger, runs, forecasts, connections, plan and billing record (`orgId`, `apiKey`, `email`) | `localStorage` key `scalvs.state.v1` | `src/store.js` seals via `src/cryptostore.js`: INF5 GCM envelope under the per-browser 512-bit master |
| Wrapped master | `localStorage` key `scalvs.inf512.key` | AES-GCM blob sealed by a non-extractable wrap key that never leaves IndexedDB/WebCrypto |

Envelope layout (frozen): `"INF5" | v=1 | alg=1(GCM) | kdf=1(HKDF-SHA-512) | flags=0 |
salt(32) | nonce(12) | ciphertext | tag(16)`; AAD = header ‖ info;
subkey = HKDF-SHA-512(master, salt, info), info = `inf512-v1|scalvs|state|local`.
A fresh salt + nonce on every write gives each stored copy its own subkey.

## Key management

- One 64-byte master per browser profile. First run generates it with
  `crypto.getRandomValues`, seals it under a non-extractable AES-GCM wrap key held in
  IndexedDB (`scalvs-inf512` store), and parks only the wrapped blob in localStorage.
  No key material is ever written to localStorage in the clear and nothing is committed to git.
- Clearing all site data loses master and state together (by design). Clearing only
  localStorage loses the master → existing envelopes fail to open and are treated as absent,
  same as a corrupted legacy blob today.
- **Rotation**: there is no UI rotation path yet. Re-sealing under a new master means writing
  a new wrapped master slot and re-saving the store (next write migrates); old envelopes then
  read as absent.

## Migration

`src/store.js` keeps today's behaviour when sealing is unavailable, so no data is lost or
duplicated:

- On boot, any stored value that *is* an INF5 envelope is opened and merged over the seed;
  plaintext values load exactly as before.
- On every persist, the plaintext JSON is written first (unchanged fallback) and then
  overwritten with the sealed envelope once the master is ready. A pre-existing plaintext
  blob therefore migrates to an envelope on the first write after upgrade.

## What is deliberately NOT covered

- **Transport/TLS**: nginx/Let's Encrypt on the Yandex box serves HTTPS; this repo does not
  handle transport encryption.
- **The Cumulus ID bar session token** (`public/cumulus-bar.js`): vendored identity-provider
  code storing its token in sessionStorage; owned by id.cumuluscloud.app, left untouched.
- **Interface language choice** (`infinitum.lang`): not secret.
- **Active XSS on ru.scalvs.app**: localStorage is readable by page script; this sealing
  protects copies taken off the machine (stolen backups, other origins, shared-computer
  disks), not malicious scripts running on the page itself.
- **Server-side records**: `api/run` / `api/forecast` are proxied; their storage belongs to
  the scalvs backend, which has its own inf512-v1 coverage.
- **Searchable fields**: everything is one opaque envelope; no field-level queries inside it.

## Honest limits

- XTS (`sealXts`/`openXts`) is vendored but unused: browsers have no XTS and this repo stores
  only KV values in localStorage — GCM covers them. XTS is not faked in the browser.
- Argon2id exists upstream but is unused here (no password-derived keys).
- The `.mjs` twins of the reference library are machine-generated type-strips;
  `tests/inf512.test.js` proves against the frozen vectors on every run that they are
  byte-equivalent to the reference implementation.
- Not FIPS validated.
