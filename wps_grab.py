#!/usr/bin/env python3
"""WPS Grab CLI — stdlib only (no PyQt5, no pip installs needed).

Usage:
    python wps_grab.py <link> [<link> ...] [-o OUTPUT_DIR]
    python wps_grab.py -o ~/Downloads/WPS < links.txt

Each link is resolved with the same public API the GUI uses and saved to
OUTPUT_DIR (default: ~/Downloads/WPS Grab). Exit code 0 if every link saved.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

from wps_core import GrabError, fetch_file, parse_key

DEFAULT_OUT = Path.home() / "Downloads" / "WPS Grab"


def main(argv: list[str] | None = None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        sys.stderr.reconfigure(encoding="utf-8", errors="replace")

    parser = argparse.ArgumentParser(
        prog="wps_grab",
        description="Download documents from WPS/KDocs share links "
                    "without the WPS app or an account.")
    parser.add_argument("links", nargs="*",
                        help="share links (if none given, read from stdin)")
    parser.add_argument("-o", "--out", default=str(DEFAULT_OUT),
                        help="output folder (default: %(default)s)")
    parser.add_argument("--timeout", type=float, default=30.0,
                        help="API timeout in seconds (default: %(default)s)")
    args = parser.parse_args(argv)

    links = [ln.strip() for ln in args.links if ln.strip()]
    if not links and not sys.stdin.isatty():
        links = [ln.strip() for ln in sys.stdin if ln.strip()]
    # Drop duplicates while keeping the first occurrence's order.
    links = list(dict.fromkeys(links))
    if not links:
        parser.print_usage(sys.stderr)
        print("error: no links given", file=sys.stderr)
        return 2

    out_dir = Path(args.out).expanduser()
    ok = fail = 0
    for i, raw in enumerate(links, 1):
        try:
            key = parse_key(raw)
            print(f"[{i}/{len(links)}] {key} ...", flush=True)
            name, path = fetch_file(key, api_timeout=args.timeout, dest_dir=out_dir)
            print(f"  saved: {path}  ({path.stat().st_size:,} bytes)")
            ok += 1
        except GrabError as exc:
            print(f"  failed [{exc.kind}]: {exc}", file=sys.stderr)
            fail += 1
    print(f"Done: {ok} saved, {fail} failed -> {out_dir}")
    return 0 if fail == 0 else 1


if __name__ == "__main__":
    raise SystemExit(main())
