// Tiny persistent store. All state lives in the browser (localStorage), sealed at rest as
// inf512-v1 envelopes (src/cryptostore.js) when the browser offers IndexedDB + WebCrypto;
// balances and rewards are simulated — no blockchain, no real tokens.

import { PLANS, TEMPLATES } from './data.js';
import { sealLocal, openLocal } from './cryptostore.js';

const KEY = 'scalvs.state.v1';
const WHAT = 'state';
const listeners = new Set();
const creditMonth = () => new Date().toISOString().slice(0, 7);

export const uid = (prefix = 'id') => `${prefix}_${Math.random().toString(36).slice(2, 9)}`;

function seed() {
  const researcher = TEMPLATES[0];
  const writer = TEMPLATES[1];
  return {
    plan: 'free',
    // Billing org for real plans (src/billing.js): { orgId, apiKey, email } once created.
    billing: null,
    agents: [
      {
        id: uid('agt'), name: 'Atlas', template: researcher.id, role: researcher.role,
        instructions: 'Cite sources inline. Flag anything older than 12 months.',
        tools: [...researcher.tools], memory: true, approval: false, schedule: 'none', createdAt: Date.now(),
      },
      {
        id: uid('agt'), name: 'Quill', template: writer.id, role: writer.role,
        instructions: 'Plain, confident tone. No jargon. Keep drafts under 400 words.',
        tools: [...writer.tools], memory: true, approval: true, schedule: 'none', createdAt: Date.now(),
      },
    ],
    teams: [],
    runs: [],
    forecasts: [],
    connections: { cumulus: true, cndctr: true, firm: true },
    vault: [
      { id: uid('mem'), text: 'Organization: Infinitum Corporation, Washington, D.C.', products: ['SCALVS.ai', '+SPCTR', 'VEIL</>'] },
      { id: uid('mem'), text: 'Audience: business and government decision-makers.', products: ['SCALVS.ai'] },
    ],
    wallet: {
      creditMonth: creditMonth(),
      creditsUsed: 0,
      activity: 0,
      sclv: 0,
      sclvThisWeek: 0,
      usd: 0,
      adsOptIn: false,
      adsDays: 0,
      datasets: {},
      ledger: [],
    },
  };
}

function load() {
  try {
    const raw = localStorage.getItem(KEY);
    if (raw) return { ...seed(), ...JSON.parse(raw) };
  } catch { /* storage unavailable: fall back to memory */ }
  return seed();
}

let state = load();

// Migration, on first write after boot: a plaintext state blob is replaced by an INF5
// envelope as soon as the browser offers IndexedDB + WebCrypto; an envelope that fails
// to open (e.g. site data partly cleared) is treated as absent, exactly like a corrupted
// legacy blob today. Until the master is ready the store keeps the previous behaviour.
(async () => {
  const sealed = await openLocal(WHAT, typeof localStorage !== 'undefined' ? localStorage.getItem(KEY) : null);
  if (sealed) {
    try {
      state = { ...state, ...JSON.parse(sealed) };
      listeners.forEach((fn) => fn(state));
    } catch { /* unopenable or corrupt: keep what plaintext offered */ }
  }
})();

function persist() {
  const plain = JSON.stringify(state);
  try {
    // Write plaintext first (behaviour unchanged when sealing is unavailable), then
    // overwrite with the INF5 envelope once the master is ready. Reads of either form work.
    localStorage.setItem(KEY, plain);
  } catch { /* ignore */ }
  (async () => {
    try {
      const env = await sealLocal(WHAT, plain);
      if (env) {
        try { localStorage.setItem(KEY, env); } catch { /* ignore */ }
      }
    } catch { /* keep the plaintext copy */ }
  })();
}

export const getState = () => {
  const month = creditMonth();
  // Preserve legacy usage when upgrading; start tracking the period from now.
  if (!state.wallet.creditMonth) { state.wallet.creditMonth = month; persist(); }
  else if (state.wallet.creditMonth < month) {
    state.wallet.creditMonth = month;
    state.wallet.creditsUsed = 0;
    persist();
  }
  return state;
};

export function update(mutator) {
  mutator(state);
  persist();
  listeners.forEach((fn) => fn(state));
}

export function subscribe(fn) {
  listeners.add(fn);
  return () => listeners.delete(fn);
}

export function reset() {
  // Keep the billing account and paid plan: resetting prototype data must not orphan a subscription.
  const { billing, plan } = state;
  state = seed();
  if (billing) Object.assign(state, { billing, plan });
  persist();
  listeners.forEach((fn) => fn(state));
}

export const plan = () => PLANS[state.plan];

export function addLedger(entry) {
  state.wallet.ledger.unshift({ id: uid('tx'), at: Date.now(), ...entry });
  state.wallet.ledger = state.wallet.ledger.slice(0, 60);
}

