#!/usr/bin/env python3
"""Sanitized Qwen-like vs short probes against OmniRoute and the loopback proxy. Never prints keys."""
import json, os, sys, time, urllib.request, urllib.error, re
from pathlib import Path

KEY = os.environ.get("OMNIROUTE_API_KEY") or os.environ.get("OPENAI_API_KEY") or ""
os.environ.pop("OMNIROUTE_API_KEY", None)
if not KEY:
    print("ERROR empty key")
    sys.exit(1)

BRIEF = Path("/home/yc-user/aether-build/briefs/NLE-26.md").read_text(encoding="utf-8")
SYSTEM = ("You are Qwen Code, an unattended coding agent. " * 80)  # ~3.6k chars, plus:
SYSTEM += (
    "Follow the user brief. Use tools to read and edit files and run tests. "
    "Never print secrets or API keys. Prefer small, compiling changes.\n"
    + ("Workspace rules and tool usage notes. " * 200)
)

def tools(n=16):
    out = []
    names = [
        "read_file","write_file","run_shell","grep_search","glob_files","list_dir",
        "edit_file","read_lints","todo_write","web_fetch","git_status","git_diff",
        "npm_test","cargo_test","python_repl","memory_save",
    ]
    for name in names[:n]:
        out.append({
            "type": "function",
            "function": {
                "name": name,
                "description": f"{name} tool used by a coding agent to work in a repository.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {"type": "string"},
                        "command": {"type": "string"},
                        "content": {"type": "string"},
                        "pattern": {"type": "string"},
                        "query": {"type": "string"},
                    },
                },
            },
        })
    return out

SHORT_PTR = (
    "Read /home/yc-user/aether-build/briefs/NLE-26.md if needed. "
    "Write a complete Rust function rust_clamp(x: i32, lo: i32, hi: i32) -> i32 "
    "with a one-line docstring and three #[test] tests. Return only Rust source."
)

cases = [
    ("qwenlike_stream_direct", "http://127.0.0.1:20128/v1/chat/completions", True, True, True, BRIEF, 180),
    ("qwenlike_nostream_direct", "http://127.0.0.1:20128/v1/chat/completions", False, True, True, BRIEF, 180),
    ("qwenlike_stream_proxy", "http://127.0.0.1:20129/v1/chat/completions", True, True, True, BRIEF, 180),
    ("shortptr_stream_proxy", "http://127.0.0.1:20129/v1/chat/completions", True, False, False, SHORT_PTR, 180),
    ("shortptr_stream_direct", "http://127.0.0.1:20128/v1/chat/completions", True, False, False, SHORT_PTR, 180),
]

def parse_sse(raw: str) -> dict:
    useful=pings=0; done=False; texts=[]; model=None; errors=[]
    for block in raw.split("\n\n"):
        block=block.strip("\n")
        if not block: continue
        if all(line.startswith(":") or not line.strip() for line in block.splitlines()):
            pings+=1; continue
        data="\n".join(ln[5:].lstrip() for ln in block.splitlines() if ln.startswith("data:"))
        if not data: continue
        useful+=1
        if data.strip()=="[DONE]":
            done=True; continue
        try:
            obj=json.loads(data)
        except Exception:
            continue
        model=obj.get("model") or model
        if obj.get("error"): errors.append(obj["error"])
        try:
            ch=obj["choices"][0]
            d=ch.get("delta") or {}
            m=ch.get("message") or {}
            texts.append(d.get("content") or m.get("content") or "")
        except Exception:
            pass
    text="".join(texts)
    return {"sse_useful":useful,"sse_pings":pings,"sse_done":done,"model":model,
            "text_len":len(text),"snippet":" ".join(text.split())[:240],"stream_errors":errors[:2]}

def run(name, url, stream, with_system, with_tools, user, timeout):
    messages=[]
    if with_system:
        messages.append({"role":"system","content":SYSTEM})
    messages.append({"role":"user","content":user})
    body={"model":"cfp/moonshotai/kimi-k2.6","messages":messages,"max_tokens":800,"stream":stream,"temperature":0.2}
    if stream:
        body["stream_options"]={"include_usage":True}
    if with_tools:
        body["tools"]=tools()
        body["tool_choice"]="auto"
    data=json.dumps(body).encode()
    print(f"---- {name} bytes={len(data)} stream={stream} tools={with_tools} system={with_system} ----", flush=True)
    req=urllib.request.Request(url,data=data,headers={
        "Authorization":f"Bearer {KEY}","Content-Type":"application/json",
        "Accept":"text/event-stream" if stream else "application/json",
    },method="POST")
    t0=time.time(); http=0; raw=b""; err=None; headers={}
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            http=resp.status; raw=resp.read(); headers={k.lower():v for k,v in resp.headers.items()}
    except urllib.error.HTTPError as e:
        http=e.code; raw=e.read() or b""; headers={k.lower():v for k,v in (e.headers.items() if e.headers else [])}; err=f"HTTPError {e.code}"
    except Exception as e:
        err=f"{type(e).__name__}: {e}"
    elapsed=round(time.time()-t0,2)
    text=raw.decode("utf-8","replace")
    result={"name":name,"url":url,"http_status":http,"elapsed_s":elapsed,"error":err,
            "bytes":len(raw),"content_type":headers.get("content-type"),
            "req_bytes":len(data),"stream":stream}
    if stream or (headers.get("content-type") or "").startswith("text/event-stream"):
        result.update(parse_sse(text))
    else:
        try:
            obj=json.loads(text)
            result["json_error"]=obj.get("error")
            result["model"]=obj.get("model")
            try:
                content=obj["choices"][0]["message"]["content"] or ""
            except Exception:
                content=""
            result["text_len"]=len(content)
            result["snippet"]=" ".join(content.split())[:240]
        except Exception as e:
            result["parse"]=str(e)[:200]
            result["snippet"]=" ".join(text.split())[:240]
    print("CASE "+json.dumps(result, ensure_ascii=False)[:2500], flush=True)
    return result

outs=[]
for c in cases:
    try:
        outs.append(run(*c))
    except Exception as e:
        print("CASE_CRASH", c[0], type(e).__name__, e)
        outs.append({"name":c[0],"crash":str(e)[:300]})
    time.sleep(2)
ok = any(r.get("http_status")==200 and (r.get("text_len") or 0)>=40 and not r.get("json_error") and not r.get("stream_errors") for r in outs)
print("PROBE_ANY_SUCCESS" if ok else "PROBE_ALL_WEAK")
sys.exit(0)
