#!/usr/bin/env python3
"""Run both tools in a real Maki. A local stub plays the model; Keenable calls are live and keyless.

Usage: python3 tests/run.py /path/to/maki
"""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(maki, calls, key=None):
    """Make the stub model issue `calls` one per turn. Returns the tools offered and the tool results."""
    requests = []

    class Model(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            requests.append(body)
            turn = sum(m["role"] == "tool" for m in body["messages"])
            if body.get("tools") and turn < len(calls):
                name, args = calls[turn]
                call = {"index": 0, "id": f"call_{turn}", "type": "function"}
                call["function"] = {"name": name, "arguments": json.dumps(args)}
                delta, reason = {"role": "assistant", "tool_calls": [call]}, "tool_calls"
            else:
                delta, reason = {"role": "assistant", "content": "done"}, "stop"
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for choice in ({"delta": delta, "finish_reason": None}, {"delta": {}, "finish_reason": reason}):
                chunk = {"id": "x", "object": "chat.completion.chunk", "model": "stub", "choices": [{"index": 0, **choice}]}
                self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
            self.wfile.write(b"data: [DONE]\n\n")

    server = ThreadingHTTPServer(("127.0.0.1", 0), Model)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    with tempfile.TemporaryDirectory() as tmp:
        home = Path(tmp)
        config = home / "config" / "maki"
        config.mkdir(parents=True)
        (config / "init.lua").write_text(
            "maki.setup({ plugins = { websearch = { enabled = false }, webfetch = { enabled = false } } })\n"
        )
        (config / "providers.toml").write_text(
            f'[stub]\nprotocol = "openai"\nbase_url = "http://127.0.0.1:{server.server_port}/v1"\n'
            'api_key = "stub"\n[[stub.models]]\nid = "stub"\ntier = "strong"\ncontext_window = 200000\n'
        )
        package = home / "data" / "maki" / "site" / "pack" / "dev" / "start" / "maki-keenable"
        shutil.copytree(ROOT, package, ignore=shutil.ignore_patterns(".git", "tests"))
        env = {k: v for k, v in os.environ.items() if k != "KEENABLE_API_KEY"}
        env["HOME"] = tmp
        for name in ("config", "data", "state", "cache"):
            env[f"XDG_{name.upper()}_HOME"] = str(home / name)
        if key:
            env["KEENABLE_API_KEY"] = key
        proc = subprocess.run(
            [maki, "-p", "--yolo", "-m", "stub/stub", "go"],
            cwd=tmp, env=env, capture_output=True, text=True, timeout=120,
        )
    server.shutdown()
    if proc.returncode or not requests:
        sys.exit(f"maki exited with {proc.returncode}\n{proc.stdout}\n{proc.stderr}")
    if "keenable" in proc.stderr.lower():
        print(proc.stderr)
    with_tools = [r for r in requests if r.get("tools")]
    offered = {t["function"]["name"] for t in with_tools[0]["tools"]}
    results = [m["content"] for m in with_tools[-1]["messages"] if m["role"] == "tool"]
    return offered, [r if isinstance(r, str) else "".join(p.get("text", "") for p in r) for r in results]


def check(name, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + name)
    if not ok:
        print("      " + str(detail)[:600])
        check.failed = True


check.failed = False


def main():
    maki = str(Path(sys.argv[1]).resolve()) if len(sys.argv) > 1 else shutil.which("maki")
    if not maki:
        sys.exit(__doc__)

    offered, out = run(maki, [
        ("web_search", {"query": "maki coding agent lua packages", "num_results": 2}),
        ("web_search", {"query": "installing plugins", "site": "maki.sh", "num_results": 3}),
        ("web_fetch", {"url": "https://maki.sh/docs/?a=1&b=two words"}),
        ("web_fetch", {"url": "file:///etc/passwd"}),
        ("web_search", {"query": "  "}),
    ])
    check("both tools are offered, the built-in ones are not",
          {"web_search", "web_fetch"} <= offered and not {"websearch", "webfetch"} & offered, offered)
    check("all five calls returned", len(out) == 5, out)
    check("search returns the requested number of results",
          out[0].startswith("1. ") and "\n2. " in out[0] and "\n3. " not in out[0] and "https://" in out[0], out[0])
    urls = re.findall(r"^\d+\. .*\n(https?://\S+)$", out[1], re.M)
    check("site limits the results", urls and all(u.startswith("https://maki.sh/") for u in urls), urls)
    check("fetch returns markdown", out[2].startswith("# ") and "Maki" in out[2] and len(out[2]) > 500, out[2])
    check("fetch refuses other schemes", "must start with http" in out[3], out[3])
    check("an empty query is refused", "query is required" in out[4], out[4])

    _, out = run(maki, [("web_search", {"query": "maki"})], key="not-a-real-key")
    check("a rejected key is reported, with no keyless retry",
          "HTTP 401" in out[0] and "https://app.keenable.ai" in out[0], out[0])
    check("the key is not shown to the model", "not-a-real-key" not in out[0], out[0])
    sys.exit(check.failed)


main()
