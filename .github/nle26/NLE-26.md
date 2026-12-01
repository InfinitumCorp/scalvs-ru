# NLE-26: Full Infinitum Aether build with FabriC comms/UX features

You are Qwen Code running unattended on Infinitum MIL (guest hostname may still be infinitum-odin). Work nonstop on this repo. Do not wait for a human. Do not ask anyone to click, log in, choose, or create a key.

## Where you are
- Working tree: /home/yc-user/aether-build/aether
- Branch: feat/aether-full-build (created from main at 9a54c3c8 or newer). Never merge to main. Never merge existing PRs (Aether #12, #6 draft AdMob).
- Feature source (READ ONLY — do not modify, commit, or push): /home/yc-user/aether-build/fabric (main @ 009f11d1 or newer)
- Optional read-only references: /home/yc-user/aether-build/hrvst, /home/yc-user/aether-build/eidetic
- fabric-ru is the Russia Synapse homeserver, not the app. Do not treat it as product source.
- OmniRoute (already running): http://127.0.0.1:20128/v1 , model auto/best-coding, 100% free models only. Do not change OmniRoute listen address (must stay 127.0.0.1). Do not revert CLOUDFLARE_PLAYGROUND_CHROME_PATH. Do not open ports 22 or 20128. Do not touch firewalls. mil-http-proxy 10.131.0.24:8888 must stay up.
- Use HTTP/HTTPS proxy http://10.131.0.24:8888 for egress, but NO_PROXY must include 127.0.0.1,localhost,10.0.0.0/8 so local OmniRoute calls are not proxied.

## Hard bans
- Do not buy or use a QwenCloud Token Plan or PAYG key. Do not invent keys. Do not accept new legal terms. Do not start the Mil suite product. Do not use Dolphin, xAI/Grok, llama-server, mlx-qwen, or any paid key.
- No secrets in git. Never print, log, or commit API keys, ~/.infinitum-secrets/*, or .env values.
- Do not replace Aether’s Rust core/protocol (Noise XX + ML-KEM-768) with FabriC’s ratchet.
- Keep ÆTHER MIL branding and the existing Aether visual design. Do not copy FabriC’s UI skin. Do not restyle or change product UIs; add controls only where a capability needs them.
- Gated off by default and disabled in MIL builds: ads, $FAB/Plus/Stripe, commercial data-economy, commercial HRVST telemetry, Twilio PSTN, paid Anthropic/Scalvs-cloud.
- Keep Field/Maps/eidetic on the military path; no commercial market.
- Do not push to origin unless a working non-interactive GitHub credential already exists; if push is blocked, keep committing locally and record that in /home/yc-user/aether-build/state/STATUS.md.

## Resource limits (4 GiB RAM, ~12 GiB disk free at start)
- Watch disk and RAM before heavy steps. If disk free falls below 2 GiB, stop compiling, clean target/ scratch you created, and write the blockage to STATUS.md.
- Use CARGO_BUILD_JOBS=1 (already exported). Do not run many parallel compilers.
- Do not install Android SDK/NDK unless NDK is already present. If NDK/SDK is missing, skip assembleDebug and record it as blocked in STATUS.md. Do not download multi-gigabyte SDKs.
- Prefer cargo test (host) first; then web WASM if disk allows; Android only if NDK is present.
- Swap is 0. Avoid OOM: no extra Chrome, no extra servers bound off-loopback.

## Priority order
1. Tooling already on the machine: rustc/cargo if present or just installed. Run `cd core && cargo test`. Then, if NDK is present, `cd android && ./gradlew assembleDebug`. Then web WASM per README (rustup target wasm32-unknown-unknown; wasm-bindgen-cli 0.2.100; `cd web/wasm && cargo build --release --target wasm32-unknown-unknown` and wasm-bindgen as documented). Fix failures you can fix in this branch. Write results (pass/fail, exact errors, disk/RAM) to /home/yc-user/aether-build/state/STATUS.md and /home/yc-user/aether-build/logs/.
2. Implement Talk gaps in Aether Talk/Android/web using Aether’s Rust core and protocol: durable offline delivery, browser receipts, voice/video/PTT, plus calls, groups, attachments, desktop-class Talk features, bots, on-device AI.
3. Remaining FabriC UX capabilities (from the read-only fabric tree) without restyling Aether’s UI.
4. Wire Cumulus://ID enrollment (no secrets in git; no commercial telemetry).
5. Keep Field/Maps/eidetic on the military path, no commercial market.

## How to work
- Explore the repo and docs/ARCHITECTURE.md first, then execute priority 1 immediately.
- After each meaningful step, update STATUS.md with UTC+3 Europe/Moscow timestamps, commands run, outcomes, and next action.
- Commit locally on feat/aether-full-build with clear messages when a coherent unit of work is complete. No secrets, no target/, no APKs, no large artifacts.
- If a command fails because of missing tools, disk, RAM, or credentials, record the exact error and continue with the next unblocked priority item.
- When you finish a headless turn, leave STATUS.md with a concrete "resume here" section so the next --continue invocation can pick up immediately.
