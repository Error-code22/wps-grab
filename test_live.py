"""Live end-to-end test of GrabWorker's core logic (no GUI needed).

Run:  python test_live.py
"""

from __future__ import annotations

import json
import re
import sys
import urllib.parse
import urllib.request

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0 Safari/537.36"
)

LINKS = {
    "real (wps.com funnel link)": "https://eu.wps.com/cms/docs/d/cbExampleKey0001?lg=en-US&refer=whatsapp",
    "real (kdocs short link)": "https://www.kdocs.cn/l/cbExampleKey0002",
    "dead (random key)": "https://www.kdocs.cn/l/cbExampleKey0007",
    "garbage (not a url)": "hello world not a link",
    "empty": "",
}


def parse_key(raw: str) -> str:
    raw = raw.strip()
    parts = urllib.parse.urlparse(raw)
    segs = [s for s in parts.path.strip("/").split("/") if s]
    key = urllib.parse.unquote(segs[-1]).split("?")[0] if segs else ""
    if not re.fullmatch(r"[A-Za-z0-9_-]{5,}", key):
        raise ValueError(f"not a valid share link")
    return key


def grab(raw: str) -> tuple[str, int]:
    """Returns (filename, bytes) — mirrors GrabWorker.run() exactly."""
    key = parse_key(raw)
    api = f"https://www.kdocs.cn/api/office/file/{key}/download"
    req = urllib.request.Request(api, headers={
        "User-Agent": UA, "Referer": f"https://www.kdocs.cn/l/{key}"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = json.loads(resp.read().decode("utf-8", "replace"))
    direct = data.get("download_url") or ""
    if not direct:
        raise RuntimeError(f"no download_url: {json.dumps(data)[:120]}")
    req2 = urllib.request.Request(direct, headers={
        "User-Agent": UA, "Referer": f"https://www.kdocs.cn/l/{key}"})
    with urllib.request.urlopen(req2, timeout=60) as resp:
        cd = resp.headers.get("Content-Disposition", "")
        m = (re.search(r"filename\*=utf-8''([^;]+)", cd, re.I)
             or re.search(r'filename="?([^";]+)"?', cd, re.I))
        name = urllib.parse.unquote(m.group(1)) if m else f"wps_{key}.bin"
        body = resp.read()
    return name, len(body)


print("=== live end-to-end test of grab() logic ===\n")
for label, raw in LINKS.items():
    try:
        name, size = grab(raw)
        print(f"OK    {label:38s} -> {name}  ({size:,} bytes)")
    except urllib.error.HTTPError as exc:
        print(f"FAIL  {label:38s} -> HTTP {exc.code} (owner disabled download or link invalid)")
    except ValueError as exc:
        print(f"FAIL  {label:38s} -> parse error: {exc}")
    except Exception as exc:  # noqa: BLE001
        print(f"FAIL  {label:38s} -> {type(exc).__name__}: {exc}")
