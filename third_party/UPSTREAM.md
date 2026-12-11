# Vendored: inf512-v1 reference library

Source: repo `InfinitumCorp/infinitum-crypto`, branch `feat/inf512-v1`
Upstream commit: `6d7b7751354059ee594cf3635e9cdf07780da371` ("Add README and SECURITY-ENCRYPTION.md")

Vendored files (this directory):
- `format.ts` — byte-identical to upstream `src/format.ts` (frozen envelope).
- `node.ts`   — identical to upstream `src/node.ts` except import specifiers (`see below`).
- `web.ts`    — identical to upstream `src/web.ts` except import specifiers (`see below`).
- `index.ts`  — identical to upstream `src/index.ts` except import specifiers (`see below`).
Line endings are LF here; upstream files arrived CRLF on this checkout. No other byte differs
(verified in tests by reproducing every vector field).

Deliberate deviation (only one): import specifiers use `.ts` extensions
(`./format.ts`, `./node.ts`, `./web.ts`) instead of `.js`. Upstream compiles TS
to JS with tsc; this repo runs TypeScript directly via Node's built-in type
stripping in tests, which requires the real file extension.
No statement or byte of library logic was changed, so the frozen envelope and
the vectors remain the contract.

Second deviation, mechanical only: this repo is a static GitHub Pages site whose
browsers load raw ES modules — they cannot execute TypeScript. `*.mjs` here are
machine-generated type-strips of the byte-identical `.ts` files (`esbuild
--format=esm`, import specifiers `.js`→`.mjs`). `tests/inf512.test.js` proves on
every run that each `.mjs` twin reproduces every field of the frozen vectors,
so a drifted twin cannot ship. Regenerate with:

    esbuild third_party/inf512-v1/<name>.ts --format=esm --target=es2022 \
      --outfile=third_party/inf512-v1/<name>.mjs
    # then rewrite "./format.js" -> "./format.mjs" (and ./node.js) in the output

The browser path uses only `web.mjs` (`format.mjs` + `web.mjs`; `index.mjs` and
`node.mjs` exist for Node tests). Upstream `SECURITY-ENCRYPTION.md` and
`README.md`: see that repository for the authoritative scope notes;
this repo's own `SECURITY-ENCRYPTION.md` documents how scalvs-ru applies it.

Argon2id lives in `node.ts` but is not used by this product (no password-derived
keys). XTS (`sealXts`/`openXts`) is vendored unchanged and exercised by vectors
tests in Node, but scalvs-ru persists only browser localStorage — there are no
files, volumes or local DBs here, so production code paths use GCM only
(WebCrypto has no XTS; XTS is not faked in the browser).
