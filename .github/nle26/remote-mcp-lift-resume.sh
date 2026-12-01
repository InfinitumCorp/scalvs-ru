#!/bin/bash
# Deploy mcp_* lifter on Infinitum MIL. Syntax-check first. Restart loop
# only after the fix verifies. Never leave the service stopped. No secrets.
set -euo pipefail
export PATH="$HOME/.npm-global/bin:$HOME/.local/node/bin:$HOME/.cargo/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
ROOT=/home/yc-user/aether-build
ts() { TZ=Europe/Moscow date '+%Y-%m-%d %H:%M:%S Europe/Moscow'; }
echo "REMOTE_START $(ts)"
umask 077
STAGE=/tmp/mil-nle26-stage
LOG="$ROOT/logs/qwen-loop.log"

echo "---- pre-fix service (do not restart yet) ----"
echo "SERVICE_BEFORE=$(systemctl --user is-active aether-qwen-code.service || true)"
echo "MAIN_PID_BEFORE=$(systemctl --user show -p MainPID --value aether-qwen-code.service)"
echo "PROXY_BEFORE=$(systemctl --user is-active cfp-nonstream-proxy.service || true)"
echo "---- pre-fix log pattern (sanitized) ----"
if [ -f "$LOG" ]; then
  echo "prior_turn_exits=$(grep -cE 'TURN_EXIT=' "$LOG" || true)"
  grep -E 'QWEN_TURN=|TURN_EXIT=|TURN_HAD_WORK=|mcp_execute_command|mcp_read_file|Executing' "$LOG" | tail -n 50 \
    | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' || true
fi

echo "---- pre-restart 502/health inspect (body discarded; no secrets) ----"
curl -sS --max-time 8 --noproxy '*' -o /dev/null -w "proxy_models_http=%{http_code}\n" http://127.0.0.1:20129/v1/models || echo "proxy_models_http=fail"
curl -sS --max-time 8 --noproxy '*' -o /dev/null -w "omni_health_http=%{http_code}\n" http://127.0.0.1:20128/health || echo "omni_health_http=fail"
echo "---- recent proxy 502/circuit lines ----"
journalctl --user -u cfp-nonstream-proxy.service --since "20 minutes ago" --no-pager 2>/dev/null \
  | grep -E 'sse_complete|upstream_502|client_closed|cooling|circuit' | tail -n 40 \
  | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' || true
echo "---- recent omniroute error/502 lines ----"
journalctl --user -u omniroute.service --since "20 minutes ago" --no-pager 2>/dev/null \
  | grep -Ei '502|circuit|cooling|error|kimi|all_targets' | tail -n 40 \
  | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' || true

echo "---- syntax-check and selftest BEFORE any restart ----"
python3 -m py_compile "$STAGE/cfp-nonstream-proxy.py"
python3 "$STAGE/cfp-nonstream-proxy.py" --selftest
bash -n "$STAGE/qwen-loop.sh"
if [ -f "$STAGE/settings.json" ]; then
  python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$STAGE/settings.json"
fi
echo "SYNTAX_AND_SELFTEST_OK $(ts)"

cp -a "$STAGE/cfp-nonstream-proxy.py" "$ROOT/bin/cfp-nonstream-proxy.py"
chmod 755 "$ROOT/bin/cfp-nonstream-proxy.py"
cp -a "$STAGE/qwen-loop.sh" "$ROOT/bin/qwen-loop.sh"
chmod 700 "$ROOT/bin/qwen-loop.sh"
# Official Qwen model pin (envKey only; do not print the file).
if [ -f "$STAGE/settings.json" ]; then
  mkdir -p "$HOME/.qwen"
  install -m 600 "$STAGE/settings.json" "$HOME/.qwen/settings.json"
  python3 -c 'import json; print("QWEN_MODEL="+json.load(open("/home/yc-user/.qwen/settings.json"))["model"]["name"])'
fi

# Fresh session so we do not continue the cargo-test mcp_execute_command groove.
# Official --continue remains for later turns in the new loop script.
rm -f "$ROOT/state/session-started" "$ROOT/state/first-turn-done" "$ROOT/state/last-turn.txt" "$ROOT/state/last-turn.raw" "$ROOT/state/need-tool-retry"
# Bodies for lib.rs, session.rs, and outbox.rs already returned at 15:36:54 Europe/Moscow.
# Seed the implement-focused prompt so the loop does not re-review those files.
TZ=Europe/Moscow date '+%Y-%m-%d %H:%M:%S Europe/Moscow' > "$ROOT/state/core-sources-read"

# Reload proxy first (lifter lives here; bind/OmniRoute/Chrome unchanged), then the loop.
# If restart fails, try again so we do not leave the loop stopped.
restart_ok=0
systemctl --user restart cfp-nonstream-proxy.service || true
sleep 1
echo "PROXY_AFTER_RESTART=$(systemctl --user is-active cfp-nonstream-proxy.service || true)"
systemctl --user restart aether-qwen-code.service || true
sleep 3
if systemctl --user is-active --quiet aether-qwen-code.service; then
  restart_ok=1
else
  echo "LOOP_RESTART_FAILED_RETRY $(ts)"
  systemctl --user reset-failed aether-qwen-code.service 2>/dev/null || true
  systemctl --user start aether-qwen-code.service || true
  sleep 3
  if systemctl --user is-active --quiet aether-qwen-code.service; then
    restart_ok=1
  fi
fi
echo "SERVICE_AFTER=$(systemctl --user is-active aether-qwen-code.service || true)"
echo "MAIN_PID_AFTER=$(systemctl --user show -p MainPID --value aether-qwen-code.service)"
echo "RESTART_OK=$restart_ok"
ss -ltn | grep -E '20128|20129' || true

echo "---- wait up to 10m for sse_complete ok (502 backoff may pause the loop) ----"
since_ts=$(date '+%Y-%m-%d %H:%M:%S')
echo "WAIT_SINCE=$since_ts"
ok_seen=0
deadline=$((SECONDS + 600))
while [ "$SECONDS" -lt "$deadline" ]; do
  if journalctl --user -u cfp-nonstream-proxy.service --since "$since_ts" --no-pager 2>/dev/null \
       | grep -q 'sse_complete ok'; then
    ok_seen=1
    echo "SSE_COMPLETE_OK_SEEN=1 $(ts)"
    # Give the official client a little time to execute a lifted cat and log the result.
    sleep 45
    break
  fi
  sleep 15
done
echo "SSE_COMPLETE_OK_SEEN=$ok_seen $(ts)"

echo "---- post-fix service ----"
systemctl --user is-active aether-qwen-code.service cfp-nonstream-proxy.service || true
echo "MAIN_PID_NOW=$(systemctl --user show -p MainPID --value aether-qwen-code.service)"
systemctl --user status aether-qwen-code.service --no-pager -l | head -18 || true
pgrep -af 'qwen-loop|qwen |cargo |rustc ' | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' | cut -c1-300 || true

echo "---- proxy journal (look for lifted_tool_calls after restart) ----"
journalctl --user -u cfp-nonstream-proxy.service --since "3 minutes ago" --no-pager \
  | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' | tail -n 60 || true

echo "---- new loop log tail ----"
sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' "$LOG" | tail -n 120

echo "---- last-turn excerpt ----"
if [ -f "$ROOT/state/last-turn.txt" ]; then
  sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' "$ROOT/state/last-turn.txt" | tail -n 80
else
  echo "last-turn.txt not yet"
fi

echo "---- STATUS.md head / mtime ----"
if [ -f "$ROOT/state/STATUS.md" ]; then
  TZ=Europe/Moscow stat -c 'STATUS_MTIME=%y' "$ROOT/state/STATUS.md"
  wc -c "$ROOT/state/STATUS.md"
  sed -n '1,40p' "$ROOT/state/STATUS.md"
fi

echo "---- git ----"
git -C "$ROOT/aether" branch --show-current
git -C "$ROOT/aether" rev-parse HEAD
git -C "$ROOT/aether" status -sb
git -C "$ROOT/aether" log --oneline -3

echo "---- source-body evidence (sanitized; no secrets; last-turn only) ----"
EVID_FILES=()
[ -f "$ROOT/state/last-turn.raw" ] && EVID_FILES+=("$ROOT/state/last-turn.raw")
[ -f "$ROOT/state/last-turn.txt" ] && EVID_FILES+=("$ROOT/state/last-turn.txt")
if [ ${#EVID_FILES[@]} -gt 0 ]; then
  if grep -Eaq 'pub |fn |use crate|struct |impl |mod ' "${EVID_FILES[@]}"; then
    echo "SOURCE_BODY_TOKENS=1"
    grep -Ea -m 8 -n 'pub |fn |use crate|struct |impl |mod |tool_result' "${EVID_FILES[@]}" \
      | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' \
      | cut -c1-220
  else
    echo "SOURCE_BODY_TOKENS=0"
  fi
else
  echo "SOURCE_BODY_TOKENS=no_files"
fi
journalctl --user -u cfp-nonstream-proxy.service --since "$since_ts" --no-pager 2>/dev/null \
  | grep -E 'sse_complete|lifted_tool|tool_result|upstream_502|Blocked|in_chars|compact' \
  | sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g' \
  | tail -n 40 || true

awk '/MemTotal:|MemAvailable:|SwapFree:/ {print}' /proc/meminfo
df -hT /
ss -ltn | grep -E '20128|20129' || true
echo "REMOTE_DONE $(ts)"
