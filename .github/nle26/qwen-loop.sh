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
  # Action-first. Do not tell the model that reading the brief is the task.
  local status_note last_note
  if [ -f "$STATE_DIR/STATUS.md" ]; then
    status_note=$(sed -n '1,80p' "$STATE_DIR/STATUS.md")
  else
    status_note="STATUS.md is missing. Create it at /home/yc-user/aether-build/state/STATUS.md after you take a real action."
  fi
  if [ -f "$STATE_DIR/last-turn.txt" ]; then
    last_note=$(tail -n 40 "$STATE_DIR/last-turn.txt")
  else
    last_note="(no previous turn output)"
  fi
  cat > "$STATE_DIR/next-prompt.txt" << PROMPT
You are continuing the unattended NLE-26 Aether build on Infinitum MIL.

Do NOT only re-read /home/yc-user/aether-build/briefs/NLE-26.md or STATUS.md. If you have already seen them, skip ahead. A turn that only cats those files and exits is a failure.

Current STATUS.md (may already include cargo test results):
${status_note}

Last turn output (truncated):
${last_note}

Required next action:
- Cargo test already PASSED at 2026-12-01 11:23 Europe/Moscow (97 lib + 5 bin, 1 ignored). Do not re-run cargo test and do not only print mcp_execute_command/mcp_read_file text — tools are executed when emitted.
- If priority-1 cargo test results are already in STATUS.md, do not re-run cargo test unless you just edited Rust and need to verify a fix. Immediately implement Talk gaps in Aether (durable offline delivery, browser receipts, voice/video/PTT) using Aether's Rust core and protocol (Noise XX + ML-KEM-768). Do not replace that with FabriC's ratchet. Keep ÆTHER MIL branding and the existing visual design; do not restyle UIs. Commercial features (ads, \$FAB/Plus/Stripe, commercial HRVST, Twilio PSTN, paid APIs) stay gated off in MIL builds. Skip Android assembleDebug (no NDK/Java; do not download SDKs).
- Do not apt-get, apt, or download Android SDKs or SDKs of any kind. A C toolchain (cc) is provided on the host when the STATUS.md cargo section says so; if cc is still missing, record that blocker in STATUS.md and stop retrying package installs.
- If cargo test is not recorded in STATUS.md, run: cd /home/yc-user/aether-build/aether/core && CARGO_BUILD_JOBS=1 cargo test
- After a concrete action, update /home/yc-user/aether-build/state/STATUS.md with Europe/Moscow timestamps, what you did, results, and the next step. Commit locally on feat/aether-full-build when a coherent unit is complete. No secrets in git. Do not merge to main or merge existing PRs. Do not push unless a credential already exists.
- Use CARGO_BUILD_JOBS=1. Watch disk and RAM. Work nonstop. Do not wait for a human. Do not print secrets.
PROMPT
}

QWEN_BIN="$(command -v qwen || true)"
if [ -z "$QWEN_BIN" ]; then
  echo "ERROR: qwen binary not on PATH=$PATH"
  exit 1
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
  # If the turn only re-read the brief, do not sleep long — but require a
  # stronger prompt next time (already action-first). Slight backoff to
  # avoid a tight empty loop if the model still no-ops.
  if grep -Eiq 'cargo test|Compiling |Wrote |STATUS.md|fn |edit|implement|offline|receipt' "$STATE_DIR/last-turn.raw" \
     && ! grep -Eiq 'only re-read|I will read the brief and then exit' "$STATE_DIR/last-turn.raw"; then
    echo "TURN_HAD_WORK=yes"
  else
    echo "TURN_HAD_WORK=maybe-not; will continue with action-first prompt"
  fi
  sleep 8
done
