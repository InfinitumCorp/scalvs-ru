#!/bin/bash
set -uo pipefail
# Restartable unattended Qwen Code loop for NLE-26. Never prints secrets.
umask 077
ROOT="/home/yc-user/aether-build"
LOG_DIR="$ROOT/logs"
STATE_DIR="$ROOT/state"
mkdir -p "$LOG_DIR" "$STATE_DIR"
# shellcheck disable=SC1091
source "$ROOT/bin/qwen-env.sh" || exit 1

cd "$ROOT/aether" || exit 1

exec >>"$LOG_DIR/qwen-loop.log" 2>&1

ts() { date '+%Y-%m-%d %H:%M:%S Europe/Moscow'; }

rotate_if_huge() {
  local f="$1"
  if [ -f "$f" ]; then
    local bytes
    bytes=$(wc -c < "$f" 2>/dev/null || echo 0)
    if [ "${bytes:-0}" -gt 52428800 ]; then
      mv -f "$f" "$f.$(date +%Y%m%d%H%M%S).old" || true
    fi
  fi
}

resource_gate() {
  local avail_kb avail_bytes
  avail_kb=$(awk '/MemAvailable:/ {print $2}' /proc/meminfo)
  avail_bytes=$(df -B1 -P / | awk 'NR==2{print $4}')
  echo "RESOURCE mem_available_kb=${avail_kb} disk_free_bytes=${avail_bytes} ($(df -h / | awk 'NR==2{print $4}'))"
  if [ "${avail_bytes:-0}" -lt 2147483648 ]; then
    echo "BLOCKED: disk free below 2 GiB; not starting another Qwen/cargo turn"
    echo "disk-low $(ts)" >> "$STATE_DIR/blocks.txt"
    return 1
  fi
  if [ "${avail_kb:-0}" -lt 256000 ]; then
    echo "BLOCKED: MemAvailable below 256 MiB; waiting"
    echo "mem-low $(ts)" >> "$STATE_DIR/blocks.txt"
    return 1
  fi
  return 0
}

omni_ok() {
  curl -fsS --max-time 5 --noproxy '*' http://127.0.0.1:20128/health >/dev/null 2>&1 \
    || curl -fsS --max-time 5 --noproxy '*' http://127.0.0.1:20129/v1/models -o /dev/null -w '' -H 'Authorization: Bearer invalid' >/dev/null 2>&1
  # /health is preferred; if it exists we're good. models with a dummy bearer may 401 which still means the server is up.
  local code
  code=$(curl -sS --max-time 5 --noproxy '*' -o /dev/null -w '%{http_code}' http://127.0.0.1:20128/health || true)
  if [ "$code" = "200" ]; then return 0; fi
  code=$(curl -sS --max-time 5 --noproxy '*' -o /dev/null -w '%{http_code}' http://127.0.0.1:20129/v1/models -H "Authorization: Bearer ${OMNIROUTE_API_KEY}" || true)
  if [ "$code" = "200" ]; then return 0; fi
  echo "OmniRoute health check failed (http=$code)"
  return 1
}

QWEN_BIN="$(command -v qwen || true)"
if [ -z "$QWEN_BIN" ]; then
  echo "ERROR: qwen binary not on PATH=$PATH"
  exit 1
fi

INCLUDE_DIRS=()
for d in "$ROOT/fabric" "$ROOT/hrvst" "$ROOT/eidetic"; do
  if [ -d "$d" ]; then
    INCLUDE_DIRS+=("$d")
  fi
done
INCLUDE_ARG=()
if [ ${#INCLUDE_DIRS[@]} -gt 0 ]; then
  IFS=','
  INCLUDE_ARG=(--include-directories "${INCLUDE_DIRS[*]}")
  unset IFS
fi

turn=0
while true; do
  turn=$((turn + 1))
  rotate_if_huge "$LOG_DIR/qwen-loop.log"
  echo "======== QWEN_TURN=$turn start $(ts) ========"
  if ! resource_gate; then
    sleep 120
    continue
  fi
  if ! omni_ok; then
    echo "WAITING for OmniRoute on 127.0.0.1:20128"
    sleep 30
    continue
  fi

  FLAG="$STATE_DIR/first-turn-done"
  if [ ! -f "$FLAG" ]; then
    echo "FIRST_TURN using full NLE-26 brief"
    "$QWEN_BIN" \
      --auth-type openai \
      --openai-base-url "http://127.0.0.1:20129/v1" \
      --model cfp/moonshotai/kimi-k2.6 \
      --approval-mode yolo \
      "${INCLUDE_ARG[@]}" \
      --prompt "Read /home/yc-user/aether-build/briefs/NLE-26.md and /home/yc-user/aether-build/state/STATUS.md if it exists, then execute that brief. Start with priority 1: cd /home/yc-user/aether-build/aether/core && cargo test (CARGO_BUILD_JOBS=1). Do not wait for a human. Do not print secrets. Update STATUS.md with Europe/Moscow timestamps."
    rc=$?
    echo "FIRST_TURN_EXIT=$rc $(ts)"
    if [ $rc -eq 0 ] || [ $rc -eq 53 ] || [ $rc -eq 55 ]; then
      date -Iseconds > "$FLAG"
    fi
  else
    echo "CONTINUE_TURN=$turn"
    "$QWEN_BIN" \
      --auth-type openai \
      --openai-base-url "http://127.0.0.1:20129/v1" \
      --model cfp/moonshotai/kimi-k2.6 \
      --approval-mode yolo \
      --continue \
      "${INCLUDE_ARG[@]}" \
      --prompt "Continue NLE-26 from /home/yc-user/aether-build/briefs/NLE-26.md and /home/yc-user/aether-build/state/STATUS.md. Resume the next unblocked priority item. Do not wait for a human. Do not print secrets. Update STATUS.md with Europe/Moscow timestamps when you start and when you finish this turn. If priority 1 tests are not done, do those first."
    rc=$?
    echo "CONTINUE_TURN_EXIT=$rc $(ts)"
  fi
  # Brief pause between turns; keep running nonstop.
  sleep 8
done
