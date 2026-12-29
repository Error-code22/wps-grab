"""Live end-to-end test against real WPS/KDocs share links.

Usage (PowerShell):
    $env:WPS_TEST_LINK = "https://www.kdocs.cn/l/<your-share-key>"
    python test_live.py

Usage (bash):
    WPS_TEST_LINK="https://www.kdocs.cn/l/<your-share-key>" python test_live.py

WPS_TEST_LINK may hold several links, one per line. No share keys are
shipped with this repo; use a link whose owner allows downloading.
"""

from __future__ import annotations

import os
import sys
import tempfile
from pathlib import Path

import wps_core as core

sys.stdout.reconfigure(encoding="utf-8", errors="replace")


def main() -> int:
    raw = os.environ.get("WPS_TEST_LINK", "").strip()
    links = [ln.strip() for ln in raw.splitlines() if ln.strip()]
    if not links:
        print("Set WPS_TEST_LINK to one or more live share links, then re-run.")
        return 0

    ok = fail = 0
    for raw in links:
        try:
            key = core.parse_key(raw)
            with tempfile.TemporaryDirectory() as td:
                name, path = core.fetch_file(key, dest_dir=td)
                size = Path(path).stat().st_size
            print(f"OK    {key} -> {name}  ({size:,} bytes)")
            ok += 1
        except core.GrabError as exc:
            print(f"FAIL  {raw[:60]} -> [{exc.kind}] {exc}")
            fail += 1
    print(f"\n{ok} ok, {fail} failed")
    return 0 if fail == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
