#!/bin/bash
# No-restart follow-up: wait for the next backed-off Qwen turn and report
# whether CFP 502s cleared and whether source bodies came back.
# Never prints secrets. Does not restart services. Does not open ports.
set +e
umask 077
export TZ=Europe/Moscow
ROOT=/home/yc-user/aether-build
ts() { TZ=Europe/Moscow date '+%Y-%m-%d %H:%M:%S Europe/Moscow'; }
redact() { sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g; s/(OMNIROUTE_API_KEY|OPENAI_API_KEY|STORAGE_ENCRYPTION_KEY|apiKey|api_key|Authorization)[=:][[:space:]]*[^[:space:]]+/\1=***REDACTED***/g'; }
echo "NLE26_CFP_FOLLOWUP $(ts)"

# Turn 6 502'd at 14:52:29 and started a 300s backoff; turn 7 is due ~14:57:29.
echo "---- wait until 15:02 Europe/Moscow for the next backed-off turn ----"
while [ "$(TZ=Europe/Moscow date +%H%M)" -lt 1502 ]; do
  sleep 15
done
echo "WAIT_DONE $(ts)"

echo "---- services (do not restart) ----"
systemctl --user is-active omniroute.service cfp-nonstream-proxy.service aether-qwen-code.service
echo "OMNI_PID=$(systemctl --user show -p MainPID --value omniroute.service)"
echo "QWEN_LOOP_PID=$(systemctl --user show -p MainPID --value aether-qwen-code.service)"
echo "CFP_PROXY_PID=$(systemctl --user show -p MainPID --value cfp-nonstream-proxy.service)"

echo "---- proxy journal since 14:52 ----"
journalctl --user -u cfp-nonstream-proxy.service --since "2026-12-01 14:52:00" --no-pager 2>/dev/null \
  | grep -E 'sse_complete|lifted_tool_calls|lifted_commands|tool_result_|client_closed|compact \{' \
  | redact | tail -n 80

echo "---- loop log since 14:52 ----"
if [ -f "$ROOT/logs/qwen-loop.log" ]; then
  awk '$0 ~ /QWEN_TURN=.*14:5[2-9]|QWEN_TURN=.*15:|TURN_EXIT=.*14:5[2-9]|TURN_EXIT=.*15:|BACKOFF_502.*14:5|BACKOFF_502.*15:/ || p{p=1; print}' "$ROOT/logs/qwen-loop.log" \
    | redact | tail -n 160
fi

echo "---- last-turn excerpt ----"
if [ -f "$ROOT/state/last-turn.txt" ]; then
  redact < "$ROOT/state/last-turn.txt" | tail -n 80
fi

echo "---- sanitized OmniRoute app.log tail (no .env, no sqlite) ----"
if [ -f "$HOME/.omniroute/logs/application/app.log" ]; then
  TZ=Europe/Moscow stat -c 'APPLOG_MTIME=%y bytes=%s' "$HOME/.omniroute/logs/application/app.log"
  # last 80 lines; drop anything that looks like a secret assignment
  tail -n 120 "$HOME/.omniroute/logs/application/app.log" \
    | grep -Evi 'encryption_key|api_key|apikey|password|secret|bearer [A-Za-z0-9]' \
    | tail -n 80
fi

echo "---- git / status ----"
git -C "$ROOT/aether" branch --show-current
git -C "$ROOT/aether" rev-parse HEAD
git -C "$ROOT/aether" status -sb
if [ -f "$ROOT/state/STATUS.md" ]; then
  TZ=Europe/Moscow stat -c 'STATUS_MTIME=%y bytes=%s' "$ROOT/state/STATUS.md"
fi
awk '/MemTotal:|MemAvailable:|SwapFree:/ {print}' /proc/meminfo
df -hT /
ss -ltn | grep -E '20128|20129' || true
echo "NLE26_CFP_FOLLOWUP_DONE $(ts)"
