#!/bin/bash
# NLE-26 bootstrap on Infinitum MIL. Never print secrets. Do not open ports.
set -euo pipefail
umask 077
export HOME="/home/yc-user"
ROOT="/home/yc-user/aether-build"
STAGE="${NLE26_STAGE:-/tmp/mil-nle26-stage}"
PROXY="http://10.131.0.24:8888"
export http_proxy="$PROXY" https_proxy="$PROXY" HTTP_PROXY="$PROXY" HTTPS_PROXY="$PROXY"
export no_proxy="127.0.0.1,localhost,::1,10.0.0.0/8,10.130.0.12,10.131.0.24"
export NO_PROXY="$no_proxy"
export PATH="$HOME/.npm-global/bin:$HOME/.local/node/bin:$HOME/.cargo/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"

ts() { date '+%Y-%m-%d %H:%M:%S Europe/Moscow'; }
echo "NLE26_BOOTSTRAP_START $(ts) host=$(hostname)"

res() {
  echo "---- resources ----"
  awk '/MemTotal:|MemAvailable:|SwapTotal:|SwapFree:/ {print}' /proc/meminfo
  df -hT / /home 2>/dev/null || df -hT /
  df -B1 -P / | awk 'NR==2{printf "disk_free_bytes=%s\n",$4}'
  echo "listen:"
  ss -ltn 2>/dev/null | awk 'NR==1 || /20128|:22 /' || netstat -ltn 2>/dev/null | awk 'NR==1 || /20128|:22 /' || true
}

res

disk_free() { df -B1 -P / | awk 'NR==2{print $4}'; }
mem_avail() { awk '/MemAvailable:/ {print $2}' /proc/meminfo; }

FREE=$(disk_free)
if [ "${FREE:-0}" -lt 3221225472 ]; then
  echo "INSTALL_SKIPPED: disk free $FREE bytes is below 3 GiB"
  res
  exit 20
fi

# OmniRoute must stay loopback-only
echo "---- omniroute ----"
ss -ltnp 2>/dev/null | grep 20128 || netstat -ltn 2>/dev/null | grep 20128 || true
LISTEN_OK=0
if ss -ltn 2>/dev/null | grep -q '127.0.0.1:20128'; then LISTEN_OK=1; fi
if [ "$LISTEN_OK" != 1 ]; then
  echo "ERROR: OmniRoute is not listening on 127.0.0.1:20128 — aborting rather than changing bind"
  exit 21
fi
if ss -ltn 2>/dev/null | grep -E '0.0.0.0:20128|:::20128' | grep -v 127.0.0.1; then
  echo "ERROR: OmniRoute appears bound beyond loopback — aborting, will not revert/change bind here"
  exit 21
fi
HEALTH=$(curl -sS --max-time 5 --noproxy '*' http://127.0.0.1:20128/health || true)
echo "health_body=$HEALTH"
# Chrome wrapper must remain
WRAP="${CLOUDFLARE_PLAYGROUND_CHROME_PATH:-}"
if [ -z "$WRAP" ]; then
  # read from omniroute env / unit if present, do not change
  if [ -f "$HOME/.omniroute/.env" ]; then
    WRAP=$(grep -E '^CLOUDFLARE_PLAYGROUND_CHROME_PATH=' "$HOME/.omniroute/.env" | head -1 | cut -d= -f2- || true)
  fi
fi
echo "chrome_wrapper_set=$([ -n "${WRAP:-}" ] && echo yes || echo no)"
if [ -n "${WRAP:-}" ]; then
  echo "chrome_wrapper_path_present=$([ -e "$WRAP" ] && echo yes || echo missing)"
  # do not print more of the wrapper than existence; path is not a secret
  echo "chrome_wrapper_path=$WRAP"
fi

# mil-http-proxy reachability (CONNECT proxy)
echo "---- mil-http-proxy ----"
if timeout 5 bash -c 'echo >/dev/tcp/10.131.0.24/8888' 2>/dev/null; then
  echo "proxy_tcp=ok"
else
  echo "proxy_tcp=FAILED 10.131.0.24:8888"
fi

mkdir -p "$ROOT"/{bin,briefs,logs,state} "$HOME/.qwen" "$HOME/.npm-global" "$HOME/.local/bin" "$HOME/.config/systemd/user"
cp -a "$STAGE/NLE-26.md" "$ROOT/briefs/NLE-26.md"
cp -a "$STAGE/qwen-env.sh" "$ROOT/bin/qwen-env.sh"
cp -a "$STAGE/qwen-loop.sh" "$ROOT/bin/qwen-loop.sh"
cp -a "$STAGE/aether-qwen-code.service" "$HOME/.config/systemd/user/aether-qwen-code.service"
chmod 700 "$ROOT/bin/qwen-env.sh" "$ROOT/bin/qwen-loop.sh"
# settings: backup existing, write OpenAI/OmniRoute settings without secrets
if [ -f "$HOME/.qwen/settings.json" ]; then
  cp -a "$HOME/.qwen/settings.json" "$HOME/.qwen/settings.json.bak-nle26-$(date +%Y%m%d%H%M%S)"
fi
cp -a "$STAGE/settings.json" "$HOME/.qwen/settings.json"
chmod 600 "$HOME/.qwen/settings.json"

# ---- Node 22 in $HOME if needed (do not alter the system node OmniRoute uses) ----
need_node() {
  local v
  v=$(node -v 2>/dev/null || true)
  echo "node_system_or_path=${v:-missing}"
  if [ -z "$v" ]; then return 0; fi
  # need >= 22
  local major
  major=$(echo "$v" | sed -E 's/^v([0-9]+).*/\1/')
  if [ "${major:-0}" -lt 22 ]; then return 0; fi
  return 1
}
if [ -x "$HOME/.local/node/bin/node" ]; then
  echo "node_home=$($HOME/.local/node/bin/node -v)"
fi
if need_node && [ ! -x "$HOME/.local/node/bin/node" ]; then
  TARBALL=$(ls "$STAGE"/node-*-linux-x64.tar.xz 2>/dev/null | head -1 || true)
  if [ -z "$TARBALL" ]; then
    echo "ERROR: Node >=22 required and no tarball staged"
    ls -la "$STAGE" || true
    exit 22
  fi
  echo "INSTALL_NODE from $(basename "$TARBALL")"
  mkdir -p "$HOME/.local/node"
  tar -xJf "$TARBALL" -C "$HOME/.local" --strip-components=1 --transform='s|^[^/]*|node|' 2>/dev/null || {
    # portable extract: unpack then move
    tmpd=$(mktemp -d)
    tar -xJf "$TARBALL" -C "$tmpd"
    src=$(find "$tmpd" -mindepth 1 -maxdepth 1 -type d | head -1)
    rm -rf "$HOME/.local/node"
    mkdir -p "$HOME/.local"
    mv "$src" "$HOME/.local/node"
    rm -rf "$tmpd"
  }
  echo "node_home=$($HOME/.local/node/bin/node -v)"
  echo "npm_home=$($HOME/.local/node/bin/npm -v)"
fi
# Prefer home node 22 when present
if [ -x "$HOME/.local/node/bin/node" ]; then
  export PATH="$HOME/.local/node/bin:$PATH"
fi
echo "node_using=$(command -v node) $(node -v)"
echo "npm_using=$(command -v npm) $(npm -v)"

# npm prefix in home so we do not write into /usr/local (OmniRoute lives there)
npm config set prefix "$HOME/.npm-global"
mkdir -p "$HOME/.npm-global"

if ! command -v qwen >/dev/null 2>&1; then
  if [ -d "$STAGE/npm-prefix" ]; then
    echo "INSTALL_QWEN from staged npm-prefix"
    mkdir -p "$HOME/.npm-global"
    cp -a "$STAGE/npm-prefix/." "$HOME/.npm-global/"
  fi
  if ! command -v qwen >/dev/null 2>&1; then
    echo "INSTALL_QWEN via npm"
    npm install -g @qwen-code/qwen-code@latest --no-fund --no-audit
  fi
fi
echo "qwen_bin=$(command -v qwen)"
qwen --version 2>/dev/null || qwen -v 2>/dev/null || echo "qwen_version_query_failed"
# do not run interactive auth

# ---- rustup in $HOME if needed ----
if ! command -v rustc >/dev/null 2>&1; then
  echo "INSTALL_RUSTUP"
  if [ -x "$STAGE/rustup-init" ]; then
    "$STAGE/rustup-init" -y --default-toolchain stable --no-modify-path
  else
    curl -fsSL --retry 3 --proto '=https' --tlsv1.2 https://sh.rustup.rs -o /tmp/rustup-init.sh
    sh /tmp/rustup-init.sh -y --default-toolchain stable --no-modify-path
    rm -f /tmp/rustup-init.sh
  fi
  # shellcheck disable=SC1091
  source "$HOME/.cargo/env" 2>/dev/null || export PATH="$HOME/.cargo/bin:$PATH"
fi
echo "rustc=$(command -v rustc || echo missing)"
rustc -vV 2>/dev/null | awk 'NR<=6' || true
cargo --version 2>/dev/null || true

echo "---- android/ndk ----"
if [ -n "${ANDROID_NDK_HOME:-}${ANDROID_NDK_ROOT:-}${ANDROID_HOME:-}${ANDROID_SDK_ROOT:-}" ]; then
  echo "ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-}"
  echo "ANDROID_NDK_ROOT=${ANDROID_NDK_ROOT:-}"
  echo "ANDROID_HOME=${ANDROID_HOME:-}"
  echo "ANDROID_SDK_ROOT=${ANDROID_SDK_ROOT:-}"
else
  echo "NDK_PRESENT=no (will skip assembleDebug)"
fi
ls -d /opt/android-ndk* /home/yc-user/Android/Sdk/ndk/* /usr/local/android-ndk* 2>/dev/null || true
command -v java >/dev/null && java -version 2>&1 | head -1 || echo "java=missing"

# ---- clones ----
clone_or_update() {
  local name="$1" url="$2" min_sha="$3" mode="$4"
  local dest="$ROOT/$name"
  if [ ! -d "$dest/.git" ]; then
    echo "CLONE $name"
    git clone --quiet "$url" "$dest"
  else
    echo "FETCH $name"
    git -C "$dest" fetch --quiet --tags origin || git -C "$dest" fetch --quiet origin || true
  fi
  if [ -n "$min_sha" ]; then
    git -C "$dest" checkout --quiet main 2>/dev/null || git -C "$dest" checkout --quiet origin/main
    git -C "$dest" pull --ff-only --quiet origin main || true
    HEAD=$(git -C "$dest" rev-parse HEAD)
    if ! git -C "$dest" merge-base --is-ancestor "$min_sha" HEAD; then
      echo "ERROR: $name HEAD $HEAD does not contain required $min_sha"
      exit 23
    fi
    echo "$name HEAD=$HEAD (contains $min_sha)"
  else
    echo "$name HEAD=$(git -C "$dest" rev-parse HEAD)"
  fi
  if [ "$mode" = "readonly" ]; then
    git -C "$dest" remote set-url --push origin DISABLED-READONLY || true
  fi
}

clone_or_update aether https://github.com/InfinitumCorp/aether.git 9a54c3c8f5f708779cb6a87ef70679d6efd5d1f4 write
# branch
git -C "$ROOT/aether" checkout --quiet main
if git -C "$ROOT/aether" show-ref --verify --quiet refs/heads/feat/aether-full-build; then
  git -C "$ROOT/aether" checkout --quiet feat/aether-full-build
  echo "BRANCH existing feat/aether-full-build $(git -C "$ROOT/aether" rev-parse --short HEAD)"
else
  git -C "$ROOT/aether" checkout --quiet -b feat/aether-full-build
  echo "BRANCH created feat/aether-full-build from $(git -C "$ROOT/aether" rev-parse HEAD)"
fi
# local git identity for later commits (org, not a personal address)
git -C "$ROOT/aether" config user.name "Infinitum Corporation"
git -C "$ROOT/aether" config user.email "InfinitumCorp@users.noreply.github.com"
echo "AETHER_BRANCH=$(git -C "$ROOT/aether" branch --show-current)"
echo "AETHER_SHA=$(git -C "$ROOT/aether" rev-parse HEAD)"

clone_or_update fabric https://github.com/InfinitumCorp/fabric.git 009f11d14d29152b658604bbb006377078c60609 readonly
# optional read-only, shallow-ok
if [ ! -d "$ROOT/hrvst/.git" ]; then
  git clone --quiet --depth 1 https://github.com/InfinitumCorp/hrvst.git "$ROOT/hrvst" || echo "HRVST_CLONE_SKIPPED"
fi
if [ -d "$ROOT/hrvst/.git" ]; then
  git -C "$ROOT/hrvst" remote set-url --push origin DISABLED-READONLY || true
  echo "HRVST_SHA=$(git -C "$ROOT/hrvst" rev-parse HEAD)"
fi
if [ ! -d "$ROOT/eidetic/.git" ]; then
  git clone --quiet --depth 1 https://github.com/InfinitumCorp/eidetic.git "$ROOT/eidetic" || echo "EIDETIC_CLONE_SKIPPED"
fi
if [ -d "$ROOT/eidetic/.git" ]; then
  git -C "$ROOT/eidetic" remote set-url --push origin DISABLED-READONLY || true
  echo "EIDETIC_SHA=$(git -C "$ROOT/eidetic" rev-parse HEAD)"
fi

res

# ---- smoke: existing OmniRoute key, never printed ----
# shellcheck disable=SC1091
source "$ROOT/bin/qwen-env.sh"
SMOKE_OUT="$ROOT/logs/omniroute-smoke.json"
SMOKE_CODE=$(curl -sS --max-time 60 --noproxy '*' \
  -o "$SMOKE_OUT" -w '%{http_code}' \
  -H "Authorization: Bearer ${OMNIROUTE_API_KEY}" \
  -H 'Content-Type: application/json' \
  -d '{"model":"auto/best-coding","messages":[{"role":"user","content":"Reply with exactly: pong"}],"max_tokens":32}' \
  http://127.0.0.1:20128/v1/chat/completions || true)
python3 - "$SMOKE_OUT" "$SMOKE_CODE" << 'PY'
import json,sys
path, code = sys.argv[1], sys.argv[2]
print(f"SMOKE_HTTP={code}")
try:
    data=json.load(open(path))
except Exception as e:
    print(f"SMOKE_PARSE_ERROR={e}")
    sys.exit(0)
model = data.get("model") or (data.get("headers") or {})
# print sanitized evidence only
choice = ""
try:
    choice = data["choices"][0]["message"]["content"]
except Exception:
    err = data.get("error") or data.get("message")
    print(f"SMOKE_ERROR={err!s}"[:400])
    sys.exit(0)
snip = " ".join((choice or "").split())[:120]
print(f"SMOKE_MODEL={data.get('model')}")
print(f"SMOKE_SNIPPET={snip!s}")
usage = data.get("usage") or {}
if usage:
    print(f"SMOKE_USAGE={usage}")
PY

if [ "${SMOKE_CODE:-}" != "200" ]; then
  echo "SMOKE_FAILED: will not start Qwen loop until OmniRoute chat works"
  res
  exit 24
fi
echo "SMOKE_OK"

# brief qwen binary smoke (version already printed)
# start user service
systemctl --user daemon-reload
# linger if possible so the loop survives logout
loginctl enable-linger "$USER" 2>/dev/null || sudo -n loginctl enable-linger yc-user 2>/dev/null || echo "linger_enable_skipped (may already be on)"
systemctl --user enable aether-qwen-code.service
systemctl --user restart aether-qwen-code.service
sleep 5
systemctl --user is-active aether-qwen-code.service && echo "SERVICE_ACTIVE=yes" || echo "SERVICE_ACTIVE=no"
systemctl --user status aether-qwen-code.service --no-pager -l | head -40
# show early log without secrets
echo "---- qwen-loop.log (sanitized head) ----"
if [ -f "$ROOT/logs/qwen-loop.log" ]; then
  # redact bearer/keys if any slipped
  sed -E 's/[Bb]earer [A-Za-z0-9._\-]+/Bearer ***REDACTED***/g; s/(OMNIROUTE_API_KEY|OPENAI_API_KEY|apiKey|api_key)[=:][[:space:]]*[^[:space:]]+/\1=***REDACTED***/g' "$ROOT/logs/qwen-loop.log" | tail -n 80
else
  echo "log not yet created"
fi
# pids
echo "---- pids ----"
pgrep -af 'qwen-loop|qwen ' | sed -E 's/[Bb]earer [A-Za-z0-9._\-]+/Bearer ***REDACTED***/g' || true
ss -ltn | grep -E '20128|:22 ' || true
echo "LOG_PATH=$ROOT/logs/qwen-loop.log"
echo "STATUS_PATH=$ROOT/state/STATUS.md"
echo "JOURNAL=journalctl --user -u aether-qwen-code -f"
res
echo "NLE26_BOOTSTRAP_DONE $(ts)"
