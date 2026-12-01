#!/bin/bash
# Source only. Never print secret values.
umask 077
export HOME="${HOME:-/home/yc-user}"
export PATH="$HOME/.npm-global/bin:$HOME/.local/node/bin:$HOME/.cargo/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
export OPENAI_BASE_URL="http://127.0.0.1:20129/v1"
export OPENAI_MODEL="cfp/moonshotai/kimi-k2.6"
export http_proxy="http://10.131.0.24:8888"
export https_proxy="http://10.131.0.24:8888"
export HTTP_PROXY="$http_proxy"
export HTTPS_PROXY="$https_proxy"
export no_proxy="127.0.0.1,localhost,::1,10.0.0.0/8,10.130.0.12,10.131.0.24"
export NO_PROXY="$no_proxy"
export CARGO_BUILD_JOBS=1
export CARGO_TERM_COLOR=never
export RUST_BACKTRACE=1
export QWEN_CODE_SUPPRESS_YOLO_WARNING=1
# Disable auto-update / paid-cloud defaults
export CI=true

KEY_FILE="$HOME/.infinitum-secrets/OMNIROUTE_API_KEY"
if [ ! -r "$KEY_FILE" ]; then
  echo "ERROR: OmniRoute key file missing" >&2
  return 1 2>/dev/null || exit 1
fi
# Raw key file (not KEY=value). Do not echo.
OMNIROUTE_API_KEY="$(tr -d '\n\r' < "$KEY_FILE")"
if [ -z "$OMNIROUTE_API_KEY" ]; then
  echo "ERROR: OmniRoute key file empty" >&2
  return 1 2>/dev/null || exit 1
fi
export OMNIROUTE_API_KEY
export OPENAI_API_KEY="$OMNIROUTE_API_KEY"
unset KEY_FILE
