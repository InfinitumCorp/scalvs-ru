#!/usr/bin/env python3
"""Loopback-only stream-coalesce proxy in front of OmniRoute.

For POST /v1/chat/completions with stream=true, send stream=false upstream,
compact the prompt under Cloudflare Playground's 6000-character cap, wrap the
JSON as SSE, and lift text-shaped tool calls into OpenAI tool_calls so Qwen
Code can keep the agent loop going. Bind is 127.0.0.1 only. Never logs secrets.
"""
from __future__ import annotations

import json
import re
import sys
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

UPSTREAM = "http://127.0.0.1:20128"
HOST = "127.0.0.1"
PORT = 20129
TIMEOUT = 300
CFP_MAX_CHARS = 5500
STICKY = (
    "REQUIRED NEXT ACTION: Do not only re-read NLE-26.md or STATUS.md. "
    "Run a command, edit a source file, or update STATUS.md with a concrete result or blocker."
)
TOOL_RESULT_CAP = 1800


def _message_text(msg: dict) -> str:
    content = msg.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for part in content:
            if isinstance(part, str):
                parts.append(part)
            elif isinstance(part, dict):
                parts.append(str(part.get("text") or part.get("content") or ""))
        return "\n".join(p for p in parts if p)
    if content is None:
        return ""
    return str(content)


def _normalize(messages: list) -> list[dict]:
    """Turn user/assistant/tool/function messages into user|assistant text."""
    out = []
    skipped = 0
    for msg in messages:
        role = msg.get("role") or ""
        text = _message_text(msg)
        if role in ("tool", "function"):
            name = msg.get("name") or msg.get("tool_name") or "tool"
            tid = msg.get("tool_call_id") or ""
            body = text.strip()
            if len(body) > TOOL_RESULT_CAP:
                body = body[:TOOL_RESULT_CAP] + "\n...[tool result truncated]..."
            text = f"[tool result name={name} id={tid}]\n{body}"
            role = "user"
        elif role not in ("user", "assistant"):
            skipped += 1
            continue
        if not text.strip():
            # Keep assistant messages that only have tool_calls, as a short marker.
            tcs = msg.get("tool_calls") or []
            if tcs and role == "assistant":
                names = []
                for tc in tcs:
                    fn = (tc or {}).get("function") or {}
                    names.append(str(fn.get("name") or "tool"))
                text = "[assistant requested tools: " + ", ".join(names[:8]) + "]"
            else:
                skipped += 1
                continue
        out.append({"role": role, "content": text})
    return out, skipped


def compact_messages(messages: list) -> tuple[list, dict]:
    """Fit conversation under CFP_MAX_CHARS, keep the task + recent tool results, append STICKY."""
    usable, skipped = _normalize(messages)
    sizes = [{"role": m["role"], "chars": len(m["content"])} for m in usable]
    total = sum(s["chars"] for s in sizes)
    sticky = {"role": "user", "content": STICKY}
    budget = CFP_MAX_CHARS - len(STICKY) - 2

    # Prefer the last real user instruction (not a tool-result wrapper).
    last_instr = None
    last_instr_idx = None
    for i, msg in enumerate(usable):
        if msg["role"] == "user" and not msg["content"].startswith("[tool result "):
            last_instr = msg
            last_instr_idx = i

    kept_rev: list[dict] = []
    # Walk newest-first, but pin the instruction if we have one.
    for i, msg in reversed(list(enumerate(usable))):
        if last_instr is not None and i == last_instr_idx:
            continue  # added at the front later
        text = msg["content"]
        if not kept_rev:
            if len(text) > max(400, budget - 800):
                cap = max(400, budget - 800)
                text = "\n...[truncated to fit Cloudflare Playground 6000-char cap]...\n" + text[-(cap - 80):]
            kept_rev.append({"role": msg["role"], "content": text})
            budget -= len(text)
            continue
        if len(text) + 1 <= budget:
            kept_rev.append({"role": msg["role"], "content": text})
            budget -= len(text) + 1
        else:
            skipped += 1

    kept = list(reversed(kept_rev))
    if last_instr is not None:
        instr = last_instr["content"]
        if len(instr) > max(600, budget):
            cap = max(600, budget) if budget > 600 else 600
            # Keep the end of the instruction (the action), not only the front.
            instr = "\n...[instruction truncated]...\n" + instr[-(cap - 40):]
            budget = max(0, budget - len(instr))
        else:
            budget -= len(instr)
        kept = [{"role": "user", "content": instr}] + [
            m for m in kept if m is not last_instr and m.get("content") != last_instr["content"]
        ]
        # If budget went negative because we forced 600, trim oldest non-instr messages.
        while kept and sum(len(m["content"]) for m in kept) + len(STICKY) + 2 > CFP_MAX_CHARS:
            # drop the oldest message after the instruction if possible
            if len(kept) > 1:
                kept.pop(1) if kept[0]["content"].endswith(instr[-40:] if len(instr) >= 40 else instr) or True else kept.pop(0)
                # simpler: drop index 1 when present
            else:
                break
        # Re-do trim more simply:
        body = [kept[0]]
        rest = kept[1:]
        remain = CFP_MAX_CHARS - len(STICKY) - 2 - len(kept[0]["content"])
        for m in rest:
            if len(m["content"]) + 1 <= remain:
                body.append(m)
                remain -= len(m["content"]) + 1
        kept = body

    kept.append(sticky)
    info = {
        "in_messages": len(messages),
        "usable": len(usable),
        "kept": len(kept),
        "skipped": skipped,
        "in_chars": total,
        "out_chars": sum(len(m["content"]) for m in kept),
        "sizes": sizes[:12],
        "sticky": True,
    }
    return kept, info


def _tool_id() -> str:
    return "call_" + uuid.uuid4().hex[:16]


def _as_args(obj) -> str:
    if isinstance(obj, str):
        return obj
    try:
        return json.dumps(obj, ensure_ascii=False)
    except Exception:
        return json.dumps({"value": str(obj)})


def extract_tool_calls(text: str) -> tuple[str, list]:
    """Lift common CFP text envelopes into OpenAI tool_calls. Conservative."""
    if not text or not text.strip():
        return text or "", []
    original = text
    calls: list[dict] = []

    # tool_calls: [ {...} ]
    m = re.search(r"tool_calls\s*:\s*(\[.*\])", text, re.S)
    if m:
        try:
            arr = json.loads(m.group(1))
            if isinstance(arr, list):
                for item in arr:
                    if not isinstance(item, dict):
                        continue
                    fn = item.get("function") or item
                    name = fn.get("name") or item.get("name")
                    args = fn.get("arguments") if isinstance(fn, dict) else item.get("arguments")
                    if name:
                        calls.append({"name": name, "arguments": _as_args(args if args is not None else {})})
                if calls:
                    text = (text[: m.start()] + text[m.end() :]).strip()
        except Exception:
            calls = []

    # Bare JSON object or array with name+arguments
    if not calls:
        fence = re.search(r"```(?:json)?\s*(\{[\s\S]*?\}|\[[\s\S]*?\])\s*```", text)
        raw = fence.group(1) if fence else None
        if raw is None:
            stripped = text.strip()
            if stripped.startswith("{") or stripped.startswith("["):
                raw = stripped
        if raw:
            try:
                obj = json.loads(raw)
            except Exception:
                obj = None
            items = obj if isinstance(obj, list) else [obj]
            tmp = []
            for item in items:
                if not isinstance(item, dict):
                    continue
                fn = item.get("function") or item
                name = (fn or {}).get("name") if isinstance(fn, dict) else None
                if not name:
                    name = item.get("name")
                if not name:
                    continue
                args = item.get("arguments")
                if args is None and isinstance(fn, dict):
                    args = fn.get("arguments")
                if args is None:
                    # flattened keys besides name
                    args = {k: v for k, v in item.items() if k not in {"name", "function", "type", "id", "_nonce"}}
                tmp.append({"name": name, "arguments": _as_args(args or {})})
            if tmp:
                calls = tmp
                if fence:
                    text = (text[: fence.start()] + text[fence.end() :]).strip()
                else:
                    text = ""

    # <tool_call>name(k=v, ...)</tool_call> or <tool_call>name\n{json}</tool_call>
    if not calls:
        for tm in re.finditer(r"<tool_call>\s*([A-Za-z0-9_.-]+)\s*(?:\((.*?)\))?\s*(?:(\{.*?\})\s*)?</tool_call>", text, re.S):
            name = tm.group(1)
            args = {}
            if tm.group(3):
                try:
                    args = json.loads(tm.group(3))
                except Exception:
                    args = {"raw": tm.group(3)}
            elif tm.group(2):
                for km in re.finditer(r'([A-Za-z0-9_]+)\s*=\s*"([^"]*)"', tm.group(2)):
                    args[km.group(1)] = km.group(2)
                if not args:
                    args = {"raw": tm.group(2)}
            calls.append({"name": name, "arguments": _as_args(args)})
        if calls:
            text = re.sub(r"<tool_call>[\s\S]*?</tool_call>", "", original).strip()

    # run_shell_command(command="...", ...) or write_file(...) as plain text
    if not calls:
        for tm in re.finditer(
            r"\b(run_shell_command|write_file|read_file|replace|list_directory|glob|grep_search|read_many_files)\s*\((.*?)\)",
            text,
            re.S,
        ):
            name = tm.group(1)
            raw_args = tm.group(2)
            args = _parse_fn_args(raw_args)
            if name == "run_shell_command" and not str(args.get("command") or "").strip():
                continue
            if name in {"write_file", "replace", "read_file"} and not (
                args.get("path") or args.get("file_path") or args.get("old_string") or args.get("new_string")
            ):
                continue
            calls.append({"name": name, "arguments": _as_args(args)})
        if calls:
            text = re.sub(
                r"\b(run_shell_command|write_file|read_file|replace|list_directory|glob|grep_search|read_many_files)\s*\((.*?)\)",
                "",
                text,
                flags=re.S,
            ).strip()

    # Markdown shell fences (what CFP models actually emit when tools[] are dropped)
    if not calls:
        fm = re.search(r"```(?:bash|sh|shell|zsh|console)\s*\n([\s\S]*?)```", text, re.I)
        if fm:
            cmd = _clean_shell_fence(fm.group(1))
            if cmd:
                calls.append({
                    "name": "run_shell_command",
                    "arguments": _as_args({"command": cmd, "description": "command from model shell fence"}),
                })
                text = (text[: fm.start()] + text[fm.end() :]).strip()

    return text, calls


def _clean_shell_fence(body: str) -> str:
    lines = []
    for ln in (body or "").splitlines():
        s = ln.rstrip()
        if re.match(r"^\s*#", s) and not lines:
            continue
        if re.match(r"^\s*\$\s+", s):
            s = re.sub(r"^\s*\$\s+", "", s)
        lines.append(s)
    cmd = "\n".join(lines).strip()
    if not cmd or len(cmd) > 8000:
        return ""
    return cmd


def _parse_fn_args(raw: str) -> dict:
    raw = (raw or "").strip()
    if not raw:
        return {}
    if raw.startswith("{"):
        try:
            obj = json.loads(raw)
            return obj if isinstance(obj, dict) else {}
        except Exception:
            pass
    args = {}
    token = re.compile(
        r"""([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:"((?:\\.|[^"\\])*)"|'((?:\\.|[^'\\])*)'|(true|false|null|[0-9]+))"""
    )
    for km in token.finditer(raw):
        key = km.group(1)
        if km.group(2) is not None:
            args[key] = bytes(km.group(2), "utf-8").decode("unicode_escape")
        elif km.group(3) is not None:
            args[key] = km.group(3)
        else:
            tok = km.group(4)
            if tok == "true":
                args[key] = True
            elif tok == "false":
                args[key] = False
            elif tok == "null":
                args[key] = None
            else:
                args[key] = int(tok)
    return args


def sse_pack(obj: dict) -> bytes:
    return f"data: {json.dumps(obj, ensure_ascii=False)}\n\n".encode("utf-8")


def json_to_sse(payload: dict) -> bytes:
    chunks: list[bytes] = []
    model = payload.get("model")
    mid = payload.get("id")
    created = payload.get("created")
    choices = payload.get("choices") or []
    if choices:
        msg = (choices[0] or {}).get("message") or {}
        role = msg.get("role") or "assistant"
        base = {"id": mid, "object": "chat.completion.chunk", "created": created, "model": model}
        chunks.append(sse_pack({**base, "choices": [{"index": 0, "delta": {"role": role}, "finish_reason": None}]}))
        content = msg.get("content") or ""
        tool_calls = msg.get("tool_calls") or []
        parsed_text, parsed_calls = extract_tool_calls(content)
        if parsed_calls and not tool_calls:
            content = parsed_text
            lifted = []
            for i, c in enumerate(parsed_calls):
                lifted.append({
                    "id": _tool_id(),
                    "type": "function",
                    "function": {"name": c["name"], "arguments": c["arguments"]},
                })
            tool_calls = lifted
            sys.stderr.write("proxy lifted_tool_calls %s\n" % json.dumps([c["name"] for c in parsed_calls]))
        if content:
            chunks.append(sse_pack({**base, "choices": [{"index": 0, "delta": {"content": content}, "finish_reason": None}]}))
        for i, tc in enumerate(tool_calls):
            fn = (tc or {}).get("function") or {}
            delta_tc = {
                "index": i,
                "id": tc.get("id") or _tool_id(),
                "type": tc.get("type") or "function",
                "function": {"name": fn.get("name") or "", "arguments": fn.get("arguments") or ""},
            }
            chunks.append(sse_pack({**base, "choices": [{"index": 0, "delta": {"tool_calls": [delta_tc]}, "finish_reason": None}]}))
        finish = (choices[0] or {}).get("finish_reason") or ("tool_calls" if tool_calls else "stop")
        if tool_calls and finish == "stop":
            finish = "tool_calls"
        usage = payload.get("usage")
        final = {**base, "choices": [{"index": 0, "delta": {}, "finish_reason": finish}]}
        if usage:
            final["usage"] = usage
        chunks.append(sse_pack(final))
    chunks.append(b"data: [DONE]\n\n")
    return b"".join(chunks)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("proxy %s %s %s\n" % (self.command, self.path, self.address_string()))

    def _forward(self, coerce_stream: bool = True) -> None:
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        headers = {k: v for k, v in self.headers.items() if k.lower() not in {"host", "content-length", "connection"}}
        want_sse = False
        out_body = body
        if coerce_stream and self.command == "POST" and "/v1/chat/completions" in self.path and body:
            try:
                payload = json.loads(body.decode("utf-8"))
            except Exception:
                payload = None
            if isinstance(payload, dict) and payload.get("stream") is True:
                payload["stream"] = False
                payload.pop("stream_options", None)
                if isinstance(payload.get("messages"), list):
                    kept, info = compact_messages(payload["messages"])
                    payload["messages"] = kept
                    # CFP v1 is text-only; tools stay with Qwen via lifted text tool_calls.
                    payload.pop("tools", None)
                    payload.pop("tool_choice", None)
                    sys.stderr.write("proxy compact %s\n" % json.dumps(info, ensure_ascii=False))
                out_body = json.dumps(payload).encode("utf-8")
                want_sse = True
                headers["Content-Type"] = "application/json"
                headers.pop("Accept", None)
        req = Request(
            UPSTREAM + self.path,
            data=out_body if self.command not in {"GET", "HEAD"} else None,
            headers=headers,
            method=self.command,
        )
        try:
            resp = urlopen(req, timeout=TIMEOUT)
            raw = resp.read()
            status = resp.status
            resp_headers = {k.lower(): v for k, v in resp.headers.items()}
        except HTTPError as e:
            raw = e.read() or b""
            status = e.code
            resp_headers = {k.lower(): v for k, v in (e.headers.items() if e.headers else [])}
        except URLError:
            msg = json.dumps({"error": {"message": "upstream unreachable", "type": "proxy_error"}}).encode()
            self.send_response(502)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(msg)))
            self.end_headers()
            self.wfile.write(msg)
            return
        skip = {"transfer-encoding", "connection", "content-length", "content-encoding"}
        if want_sse and status == 200:
            try:
                payload = json.loads(raw.decode("utf-8"))
            except Exception:
                want_sse = False
            else:
                if payload.get("error") and not payload.get("choices"):
                    want_sse = False
                else:
                    raw = json_to_sse(payload)
                    resp_headers["content-type"] = "text/event-stream; charset=utf-8"
        self.send_response(status)
        for k, v in resp_headers.items():
            if k not in skip:
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)

    def do_GET(self):
        self._forward()

    def do_POST(self):
        self._forward()

    def do_PUT(self):
        self._forward()

    def do_DELETE(self):
        self._forward()

    def do_HEAD(self):
        self._forward()


def main() -> None:
    httpd = ThreadingHTTPServer((HOST, PORT), Handler)
    httpd.allow_reuse_address = True
    print(f"cfp-nonstream-proxy listening on {HOST}:{PORT} -> {UPSTREAM}", flush=True)
    httpd.serve_forever()


def _selftest() -> int:
    # JSON tool_calls envelope
    _, calls = extract_tool_calls('tool_calls: [{"name": "read_file", "arguments": {"path": "x.rs"}}]')
    assert calls and calls[0]["name"] == "read_file", calls
    # <tool_call> fence
    _, calls = extract_tool_calls("<tool_call>read_file(path=\"NLE-26.md\")</tool_call>")
    assert calls and calls[0]["name"] == "read_file", calls
    # fenced JSON
    _, calls = extract_tool_calls('```json\n{"name":"run_shell_command","arguments":{"command":"ls"}}\n```')
    assert calls and calls[0]["name"] == "run_shell_command", calls
    # bash fence (the no-work cycle format)
    text, calls = extract_tool_calls(
        "I'll run the tests now.\n\n```bash\ncd /home/yc-user/aether-build/aether/core && CARGO_BUILD_JOBS=1 cargo test\n```\n"
    )
    assert len(calls) == 1, calls
    assert calls[0]["name"] == "run_shell_command"
    args = json.loads(calls[0]["arguments"])
    assert "cargo test" in args["command"], args
    assert "I'll run the tests now." in text
    # plain run_shell_command(...)
    _, calls = extract_tool_calls('run_shell_command(command="git status", is_background=false)')
    assert calls[0]["name"] == "run_shell_command"
    assert json.loads(calls[0]["arguments"])["command"] == "git status"
    # compact keeps action at the end under cap
    long = "PAD " * 3000 + "\nRequired: run cargo test and implement Talk gaps."
    kept, info = compact_messages([{"role": "user", "content": long}])
    blob = "\n".join(m["content"] for m in kept)
    assert "run cargo test" in blob
    assert "REQUIRED NEXT ACTION" in blob
    assert info["out_chars"] <= 5500
    print("selftest_ok", "out_chars", info["out_chars"])
    return 0


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        raise SystemExit(_selftest())
    main()
