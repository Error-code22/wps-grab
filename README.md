# WPS Grab

[![tests](https://github.com/Error-code22/wps-grab/actions/workflows/tests.yml/badge.svg)](https://github.com/Error-code22/wps-grab/actions/workflows/tests.yml)
[![license: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue.svg)](LICENSE)
[![python 3.10+](https://img.shields.io/badge/python-3.10%2B-3776AB.svg?logo=python&logoColor=white)](https://www.python.org)
[![Android APK](https://img.shields.io/badge/Android-APK-3DDC84.svg?logo=android&logoColor=white)](https://github.com/Error-code22/wps-grab/releases/latest)

**Paste a WPS / KDocs share link → get the actual document. No WPS Office install, no account, no login.**

Someone sends you a `.docx` as a WPS share link and the page only offers a ~500 MB office suite. WPS Grab fetches the file directly — usually in about two seconds.

![WPS Grab screenshot](docs/screenshot.png)

## Why it works

Every WPS/KDocs share link carries a share key. The public download API returns a short-lived direct URL for that key — no cookies, no login, just the share page as `Referer`:

```text
you paste  https://eu.wps.com/cms/docs/d/<key>?...
                │  extract share key
                ▼
GET https://www.kdocs.cn/api/office/file/<key>/download
    Referer: https://www.kdocs.cn/l/<key>
                │  → {"download_url": "https://.../api/object/..."}
                ▼
GET <download_url>  →  original file + original filename (Content-Disposition)
```

The "please install our app" page is just a funnel — the file was always one API call away.

## Usage

### GUI (Windows / Linux / macOS)

```bash
pip install -r requirements.txt
python wps_grab_gui.py
```

Or double-click **`WPS Grab.bat`** on Windows (uses `pythonw`, so no console window).

Paste one or more links (one per line) and press **Grab files** — or drag and drop links onto the window. Files are saved to `Downloads/WPS Grab`; **Open folder** takes you there.

### CLI — stdlib only

No dependencies beyond Python 3.10+:

```bash
python wps_grab.py https://eu.wps.com/cms/docs/d/<key>
python wps_grab.py -o ~/Documents link1 link2
python wps_grab.py -o ./out < links.txt
```

### Android app (APK)

Download the latest **`wps-grab-android.apk`** from [Releases](https://github.com/Error-code22/wps-grab/releases/latest) and install it. The app registers itself as a handler for WPS/KDocs links and as a share target:

- **Open with:** opening a WPS link (WhatsApp → "Open in browser", Gmail, Chrome, …) offers **WPS Grab** in the *Open with* chooser next to your browser and WPS Office.
- **Previews inside the app:** `.docx`, `.xlsx`, `.pptx`, `.txt`/`.csv` and images are shown directly — a light text preview extracted on-device, no WPS app and no upload anywhere. Other formats (PDF, zip, …) get a one-tap **Open with…** chooser.
- **Keep or pass it on:** **Save to Downloads** writes the original file to `Downloads/WPS Grab`; **Share** sends it to any other app; **Open with…** hands it to WPS, Chrome, a PDF viewer, etc.
- It also accepts **Share → WPS Grab** from WhatsApp or any other app.

**First time on Android 12+:** Android only lets *verified* apps open web links automatically, and verifying `wps.com` / `kdocs.cn` requires a file hosted by WPS. If a link still opens in the browser, go to **Settings → Apps → WPS Grab → Open by default** and allow/add the WPS links there (the exact wording varies by phone). After that, WPS links open straight in WPS Grab. Sharing a link to WPS Grab works without any setting.

Build it yourself (Flutter 3.50+):

```bash
cd mobile/app
flutter pub get
flutter test                    # 27 offline tests, fake server
flutter build apk --release     # -> build/app/outputs/flutter-apk/app-release.apk
```

The APK in Releases is signed with the default Flutter debug key — fine for sideloading your own copy; use your own keystore if you redistribute it.

### Android without installing an app (Termux)

The CLI runs as-is under Termux. To get a *share sheet → saved file* flow on your phone:

```bash
pkg install python
termux-setup-storage
git clone https://github.com/Error-code22/wps-grab ~/wps-grab
mkdir -p ~/.termux
cp ~/wps-grab/mobile/termux-url-opener ~/.termux/termux-url-opener
chmod +x ~/.termux/termux-url-opener
```

Then share a WPS link from WhatsApp (or any app) → **Share → Termux**. The document lands in your `Downloads` folder.

## Error handling

Errors are classified, so the app tells you *why* a link failed instead of "something went wrong":

| Kind | Meaning |
|---|---|
| `bad_link` | not a share link / garbage input |
| `no_download` | owner disabled downloading (view-only) |
| `locked` | login/password required, owner restricted access, or signed URL expired |
| `not_found` | deleted file / cancelled share |
| `rate_limited` | WPS is throttling — wait a minute |
| `server` | WPS server error (5xx) |
| `network` | timeout, no connection, interrupted download |
| `bad_response` | got an HTML login/captcha page instead of data |
| `cancelled` | you cancelled it |

Downloads stream to `<name>.part` and are renamed atomically when complete — a 1 GB file never sits in RAM.

## Tests

```bash
python test_errors.py      # offline, fake server, no internet needed
```

Covers every error kind above plus stream-to-disk, duplicate names and cancellation. CI runs it on Python 3.10, 3.12 and 3.13.

Android core + widget tests (same fake-server approach, no internet):

```bash
cd mobile/app
flutter test
```

Live check against a real link (the owner must allow downloading):

```bash
WPS_TEST_LINK="https://www.kdocs.cn/l/<your-share-key>" python test_live.py
```

## Project layout

```text
wps_core.py               # share link -> file, classified errors (stdlib only, no Qt)
wps_grab.py               # CLI (stdlib only)
wps_grab_gui.py           # PyQt5 desktop UI
test_errors.py            # offline error-handling tests (fake server)
test_live.py              # opt-in live test (WPS_TEST_LINK env var)
WPS Grab.bat              # Windows GUI launcher
mobile/app/               # Flutter Android app (link handler + in-app preview)
mobile/termux-url-opener  # share-sheet target for Termux (no APK needed)
docs/screenshot.png       # README screenshot
```

## Limitations & disclaimer

- Only works on links whose owner allowed downloading. View-only or restricted shares are refused server-side — this tool does not bypass logins, passwords, captchas or permissions.
- The download API is undocumented and may change at any time. If it breaks, `test_live.py` shows which step failed.
- Not affiliated with or endorsed by Kingsoft / WPS.
- Use only for documents you are authorized to access.

## License

[GPL-3.0](LICENSE). The GUI uses PyQt5, which is GPL-3.0; the core and CLI are stdlib-only.
