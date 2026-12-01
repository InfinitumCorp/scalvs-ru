#!/usr/bin/env python3
"""Loopback-only stream-coalesce proxy in front of OmniRoute.

For POST /v1/chat/completions with stream=true, send stream=false upstream
and wrap the completed JSON as SSE. Bind is 127.0.0.1 only. Never logs secrets.
"""
from __future__ import annotations

import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

UPSTREAM = "http://127.0.0.1:20128"
HOST = "127.0.0.1"
PORT = 20129
TIMEOUT = 300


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
        if content:
            chunks.append(sse_pack({**base, "choices": [{"index": 0, "delta": {"content": content}, "finish_reason": None}]}))
        tool_calls = msg.get("tool_calls") or []
        for i, tc in enumerate(tool_calls):
            fn = (tc or {}).get("function") or {}
            delta_tc = {
                "index": i,
                "id": tc.get("id"),
                "type": tc.get("type") or "function",
                "function": {"name": fn.get("name") or "", "arguments": fn.get("arguments") or ""},
            }
            chunks.append(sse_pack({**base, "choices": [{"index": 0, "delta": {"tool_calls": [delta_tc]}, "finish_reason": None}]}))
        finish = (choices[0] or {}).get("finish_reason") or "stop"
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
        # No headers, no authorization, no bodies.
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
        except URLError as e:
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


if __name__ == "__main__":
    main()
