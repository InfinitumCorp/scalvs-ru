#!/bin/bash
# Diagnose and, if the failure is local, recover the free CFP path on MIL.
# Never prints secrets. Does not open ports. Leaves qwen-loop running with 502 backoff.
set +e
umask 077
export TZ=Europe/Moscow
export PATH="$HOME/.npm-global/bin:$HOME/.local/node/bin:$HOME/.cargo/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
ROOT=/home/yc-user/aether-build
ts() { TZ=Europe/Moscow date '+%Y-%m-%d %H:%M:%S Europe/Moscow'; }
redact() { sed -E 's/[Bb]earer [A-Za-z0-9._-]+/Bearer ***REDACTED***/g; s/(OMNIROUTE_API_KEY|OPENAI_API_KEY|apiKey|api_key|Authorization)[=:][[:space:]]*[^[:space:]]+/\1=***REDACTED***/g'; }
echo "NLE26_CFP_DIAGNOSE $(ts) host=$(hostname)"

echo "---- listeners (do not open 22 or 20128) ----"
ss -ltn | grep -E '20128|20129|:22 |8888' || true

echo "---- resources ----"
awk '/MemTotal:|MemAvailable:|SwapTotal:|SwapFree:/ {print}' /proc/meminfo
df -hT /
df -hT /dev/shm 2>/dev/null || true

echo "---- mil-http-proxy egress from MIL ----"
if timeout 5 bash -c 'echo >/dev/tcp/10.131.0.24/8888' 2>/dev/null; then
  echo "proxy_tcp=ok"
  # body discarded; just codes. Use the egress proxy to reach a public endpoint.
  curl -sS --max-time 15 -o /dev/null -w "egress_example_http=%{http_code} time=%{time_total}\n" \
    -x http://10.131.0.24:8888 https://example.com/ || echo "egress_example_http=fail"
else
  echo "proxy_tcp=FAILED 10.131.0.24:8888"
fi

echo "---- omniroute / qwen / proxy services ----"
systemctl --user is-active omniroute.service; echo "OMNI_ACTIVE=$?"
systemctl --user is-active cfp-nonstream-proxy.service; echo "PROXY_ACTIVE=$?"
systemctl --user is-active aether-qwen-code.service; echo "LOOP_ACTIVE=$?"
echo "OMNI_PID=$(systemctl --user show -p MainPID --value omniroute.service 2>/dev/null)"
echo "QWEN_LOOP_PID=$(systemctl --user show -p MainPID --value aether-qwen-code.service 2>/dev/null)"
echo "CFP_PROXY_PID=$(systemctl --user show -p MainPID --value cfp-nonstream-proxy.service 2>/dev/null)"
systemctl --user status omniroute.service --no-pager -l 2>&1 | head -25 | redact
echo "---- user units matching omni/chrome/playwright ----"
systemctl --user list-units --all --no-pager 2>/dev/null | grep -Ei 'omni|chrome|play|cfp|aether' || true

echo "---- chrome wrapper ----"
WRAP=""
if [ -f "$HOME/.omniroute/.env" ]; then
  WRAP=$(grep -E '^CLOUDFLARE_PLAYGROUND_CHROME_PATH=' "$HOME/.omniroute/.env" | head -1 | cut -d= -f2-)
fi
echo "CLOUDFLARE_PLAYGROUND_CHROME_PATH=${WRAP:-unset}"
if [ -n "$WRAP" ]; then
  echo "wrapper_exists=$([ -e "$WRAP" ] && echo yes || echo no) executable=$([ -x "$WRAP" ] && echo yes || echo no)"
  echo "---- wrapper contents (expect --no-sandbox --disable-dev-shm-usage) ----"
  redact < "$WRAP" | head -80
  if grep -q -- '--no-sandbox' "$WRAP" && grep -q -- '--disable-dev-shm-usage' "$WRAP"; then
    echo "wrapper_flags=ok"
  else
    echo "wrapper_flags=MISSING"
  fi
fi

echo "---- browser / chrome / playwright processes ----"
pgrep -af 'chrome|chrominum|chromium|playwright|omniroute' 2>/dev/null | redact | cut -c1-300 | head -40
echo "chrome_proc_count=$(pgrep -c -f 'chrome|chromium' 2>/dev/null || echo 0)"

echo "---- omniroute log files ----"
ls -la "$HOME/.omniroute" 2>/dev/null | head -40
find "$HOME/.omniroute" -type f \( -name '*.log' -o -name '*.txt' -o -name '*.jsonl' \) 2>/dev/null | head -40
echo "---- omniroute journal (unit may be unnamed; also try all user journal) ----"
journalctl --user -u omniroute.service --since "2026-12-01 14:20:00" --no-pager -n 80 2>/dev/null | redact | tail -n 80
echo "---- user journal grep around 14:26-now ----"
journalctl --user --since "2026-12-01 14:20:00" --no-pager 2>/dev/null \
  | grep -Ei 'omniroute|playwright|chrome|cfp|502|cooling|circuit|all_targets|playground|browser' \
  | redact | tail -n 80

# print last 80 lines of obvious log files, sanitized, skip huge/binary
python3 - << 'PY'
import os, re, pathlib
root = pathlib.Path("/home/yc-user/.omniroute")
if not root.exists():
    print("OMNI_DIR=missing")
    raise SystemExit
needles = re.compile(r"502|cooling|circuit|all_targets|playwright|chrome|error|ECONN|timeout|CFP|kimi", re.I)
shown = 0
for p in root.rglob("*"):
    if shown >= 12:
        break
    if not p.is_file():
        continue
    if any(x in p.parts for x in (".git", "node_modules", "Cache", "cache", "GPUCache")):
        continue
    try:
        st = p.stat()
    except Exception:
        continue
    if st.st_size == 0 or st.st_size > 20_000_000:
        continue
    if p.suffix.lower() in {".db", ".sqlite", ".so", ".bin", ".pak", ".woff", ".png", ".jpg"}:
        continue
    try:
        data = p.read_text(errors="ignore")
    except Exception:
        continue
    if not needles.search(data[-200_000:] if len(data) > 200_000 else data):
        continue
    snippet = data[-4000:]
    snippet = re.sub(r"[Bb]earer [A-Za-z0-9._-]+", "Bearer ***", snippet)
    snippet = re.sub(r"(api[_-]?key|Authorization)[=:][\s]*[^\s]+", r"\1=***", snippet, flags=re.I)
    print(f"---- loghit {p} bytes={st.st_size} ----")
    print(snippet[-2000:])
    shown += 1
print(f"LOGHIT_COUNT={shown}")
PY

echo "---- recent cfp proxy journal ----"
journalctl --user -u cfp-nonstream-proxy.service --since "2026-12-01 14:20:00" --no-pager 2>/dev/null \
  | grep -E 'sse_complete|upstream_502|client_closed' | redact | tail -n 30

echo "---- short free loopback probe (key never printed) ----"
# One non-coding ping on the existing key and free CFP model. Direct 20128 first, then 20129.
python3 - << 'PY'
import json, os, ssl, urllib.request, urllib.error, time
from pathlib import Path

key_path = Path.home() / ".infinitum-secrets" / "OMNIROUTE_API_KEY"
key = key_path.read_text().strip() if key_path.exists() else ""
if not key:
    print("PROBE_SKIP=missing_key")
    raise SystemExit(0)

payload = json.dumps({
    "model": "cfp/moonshotai/kimi-k2.6",
    "messages": [{"role": "user", "content": "Reply with exactly the word pong and nothing else."}],
    "max_tokens": 16,
    "temperature": 0,
    "stream": False,
}).encode()

def probe(name, url, timeout=90):
    req = urllib.request.Request(
        url,
        data=payload,
        headers={
            "Content-Type": "application/json",
            "Authorization": "Bearer " + key,
        },
        method="POST",
    )
    t0 = time.time()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()[:4000]
            code = resp.status
    except urllib.error.HTTPError as e:
        raw = e.read()[:4000]
        code = e.code
    except Exception as e:
        print("PROBE %s error=%s elapsed=%.1fs" % (name, type(e).__name__, time.time() - t0))
        return False
    text = raw.decode("utf-8", "replace")
    # never echo credentials; collapse whitespace
    safe = " ".join(text.replace("\n", " ").split())[:300]
    safe = safe.replace(key, "***")
    print("PROBE %s http=%s elapsed=%.1fs body=%s" % (name, code, time.time() - t0, safe))
    return code == 200

ok28 = probe("direct_20128", "http://127.0.0.1:20128/v1/chat/completions")
# Only hit 20129 if we want to see proxy path; one extra probe is ok if 20128 worked,
# or if we need to see whether 502 is only on one port. Always do 20128; do 20129 only if 20128 failed or succeeded briefly.
ok29 = probe("proxy_20129", "http://127.0.0.1:20129/v1/chat/completions")
Path("/tmp/nle26-probe-ok").write_text("1\n" if (ok28 or ok29) else "0\n")
print("PROBE_OK_DIRECT=%s PROBE_OK_PROXY=%s" % (int(ok28), int(ok29)))
PY

PROBE_OK=$(cat /tmp/nle26-probe-ok 2>/dev/null || echo 0)
echo "PROBE_OK=$PROBE_OK"

RECOVERED=0
if [ "$PROBE_OK" != "1" ]; then
  echo "---- local recovery attempt (probe failed) ----"
  # If OmniRoute is not listening on loopback, or chrome/wrapper is broken, restart OmniRoute carefully.
  LISTEN=0
  ss -ltn | grep -q '127.0.0.1:20128' && LISTEN=1
  echo "LISTEN_20128=$LISTEN"
  # Restart only OmniRoute (not qwen-loop). Retry start if it drops.
  echo "RESTART_OMNIROUTE $(ts)"
  systemctl --user restart omniroute.service
  sleep 5
  if ! systemctl --user is-active --quiet omniroute.service; then
    systemctl --user reset-failed omniroute.service 2>/dev/null || true
    systemctl --user start omniroute.service || true
    sleep 5
  fi
  echo "OMNI_AFTER_RESTART=$(systemctl --user is-active omniroute.service || true)"
  echo "OMNI_PID_AFTER=$(systemctl --user show -p MainPID --value omniroute.service 2>/dev/null)"
  ss -ltn | grep 20128 || true
  if ss -ltn | grep -E '0.0.0.0:20128|:::20128' | grep -v 127.0.0.1; then
    echo "ERROR: OmniRoute bind is not loopback-only after restart; not changing firewall, reporting only"
  fi
  # Re-probe once after restart (do not hammer).
  python3 - << 'PY'
import json, os, time, urllib.request, urllib.error
from pathlib import Path
key = Path.home().joinpath(".infinitum-secrets/OMNIROUTE_API_KEY").read_text().strip()
payload = json.dumps({
    "model": "cfp/moonshotai/kimi-k2.6",
    "messages": [{"role": "user", "content": "Reply with exactly the word pong and nothing else."}],
    "max_tokens": 16,
    "temperature": 0,
    "stream": False,
}).encode()
def probe(name, url):
    req = urllib.request.Request(url, data=payload, headers={"Content-Type":"application/json","Authorization":"Bearer "+key}, method="POST")
    t0=time.time()
    try:
        with urllib.request.urlopen(req, timeout=90) as resp:
            raw=resp.read()[:4000]; code=resp.status
    except urllib.error.HTTPError as e:
        raw=e.read()[:4000]; code=e.code
    except Exception as e:
        print("REPROBE %s error=%s elapsed=%.1fs" % (name, type(e).__name__, time.time()-t0))
        return False
    text=" ".join(raw.decode("utf-8","replace").replace("\n"," ").split())[:300].replace(key,"***")
    print("REPROBE %s http=%s elapsed=%.1fs body=%s" % (name, code, time.time()-t0, text))
    return code==200
ok = probe("direct_20128", "http://127.0.0.1:20128/v1/chat/completions")
Path("/tmp/nle26-probe-ok").write_text("1\n" if ok else "0\n")
print("REPROBE_OK=%s" % int(ok))
PY
  PROBE_OK=$(cat /tmp/nle26-probe-ok 2>/dev/null || echo 0)
  [ "$PROBE_OK" = "1" ] && RECOVERED=1
fi
echo "RECOVERED=$RECOVERED PROBE_OK=$PROBE_OK"

echo "---- qwen-loop left running; backoff remains ----"
systemctl --user is-active aether-qwen-code.service cfp-nonstream-proxy.service omniroute.service || true
echo "QWEN_LOOP_PID=$(systemctl --user show -p MainPID --value aether-qwen-code.service)"
echo "CFP_PROXY_PID=$(systemctl --user show -p MainPID --value cfp-nonstream-proxy.service)"
echo "OMNI_PID=$(systemctl --user show -p MainPID --value omniroute.service)"
if [ -f "$ROOT/logs/qwen-loop.log" ]; then
  echo "---- loop tail ----"
  grep -E 'QWEN_TURN=|TURN_EXIT=|BACKOFF_502|sse_complete|API Error' "$ROOT/logs/qwen-loop.log" | tail -n 30 | redact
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
echo "NLE26_CFP_DIAGNOSE_DONE $(ts)"
