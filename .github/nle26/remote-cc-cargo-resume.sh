#!/bin/bash
# Runs on Infinitum MIL. Installs scp'd gcc debs if cc is missing, reruns
# cargo test, writes STATUS.md, always restarts the Qwen loop.
set -uo pipefail
export PATH="$HOME/.npm-global/bin:$HOME/.local/node/bin:$HOME/.cargo/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
ROOT=/home/yc-user/aether-build
ts() { TZ=Europe/Moscow date '+%Y-%m-%d %H:%M:%S Europe/Moscow'; }
echo "REMOTE_START $(ts)"
umask 077
mkdir -p "$ROOT/bin" "$ROOT/state" "$ROOT/logs"

# Always try to leave the loop running, even if cargo or dpkg fails.
resume_loop() {
  echo "RESUME_LOOP $(ts)"
  systemctl --user daemon-reload || true
  systemctl --user reset-failed aether-qwen-code.service 2>/dev/null || true
  systemctl --user restart cfp-nonstream-proxy.service || true
  systemctl --user restart aether-qwen-code.service || true
  sleep 4
  echo "SERVICE_STARTED=$(systemctl --user is-active aether-qwen-code.service || true)"
  echo "PROXY_ACTIVE=$(systemctl --user is-active cfp-nonstream-proxy.service || true)"
}
trap resume_loop EXIT

echo "---- stop qwen for install + cargo test ----"
systemctl --user stop aether-qwen-code.service || true
sleep 2
echo "SERVICE_STOPPED=$(systemctl --user is-active aether-qwen-code.service || true)"

if [ -f /tmp/mil-nle26-stage/cfp-nonstream-proxy.py ]; then
  python3 -m py_compile /tmp/mil-nle26-stage/cfp-nonstream-proxy.py
  python3 /tmp/mil-nle26-stage/cfp-nonstream-proxy.py --selftest
  cp -a /tmp/mil-nle26-stage/cfp-nonstream-proxy.py "$ROOT/bin/cfp-nonstream-proxy.py"
  chmod 755 "$ROOT/bin/cfp-nonstream-proxy.py"
fi
if [ -f /tmp/mil-nle26-stage/qwen-loop.sh ]; then
  bash -n /tmp/mil-nle26-stage/qwen-loop.sh
  cp -a /tmp/mil-nle26-stage/qwen-loop.sh "$ROOT/bin/qwen-loop.sh"
  chmod 700 "$ROOT/bin/qwen-loop.sh"
fi
systemctl --user restart cfp-nonstream-proxy.service || true
sleep 1

echo "CC_PATH_BEFORE=$(command -v cc || true)"
echo "SUDO_N=$(sudo -n true 2>/dev/null && echo yes || echo no)"
if ! command -v cc >/dev/null 2>&1; then
  echo "DEB_COUNT=$(ls /tmp/mil-cc-debs/*.deb 2>/dev/null | wc -l)"
  if ls /tmp/mil-cc-debs/*.deb >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    set +e
    sudo -n dpkg -i /tmp/mil-cc-debs/*.deb
    dpkg_rc=$?
    sudo -n dpkg --configure -a
    set -e
    echo "DPKG_RC=$dpkg_rc"
  else
    echo "DPKG_SKIPPED"
  fi
fi
echo "CC_PATH=$(command -v cc || true)"
echo "GCC_PATH=$(command -v gcc || true)"
echo "LD_PATH=$(command -v ld || true)"
if command -v cc >/dev/null 2>&1; then
  echo "CC_STATUS=present"
  cc -v 2>&1 | tail -n 2
else
  echo "CC_STATUS=missing"
fi

# cargo test if we have a linker
# shellcheck disable=SC1091
source "$ROOT/bin/qwen-env.sh" || true
export CARGO_BUILD_JOBS=1
export CARGO_TERM_COLOR=never
export CARGO_INCREMENTAL=0
CARGO_LOG="$ROOT/logs/cargo-test-core.log"
echo "CARGO_TEST_START $(ts)"
set +e
if command -v cc >/dev/null 2>&1; then
  ( cd "$ROOT/aether/core" && timeout 28m cargo test ) >"$CARGO_LOG" 2>&1
  cargo_rc=$?
else
  echo "cc still missing; not starting a doomed cargo test" | tee "$CARGO_LOG"
  cargo_rc=127
fi
set -e
echo "CARGO_TEST_EXIT=$cargo_rc $(ts)"
echo "---- cargo test tail ----"
tail -n 80 "$CARGO_LOG"
awk '/MemAvailable:|SwapFree:/ {print}' /proc/meminfo
df -hT /
if [ "$cargo_rc" -eq 0 ]; then cargo_result="PASS"
elif [ "$cargo_rc" -eq 124 ]; then cargo_result="TIMEOUT after 28m"
elif [ "$cargo_rc" -eq 127 ]; then cargo_result="BLOCKED no cc"
else cargo_result="FAIL exit $cargo_rc"
fi
echo "CARGO_RESULT=$cargo_result"
SHA=$(git -C "$ROOT/aether" rev-parse HEAD)
BRANCH=$(git -C "$ROOT/aether" branch --show-current)
NOW=$(ts)
CC_LINE=$(command -v cc || echo missing)
python3 - "$CARGO_LOG" "$NOW" "$cargo_result" "$SHA" "$BRANCH" "$CC_LINE" << 'PY'
from pathlib import Path
import sys, textwrap
log, now, result, sha, branch, cc = sys.argv[1:7]
tail = Path(log).read_text(errors="replace").splitlines()[-50:]
body = f"""# NLE-26 STATUS

Updated: {now}

- Host: Infinitum MIL (guest hostname may be infinitum-odin)
- Branch: {branch} at {sha}
- Working tree at this stamp: local feat/aether-full-build (no push expected)
- Model path: Qwen Code 0.29.1 -> loopback non-stream proxy 127.0.0.1:20129 -> OmniRoute 127.0.0.1:20128 -> cfp/moonshotai/kimi-k2.6 (free). Chrome wrapper unchanged. Ports 22 and 20128 were not opened.
- C toolchain: {cc}

## Priority 1: cargo test (core)

Earlier attempt at 2026-12-01 10:59:25 Europe/Moscow failed with: linker `cc` not found (exit 101).
MIL has no direct HTTP to Ubuntu mirrors; gcc/g++/binutils/make debs were copied from russia-web and installed with dpkg when sudo allowed it. Android SDKs were not downloaded.

Command: `cd /home/yc-user/aether-build/aether/core && CARGO_BUILD_JOBS=1 timeout 28m cargo test`
Re-run around: {now}
Result: {result}
Full log: /home/yc-user/aether-build/logs/cargo-test-core.log

```
""" + "\n".join(tail) + """
```

Android assembleDebug: SKIPPED (no NDK/Java; do not download SDKs).
Web WASM: not run yet.

## Next required action (for Qwen Code)

Do not only re-read NLE-26.md or this STATUS.md. Do not apt-get or download SDKs.
If cargo test passed, implement Talk gaps (durable offline delivery, browser receipts, voice/video/PTT) in Aether using the Rust core and Noise XX + ML-KEM-768. Do not use FabriC's ratchet, do not restyle the UI, keep commercial features gated off in MIL builds.
If cargo test failed and cc is present, diagnose and fix test failures on this branch if RAM/disk allow, then re-run `CARGO_BUILD_JOBS=1 cargo test` in core/.
If cc is still missing, record the blocker and stop retrying package installs.
Update this file after each concrete action. Commit locally on feat/aether-full-build when a coherent unit is complete. No secrets in git. Do not merge PRs or push to main.
"""
Path("/home/yc-user/aether-build/state/STATUS.md").write_text(textwrap.dedent(body).lstrip() + "\n")
print("STATUS_BYTES", Path("/home/yc-user/aether-build/state/STATUS.md").stat().st_size)
PY
echo "---- STATUS.md head ----"
sed -n '1,40p' "$ROOT/state/STATUS.md"
rm -f "$ROOT/state/session-started" "$ROOT/state/first-turn-done" "$ROOT/state/last-turn.txt" "$ROOT/state/last-turn.raw"

# trap will also resume; call once now so we can wait and observe a turn
trap - EXIT
resume_loop
echo "---- wait 150s for a turn that executes a command ----"
sleep 150
echo "---- service ----"
systemctl --user status aether-qwen-code.service --no-pager -l | head -20
pgrep -af 'qwen-loop|qwen |cargo |rustc |cc |gcc ' | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' | cut -c1-300 || true
echo "---- proxy journal (lifted tool calls) ----"
journalctl --user -u cfp-nonstream-proxy.service -n 50 --no-pager | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' | tail -n 50
echo "---- new log tail ----"
sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' "$ROOT/logs/qwen-loop.log" | tail -n 100
echo "---- last-turn excerpt ----"
if [ -f "$ROOT/state/last-turn.txt" ]; then sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' "$ROOT/state/last-turn.txt" | tail -n 50; else echo "last-turn.txt not yet"; fi
echo "---- git ----"
git -C "$ROOT/aether" status -sb
git -C "$ROOT/aether" log --oneline -3
awk '/MemAvailable:|SwapFree:/ {print}' /proc/meminfo
df -hT /
ss -ltn | grep -E '20128|20129' || true
echo "REMOTE_DONE $(ts)"
