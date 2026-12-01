#!/bin/bash
set -uo pipefail
# Restartable unattended Qwen Code loop for NLE-26. Never prints secrets.
# Uses official --continue plus an action-first prompt so a turn cannot
# end after only re-reading the brief.
umask 077
ROOT="/home/yc-user/aether-build"
LOG_DIR="$ROOT/logs"
STATE_DIR="$ROOT/state"
mkdir -p "$LOG_DIR" "$STATE_DIR"
# shellcheck disable=SC1091
source "$ROOT/bin/qwen-env.sh" || exit 1

cd "$ROOT/aether" || exit 1

exec >>"$LOG_DIR/qwen-loop.log" 2>&1

ts() { TZ=Europe/Moscow date '+%Y-%m-%d %H:%M:%S Europe/Moscow'; }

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
  local code
  code=$(curl -sS --max-time 5 --noproxy '*' -o /dev/null -w '%{http_code}' http://127.0.0.1:20129/v1/models -H "Authorization: Bearer ${OMNIROUTE_API_KEY}" || true)
  if [ "$code" = "200" ]; then return 0; fi
  echo "OmniRoute/proxy health check failed (http=$code)"
  return 1
}

write_next_prompt() {
  # Action-first and short: the long STATUS/cargo dump was crowding the
  # 5500-char CFP cap so the model only restated a plan and exited.
  local status_note last_note
  if [ -f "$STATE_DIR/STATUS.md" ]; then
    status_note=$(awk 'BEGIN{n=0} /^```/{n++; if(n==1){print "[cargo test log omitted; already PASS]"; exit}} {print}' "$STATE_DIR/STATUS.md" | sed -n '1,20p')
  else
    status_note="STATUS.md is missing. Create it after a real action."
  fi
  if [ -f "$STATE_DIR/last-turn.txt" ]; then
    last_note=$(tail -n 16 "$STATE_DIR/last-turn.txt")
  else
    last_note="(no previous turn output)"
  fi
  if [ -f "$STATE_DIR/core-sources-read" ]; then
    cat > "$STATE_DIR/next-prompt.txt" << PROMPT
Continue the Aether build. The core sources aether/core/src/lib.rs, session.rs, and outbox.rs have already been reviewed: lib.rs defines ChatMessage (id, from, to, body, timestamp, kind, file, image, key; 4096-byte body cap); session.rs has Noise XX v1 and hybrid XXpsk3 with ML-KEM-768, plus send_message/recv_message; outbox.rs is a plaintext FIFO with MAX_QUEUED=100. Implement Talk gaps (durable offline delivery, browser receipts, voice/video/PTT) in that existing Rust core (Noise XX + ML-KEM-768). Cargo tests already passed; do not re-run them. Keep the current visual design. Commercial features stay gated off. Then update /home/yc-user/aether-build/state/STATUS.md.

Last turn (truncated):
${last_note}
PROMPT
    return
  fi
  if [ -f "$STATE_DIR/need-tool-retry" ]; then
    cat > "$STATE_DIR/next-prompt.txt" << 'PROMPT'
Continue the Aether build. Please review these project sources in order: aether/core/src/lib.rs, aether/core/src/session.rs, and aether/core/src/outbox.rs. Then implement Talk gaps (durable offline delivery, browser receipts, voice/video/PTT) in the existing Rust core (Noise XX + ML-KEM-768). Cargo tests already passed; do not re-run them. Keep the current visual design. Then update /home/yc-user/aether-build/state/STATUS.md.
PROMPT
    return
  fi
  cat > "$STATE_DIR/next-prompt.txt" << PROMPT
Continue the Aether build. Please review these project sources in order: aether/core/src/lib.rs, aether/core/src/session.rs, and aether/core/src/outbox.rs. Then implement Talk gaps (durable offline delivery, browser receipts, voice/video/PTT) in the existing Rust core (Noise XX + ML-KEM-768). Cargo tests already PASSED at 2026-12-01 11:23 Europe/Moscow (97 lib + 5 bin, 1 ignored); do not re-run them. Do not apt-get or download SDKs. Do not use FabriC's ratchet or restyle UIs. Commercial features stay gated off. Then update /home/yc-user/aether-build/state/STATUS.md.

STATUS (abbreviated):
${status_note}

Last turn (truncated):
${last_note}
PROMPT
}

QWEN_BIN="$(command -v qwen || true)"
if [ -z "$QWEN_BIN" ]; then
  echo "ERROR: qwen binary not on PATH=$PATH"
  exit 1
fi

turn=0
fail_streak=0
while true; do
  turn=$((turn + 1))
  rotate_if_huge "$LOG_DIR/qwen-loop.log"
  echo "======== QWEN_TURN=$turn start $(ts) ========"
  if ! resource_gate; then
    sleep 120
    continue
  fi
  if ! omni_ok; then
    echo "WAITING for OmniRoute proxy on 127.0.0.1:20129"
    sleep 30
    continue
  fi

  write_next_prompt
  # Save a copy of this turn's raw output for the next prompt.
  : > "$STATE_DIR/last-turn.raw"
  args=(
    --auth-type openai
    --openai-base-url "http://127.0.0.1:20129/v1"
    --model cfp/moonshotai/kimi-k2.6
    --approval-mode yolo
    --max-session-turns 40
    --max-tool-calls 80
    --max-wall-time 20m
    --prompt "$(cat "$STATE_DIR/next-prompt.txt")"
  )
  FLAG="$STATE_DIR/session-started"
  if [ -f "$FLAG" ]; then
    echo "CONTINUE_TURN=$turn (official --continue, action-first prompt)"
    args=(--continue "${args[@]}")
  else
    echo "FIRST_TURN action-first prompt (STATUS.md should already exist)"
  fi

  set +e
  "$QWEN_BIN" "${args[@]}" 2>&1 | tee "$STATE_DIR/last-turn.raw"
  rc=${PIPESTATUS[0]}
  set -u
  # Keep a short excerpt for the next iteration (no secrets expected).
  tail -n 60 "$STATE_DIR/last-turn.raw" > "$STATE_DIR/last-turn.txt" || true
  echo "TURN_EXIT=$rc $(ts)"
  if [ "$rc" -eq 0 ] || [ "$rc" -eq 53 ] || [ "$rc" -eq 55 ]; then
    date -Iseconds > "$FLAG"
  fi
  # A prose plan ("I'll implement / explore / read") is not work. Require
  # evidence of a tool call or returned source before clearing the retry flag.
  if grep -Eiq 'Command: cat |pub fn |pub mod |use crate::|struct |impl |Wrote |tool_result|cat /home/yc-user/aether-build/aether/core/src/' "$STATE_DIR/last-turn.raw" \
     || grep -Eq 'mcp_read_file parameters:|```(bash|sh|shell)|\[tool arguments=' "$STATE_DIR/last-turn.raw" \
     || grep -Eiq 'Reviewed:.*(session\.rs|outbox\.rs|lib\.rs)' "$STATE_DIR/last-turn.raw"; then
    echo "TURN_HAD_WORK=yes"
    rm -f "$STATE_DIR/need-tool-retry"
  elif [ -f "$STATE_DIR/core-sources-read" ]; then
    # File bodies already came back via official tools; a prose-only Qwen stdout
    # is not a reason to re-issue the review prompt.
    echo "TURN_HAD_WORK=sources-already-read; keep implement prompt"
    rm -f "$STATE_DIR/need-tool-retry"
  else
    echo "TURN_HAD_WORK=maybe-not; prose-only or no tool evidence; review prompt next turn"
    touch "$STATE_DIR/need-tool-retry"
  fi
  # Do not hammer CFP every ~8s on 502; a tight retry loop can keep a circuit open.
  if grep -Eiq 'upstream status 502|upstream_502|API Error: upstream' "$STATE_DIR/last-turn.raw"; then
    fail_streak=$((fail_streak + 1))
    backoff=$((30 * 2 ** (fail_streak - 1)))
    if [ "$backoff" -gt 300 ]; then
      backoff=300
    fi
    echo "BACKOFF_502 streak=$fail_streak sleep=${backoff}s $(ts)"
    sleep "$backoff"
  else
    if [ "${rc:-1}" -eq 0 ]; then
      fail_streak=0
    fi
    sleep 8
  fi
done
