"""Zero-dependency probe for WPS / KDocs share links.

Paste a share link and it reports what is retrievable without the WPS app:
link parsing, the public kdocs download API, and the direct file check.

Usage:
    python wps_test.py <link>
    python wps_test.py            (then paste the link when asked)
"""

from __future__ import annotations

import json
import re
import sys
import urllib.error
import urllib.request
from urllib.parse import unquote, urlparse

UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0 Safari/537.36"
)


# --------------------------------------------------------------------------
# 1. Link parsing: every known funnel/short format -> (host_kind, share key)
# --------------------------------------------------------------------------

def parse_link(raw: str) -> tuple[str, str]:
    raw = raw.strip()
    parsed = urlparse(raw)
    host = (parsed.hostname or "").lower()
    path = parsed.path.strip("/")
    segments = [seg for seg in path.split("/") if seg]

    # Drop tracking junk like cms/docs/d, view/l, view/doc
    key = ""
    if segments and segments[-1]:
        key = segments[-1]
    # strip query remnants glued into the key, e.g. "abc123?fn=x.pdf"
    key = key.split("?")[0]
    key = unquote(key)

    if not re.fullmatch(r"[A-Za-z0-9_-]{5,}", key):
        raise ValueError(f"Could not extract a share key from: {raw}")

    if "kdocs.cn" in host:
        kind = "kdocs"
    elif "wps.com" in host or "wps.cn" in host:
        kind = "wps"
    else:
        kind = "unknown"
    return kind, key


def viewer_url(kind: str, key: str) -> str:
    """The /l/ viewer URL — the one that is not an install-funnel page."""
    if kind == "kdocs":
        return f"https://www.kdocs.cn/l/{key}"
    return f"https://ap.wps.com/l/{key}"


# --------------------------------------------------------------------------
# 2. The public kdocs download API (no login, needs the share-page Referer)
# --------------------------------------------------------------------------

def http_get(url: str, referer: str | None = None, headers: dict | None = None):
    hdrs = {"User-Agent": UA, "Accept": "*/*"}
    if referer:
        hdrs["Referer"] = referer
    if headers:
        hdrs.update(headers)
    req = urllib.request.Request(url, headers=hdrs)
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.status, dict(resp.headers), resp.read()


def try_kdocs_api(key: str) -> None:
    api = f"https://www.kdocs.cn/api/office/file/{key}/download"
    referer = f"https://www.kdocs.cn/view/l/{key}"
    print(f"\n[2] Calling public API:  GET {api}")
    try:
        status, headers, body = http_get(api, referer=referer)
    except urllib.error.HTTPError as exc:
        print(f"    HTTP {exc.code} — API refused (owner may block download, or link type differs)")
        print(f"    body: {exc.read()[:300]!r}")
        return
    except Exception as exc:  # noqa: BLE001 — diagnostics tool
        print(f"    request failed: {exc}")
        return

    text = body.decode("utf-8", "replace")
    print(f"    HTTP {status}, content-type: {headers.get('Content-Type')}")
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        print(f"    non-JSON response, first 300 chars:\n    {text[:300]!r}")
        return

    print(f"    JSON keys: {sorted(data.keys())}")
    download_url = data.get("download_url") or data.get("url")
    if not download_url:
        print(f"    no download_url in response: {json.dumps(data)[:400]}")
        return

    print(f"    download_url: {download_url[:120]}...")
    probe_direct(download_url, referer)


def probe_direct(url: str, referer: str | None) -> None:
    print("\n[3] Probing the direct file URL (first bytes)…")
    try:
        status, headers, body = http_get(url, referer=referer)
    except urllib.error.HTTPError as exc:
        print(f"    HTTP {exc.code} — direct download refused")
        return
    except Exception as exc:  # noqa: BLE001
        print(f"    request failed: {exc}")
        return

    ctype = headers.get("Content-Type", "?")
    size = headers.get("Content-Length", "?")
    disposition = headers.get("Content-Disposition", "")
    print(f"    HTTP {status}")
    print(f"    content-type: {ctype}")
    print(f"    size: {size} bytes")
    print(f"    disposition: {disposition or '(none)'}")
    print(f"    magic bytes: {body[:16]!r}")
    if "pdf" in ctype or body[:5] == b"%PDF-":
        print("    -> looks like a real PDF ✔")
    elif "zip" in ctype or body[:2] == b"PK":
        print("    -> looks like a real Office/zip file ✔ (docx/xlsx/pptx are zip containers)")


# --------------------------------------------------------------------------
# 3. Fallback diagnostics: fetch the viewer page, look for embedded state
# --------------------------------------------------------------------------

def try_viewer_page(kind: str, key: str) -> None:
    url = viewer_url(kind, key)
    print(f"\n[1b] Fetching viewer page: {url}")
    try:
        status, headers, body = http_get(url)
    except urllib.error.HTTPError as exc:
        print(f"    HTTP {exc.code}")
        return
    except Exception as exc:  # noqa: BLE001
        print(f"    request failed: {exc}")
        return

    html = body.decode("utf-8", "replace")
    print(f"    HTTP {status}, {len(html)} chars of HTML")
    title = re.search(r"<title>(.*?)</title>", html, re.S)
    if title:
        print(f"    title: {title.group(1).strip()[:100]}")
    # WPS pages often embed JSON state with file metadata
    for marker in ("__INITIAL_STATE__", "window.g_data", "fileinfo", "applyForAuth", "download_url"):
        hits = html.count(marker)
        if hits:
            print(f"    found {hits}x {marker!r} in page")


def main() -> int:
    if len(sys.argv) > 1:
        raw = " ".join(sys.argv[1:])
    else:
        raw = input("Paste the share link: ")

    print(f"\n[1] Parsing: {raw}")
    try:
        kind, key = parse_link(raw)
    except ValueError as exc:
        print(f"    {exc}")
        return 1
    print(f"    kind={kind}  key={key}")
    print(f"    viewer URL (no install prompt): {viewer_url(kind, key)}")

    if kind == "kdocs":
        try_kdocs_api(key)
    else:
        print("\n[2] wps.com international link — public API path unknown,")
        print("    falling back to viewer-page diagnostics.")
        try_viewer_page(kind, key)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
