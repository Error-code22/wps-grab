# WPS Grab

Paste a WPS / KDocs share link → get the actual document. **No WPS Office install, no account, no login.**

Built because someone sent a `.docx` as a WPS share link and the only official way to open it was a ~500 MB office suite.

## How it works

```
you paste  →  https://eu.wps.com/cms/docs/d/cbExampleKey0001?...
                    │
                    ▼  extract share key
             cbExampleKey0001
                    │
                    ▼  GET https://www.kdocs.cn/api/office/file/<key>/download
                    │  (Referer: https://www.kdocs.cn/l/<key>)   ← no login needed
                    ▼
             {"download_url": "https://alic-eur.ag.wps.com/api/object/..."}
                    │
                    ▼  download with progress, keep original filename
             Downloads\WPS Grab\FRONT PAGE ....docx   (40 KB, ~2 seconds)
```

The "please install our app" page is a funnel; the file was always one API call away.

## Use

1. Double-click **`WPS Grab.bat`** (uses `pythonw`, so no console window)
2. Paste one or more links (one per line)
3. **Grab files** — progress bar + colored log; files land in `Downloads\WPS Grab`
4. Wrong grab? **Cancel** works mid-download. **Open folder** jumps to the output.

## Requirements

- Python 3.10+ with `PyQt5` (`pip install PyQt5`)

## Tested link types

| Link | Status |
|---|---|
| `eu/ap/us.wps.com/cms/docs/d/<key>` (WhatsApp-style funnel link) | ✅ works |
| `www.kdocs.cn/l/<key>` (KDocs short link) | ✅ works |
| Dead / expired share (owner deleted) | ✅ handled — clear error, no crash |
| Garbage input / not a URL | ✅ handled — parse error, no crash |
| Owner disabled download | ✅ handled — server refuses, app shows why |

Live end-to-end tests: `python test_live.py` (hits real WPS servers).
Offline error-handling tests: `python test_errors.py` (fake server; locked, dead, view-only, rate-limited, HTML/captcha, timeout, cancel).

## Notes

- Original filenames come from `Content-Disposition` — saved exactly as shared
- Duplicate grabs auto-rename `name (1).docx`, `name (2).docx`
- Only works on links the owner allowed downloading; "view only" documents are server-side blocked
- Not affiliated with Kingsoft/WPS. For documents you're authorized to access.

## Project structure

```
wps-grab/
├── wps_core.py        # share link -> file, classified errors (no Qt)
├── wps_grab_gui.py    # PyQt5 UI
├── test_errors.py     # offline error-handling tests (fake server)
├── WPS Grab.bat       # launcher (no console flash)
├── test_live.py       # live end-to-end tests against real links
├── wps_test.py        # CLI probe/debug tool
├── wps_probe*.py      # reverse-engineering session artifacts (kept for reference)
└── README.md
```
