"""WPS Grab core: share-link -> file bytes, with classified errors. No Qt here."""

from __future__ import annotations

import json
import os
import re
import socket
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

API_BASE = "https://www.kdocs.cn"   # tests point this at a local fake server
UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/131.0 Safari/537.36")


class GrabError(Exception):
    """kind: bad_link | not_found | locked | rate_limited | server | network
             | no_download | bad_response | cancelled"""

    def __init__(self, kind: str, message: str, detail: str = ""):
        super().__init__(message)
        self.kind = kind
        self.detail = detail   # raw server text, so real WPS replies can be learned from


def parse_key(raw: str) -> str:
    raw = raw.strip()
    parts = urllib.parse.urlparse(raw)
    segs = [s for s in parts.path.strip("/").split("/") if s]
    key = urllib.parse.unquote(segs[-1]).split("?")[0] if segs else ""
    if not re.fullmatch(r"[A-Za-z0-9_-]{5,}", key):
        raise GrabError("bad_link", "Not a valid share link", raw[:80])
    return key


def filename_from_headers(headers) -> str | None:
    cd = headers.get("Content-Disposition", "") or ""
    m = re.search(r"filename\*=utf-8''([^;]+)", cd, re.I)
    if m:
        return urllib.parse.unquote(m.group(1))
    m = re.search(r'filename="?([^";]+)"?', cd, re.I)
    return urllib.parse.unquote(m.group(1)) if m else None


def _server_message(text: str) -> str:
    """Pull a human message out of a JSON error body, else a short raw snippet."""
    try:
        obj = json.loads(text)
        if isinstance(obj, dict):
            for k in ("msg", "message", "errmsg", "error", "result"):
                if obj.get(k):
                    return str(obj[k])[:200]
    except ValueError:
        pass
    return re.sub(r"\s+", " ", text).strip()[:200]


def _classify_http(code: int, body: str) -> GrabError:
    note = _server_message(body)
    suffix = f" (server said: {note})" if note else ""
    if code in (404, 410):
        return GrabError("not_found", "Link is dead: the file was deleted or "
                         "the share was cancelled" + suffix, body[:500])
    if code in (401, 403):
        return GrabError("locked", "Link is locked: it needs a login/password, "
                         "or the owner restricted access or downloading" + suffix,
                         body[:500])
    if code == 429:
        return GrabError("rate_limited", "WPS is rate-limiting us, "
                         "wait a minute and retry" + suffix, body[:500])
    if code >= 500:
        return GrabError("server", f"WPS server error (HTTP {code}), "
                         "try again later" + suffix, body[:500])
    return GrabError("bad_response", f"Unexpected HTTP {code}" + suffix, body[:500])


def _open(req: urllib.request.Request, timeout: float):
    try:
        return urllib.request.urlopen(req, timeout=timeout)
    except urllib.error.HTTPError as exc:
        try:
            body = exc.read(2000).decode("utf-8", "replace")
        except Exception:  # noqa: BLE001
            body = ""
        raise _classify_http(exc.code, body) from None
    except (socket.timeout, TimeoutError):
        raise GrabError("network", "Timed out talking to WPS") from None
    except urllib.error.URLError as exc:
        raise GrabError("network", "Can't reach WPS, check your internet "
                        f"connection ({exc.reason})") from None


def _safe_filename(name: str, fallback: str) -> str:
    """Filesystem-safe name (Windows-invalid chars replaced, kept to 150 chars)."""
    clean = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", name).strip().rstrip(".")
    if not clean or clean in (".", ".."):
        clean = fallback
    return clean[:150]


def _unique_path(dest_dir: Path, safe: str) -> Path:
    """dest_dir/safe, or 'safe (1).ext', 'safe (2).ext', ... if it exists."""
    out = dest_dir / safe
    n = 1
    while out.exists():
        out = dest_dir / f"{Path(safe).stem} ({n}){Path(safe).suffix}"
        n += 1
    return out


def fetch_file(key: str, on_start=None, on_progress=None, should_stop=None,
               api_timeout: float = 30, dl_timeout: float = 120, dest_dir=None):
    """Download one shared file. Raises GrabError with a specific kind.

    Returns (filename, bytes) by default, or (filename, Path) when dest_dir is
    given — then the file is streamed to '<name>.part' and renamed atomically
    when complete, so large files never sit in memory.
    """
    stop = should_stop or (lambda: False)
    referer = f"{API_BASE}/l/{key}"
    hdrs = {"User-Agent": UA, "Referer": referer}

    with _open(urllib.request.Request(f"{API_BASE}/api/office/file/{key}/download",
                                      headers=hdrs), api_timeout) as resp:
        raw = resp.read().decode("utf-8", "replace")
    try:
        data = json.loads(raw)
    except ValueError:
        raise GrabError("bad_response", "WPS returned a web page instead of data "
                        "(probably a login or captcha page)", raw[:500]) from None

    direct = data.get("download_url") if isinstance(data, dict) else ""
    if not direct:
        raise GrabError("no_download", "WPS gave no download URL: the owner "
                        "probably disabled downloading (view-only) or the link "
                        "is protected" +
                        (f" (server said: {_server_message(raw)})"
                         if _server_message(raw).lower() not in ("", "ok") else ""),
                        raw[:500])

    with _open(urllib.request.Request(direct, headers=hdrs), dl_timeout) as resp:
        ctype = (resp.headers.get("Content-Type") or "").lower()
        if ctype.startswith("text/html"):
            raise GrabError("bad_response", "Download URL returned a web page, not "
                            "a file (expired link?)", resp.read(500).decode("utf-8", "replace"))
        name = filename_from_headers(resp.headers) or f"wps_{key}.bin"
        total = int(resp.headers.get("Content-Length") or 0)
        if on_start:
            on_start(name)

        out_path = tmp_path = fh = None
        if dest_dir is not None:
            dest_dir = Path(dest_dir)
            dest_dir.mkdir(parents=True, exist_ok=True)
            out_path = _unique_path(dest_dir, _safe_filename(name, f"wps_{key}.bin"))
            tmp_path = out_path.with_name(out_path.name + ".part")
            fh = open(tmp_path, "wb")

        chunks, got = [], 0
        try:
            while True:
                if stop():
                    raise GrabError("cancelled", "Cancelled")
                try:
                    chunk = resp.read(65536)
                except (socket.timeout, TimeoutError, OSError) as exc:
                    raise GrabError("network", f"Download interrupted ({exc})") from None
                if not chunk:
                    break
                if fh is not None:
                    fh.write(chunk)
                else:
                    chunks.append(chunk)
                got += len(chunk)
                if on_progress and total:
                    on_progress(int(got * 100 / total))
            if total and got != total:
                raise GrabError("network", f"Download incomplete: got {got:,} of "
                                f"{total:,} bytes")
        except BaseException:
            if fh is not None:
                fh.close()
                fh = None
                try:
                    tmp_path.unlink()
                except OSError:
                    pass
            raise

        if fh is not None:
            fh.close()
            os.replace(tmp_path, out_path)
            return name, out_path

    return name, b"".join(chunks)
