"""Offline error-handling tests: a fake WPS server mimics each failure mode.
Run: python test_errors.py   (no internet needed)"""
import http.server, json, threading, time
import wps_core as core

FILE = b"PK\x03\x04" + b"x" * 200_000

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, body, ctype="application/json", extra=None):
        b = body if isinstance(body, bytes) else body.encode()
        self.send_response(code); self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(b)))
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        p = self.path
        if p.startswith("/file/"):
            k = p.split("/")[2]
            if k == "dlexpired": return self._send(403, '{"msg":"signature expired"}')
            if k == "dlhtml000": return self._send(200, "<html>oops</html>", "text/html")
            return self._send(200, FILE, "application/octet-stream",
                {"Content-Disposition": "attachment; filename*=utf-8''My%20Report.docx"})
        k = p.split("/")[4]
        host = f"http://127.0.0.1:{self.server.server_port}"
        if k == "goodkey01": return self._send(200, json.dumps({"download_url": f"{host}/file/goodkey01"}))
        if k == "dlexpired": return self._send(200, json.dumps({"download_url": f"{host}/file/dlexpired"}))
        if k == "dlhtml000": return self._send(200, json.dumps({"download_url": f"{host}/file/dlhtml000"}))
        if k == "nourl0001": return self._send(200, '{"result":"ok"}')
        if k == "locked001": return self._send(403, '{"result":"permissionDenied","msg":"no permission"}')
        if k == "login0001": return self._send(401, '{"result":"userNotLogin"}')
        if k == "dead00001": return self._send(404, '{"result":"fileNotFound"}')
        if k == "limit0001": return self._send(429, "slow down")
        if k == "boom00001": return self._send(500, "<h1>Internal error</h1>")
        if k == "html00001": return self._send(200, "<html>please log in</html>", "text/html")
        if k == "slow00001": time.sleep(2); return self._send(200, "{}")

srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
core.API_BASE = f"http://127.0.0.1:{srv.server_port}"

CASES = [  # (label, input, expected kind or None for success)
    ("good link",                    "https://x.com/l/goodkey01", None),
    ("view-only (no download_url)",  "https://x.com/l/nourl0001", "no_download"),
    ("locked (403)",                 "https://x.com/l/locked001", "locked"),
    ("needs login (401)",            "https://x.com/l/login0001", "locked"),
    ("deleted (404)",                "https://x.com/l/dead00001", "not_found"),
    ("rate limited (429)",           "https://x.com/l/limit0001", "rate_limited"),
    ("server error (500)",           "https://x.com/l/boom00001", "server"),
    ("login/captcha HTML page",      "https://x.com/l/html00001", "bad_response"),
    ("signed file URL expired",      "https://x.com/l/dlexpired", "locked"),
    ("file URL returns HTML",        "https://x.com/l/dlhtml000", "bad_response"),
    ("timeout",                      "https://x.com/l/slow00001", "network"),
    ("garbage text",                 "hello world not a link",    "bad_link"),
    ("empty",                        "",                          "bad_link"),
]
fails = 0
for label, raw, want in CASES:
    try:
        key = core.parse_key(raw)
        name, data = core.fetch_file(key, api_timeout=0.5)
        got = None; msg = f"{name} ({len(data):,} bytes)"
    except core.GrabError as e:
        got = e.kind; msg = str(e)
    ok = got == want; fails += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {label:30s} -> {got or 'ok':13s} {msg[:95]}")

# connection refused (nothing listening)
core.API_BASE = "http://127.0.0.1:9"
try: core.fetch_file("goodkey01")
except core.GrabError as e:
    ok = e.kind == "network"; fails += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {'server unreachable':30s} -> {e.kind:13s} {e}"[:140])

# cancel mid-download
core.API_BASE = f"http://127.0.0.1:{srv.server_port}"
try: core.fetch_file("goodkey01", should_stop=lambda: True)
except core.GrabError as e:
    ok = e.kind == "cancelled"; fails += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {'cancel mid-download':30s} -> {e.kind}")

# streaming to disk (dest_dir): streamed, renamed atomically, no .part left
import pathlib, tempfile
with tempfile.TemporaryDirectory() as td:
    name, path = core.fetch_file("goodkey01", dest_dir=td)
    path = pathlib.Path(path)
    ok = (name == "My Report.docx" and path.exists()
          and path.name == "My Report.docx" and path.read_bytes() == FILE
          and not list(pathlib.Path(td).glob("*.part")))
    fails += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {'stream to disk':30s} -> {path.name} ({path.stat().st_size:,} bytes)")
    # same name again -> unique "(1)" suffix, first file untouched
    name2, path2 = core.fetch_file("goodkey01", dest_dir=td)
    path2 = pathlib.Path(path2)
    ok = path2.name == "My Report (1).docx" and path.read_bytes() == FILE
    fails += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {'duplicate name':30s} -> {path2.name}")
    # cancel in streaming mode leaves no partial file behind
    try:
        core.fetch_file("goodkey01", should_stop=lambda: True, dest_dir=td)
        ok = False
    except core.GrabError as e:
        ok = e.kind == "cancelled" and not list(pathlib.Path(td).glob("*.part"))
    fails += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {'cancel leaves no .part':30s} -> {ok}")
print(f"\n{'ALL PASSED' if not fails else str(fails)+' FAILED'}")
raise SystemExit(1 if fails else 0)
