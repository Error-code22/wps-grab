"""WPS Grab — PyQt5 GUI.

Paste WPS/KDocs share links, get the actual documents.
No WPS app, no login. Core logic lives in wps_core.py.
"""

from __future__ import annotations

import html
import sys
from pathlib import Path

from PyQt5 import QtCore, QtGui, QtWidgets

from wps_core import GrabError, fetch_file, parse_key

APP_NAME = "WPS Grab"
APP_VERSION = "1.2"
DOWNLOADS_DIR = Path.home() / "Downloads" / "WPS Grab"
# ---------------------------------------------------------------- palette
DARK = {
    "bg": "#0f172a", "surface": "#1e293b", "surface2": "#273449",
    "border": "#334155", "text": "#e2e8f0", "muted": "#94a3b8",
    "accent": "#38bdf8", "accent_dark": "#0284c7", "success": "#34d399",
    "error": "#f87171", "input": "#16213a",
}


# ================================================================= core
class GrabWorker(QtCore.QThread):
    """Resolves and downloads each link; emits progress for the UI."""

    log = QtCore.pyqtSignal(str, str)          # (kind, message) kind: info|ok|err
    file_start = QtCore.pyqtSignal(str, int)   # (name, index)
    file_progress = QtCore.pyqtSignal(int)     # percent 0..100
    file_done = QtCore.pyqtSignal(str, str)    # (name, saved path)
    all_done = QtCore.pyqtSignal(int, int)     # (ok count, fail count)

    def __init__(self, links: list[str]):
        super().__init__()
        self.links = links
        self._stop = False

    def stop(self) -> None:
        self._stop = True

    def _log(self, kind: str, msg: str) -> None:
        self.log.emit(kind, msg)

    def run(self) -> None:
        ok = fail = 0
        DOWNLOADS_DIR.mkdir(parents=True, exist_ok=True)

        for i, raw in enumerate(self.links, 1):
            if self._stop:
                break
            raw = raw.strip()
            if not raw:
                continue
            try:
                key = parse_key(raw)
                self._log("info", f"[{i}] Resolving {key} …")
                name, path = fetch_file(
                    key,
                    on_start=lambda n, i=i: self.file_start.emit(n, i),
                    on_progress=self.file_progress.emit,
                    should_stop=lambda: self._stop,
                    dest_dir=DOWNLOADS_DIR)
                self.file_progress.emit(100)
                self.file_done.emit(name, str(path))
                self._log("ok", f"[{i}] Saved  {name}  ({path.stat().st_size:,} bytes)")
                ok += 1
            except GrabError as exc:
                self._log("err", f"[{i}] {exc}")
                if exc.detail and exc.kind not in ("bad_link", "cancelled"):
                    self._log("info", f"      raw reply: {exc.detail[:160]}")
                fail += 1
            except Exception as exc:  # noqa: BLE001 — never let one link kill the batch
                self._log("err", f"[{i}] Unexpected error: {type(exc).__name__}: {exc}")
                fail += 1

        self.all_done.emit(ok, fail)


# ================================================================= ui
class MainWindow(QtWidgets.QMainWindow):
    def __init__(self):
        super().__init__()
        self.worker: GrabWorker | None = None
        self.setWindowTitle(APP_NAME)
        self.resize(620, 560)
        self.setAcceptDrops(True)
        self._build()
        self._style()

    # ------------------------------------------------------- drag and drop
    def dragEnterEvent(self, event: QtGui.QDragEnterEvent) -> None:
        md = event.mimeData()
        if md.hasUrls() or md.hasText():
            event.acceptProposedAction()

    def dropEvent(self, event: QtGui.QDropEvent) -> None:
        md = event.mimeData()
        if md.hasUrls():
            text = "\n".join(u.toString() for u in md.urls() if u.isValid())
        else:
            text = md.text()
        if text.strip():
            existing = self.input.toPlainText().strip()
            self.input.setPlainText(f"{existing}\n{text.strip()}" if existing else text.strip())
        event.acceptProposedAction()

    # ------------------------------------------------------------ widgets
    def _build(self) -> None:
        central = QtWidgets.QWidget()
        self.setCentralWidget(central)
        root = QtWidgets.QVBoxLayout(central)
        root.setContentsMargins(24, 20, 24, 20)
        root.setSpacing(14)

        # header
        head = QtWidgets.QHBoxLayout()
        logo = QtWidgets.QLabel("⬇")
        logo.setObjectName("logo")
        logo.setFixedSize(44, 44)
        logo.setAlignment(QtCore.Qt.AlignCenter)
        head.addWidget(logo)
        col = QtWidgets.QVBoxLayout()
        col.setSpacing(0)
        t = QtWidgets.QLabel(APP_NAME)
        t.setObjectName("title")
        s = QtWidgets.QLabel("Paste a WPS/KDocs link → get the document. No app, no login.")
        s.setObjectName("subtitle")
        col.addWidget(t)
        col.addWidget(s)
        head.addLayout(col)
        head.addStretch(1)
        root.addLayout(head)

        # link input
        lbl = QtWidgets.QLabel("Share links (one per line)")
        lbl.setObjectName("fieldLabel")
        root.addWidget(lbl)
        self.input = QtWidgets.QPlainTextEdit()
        self.input.setPlaceholderText(
            "https://eu.wps.com/cms/docs/d/xxxxxxxx\nhttps://www.kdocs.cn/l/xxxxxxx")
        self.input.setFixedHeight(88)
        root.addWidget(self.input)

        # buttons row
        row = QtWidgets.QHBoxLayout()
        self.grab_btn = QtWidgets.QPushButton("  Grab files")
        self.grab_btn.setObjectName("primary")
        self.grab_btn.setIcon(self.style().standardIcon(
            QtWidgets.QStyle.SP_ArrowDown))
        self.grab_btn.clicked.connect(self.on_grab)
        self.cancel_btn = QtWidgets.QPushButton("Cancel")
        self.cancel_btn.setEnabled(False)
        self.cancel_btn.clicked.connect(self.on_cancel)
        self.open_btn = QtWidgets.QPushButton("Open folder")
        self.open_btn.clicked.connect(self.on_open)
        row.addWidget(self.grab_btn)
        row.addWidget(self.cancel_btn)
        row.addStretch(1)
        row.addWidget(self.open_btn)
        root.addLayout(row)

        # progress
        self.bar = QtWidgets.QProgressBar()
        self.bar.setTextVisible(False)
        self.bar.setFixedHeight(6)
        self.bar.setVisible(False)
        root.addWidget(self.bar)
        self.status = QtWidgets.QLabel("Ready.")
        self.status.setObjectName("status")
        root.addWidget(self.status)

        # log
        self.log_box = QtWidgets.QPlainTextEdit()
        self.log_box.setReadOnly(True)
        self.log_box.setObjectName("logBox")
        root.addWidget(self.log_box, 1)

    # ------------------------------------------------------------- style
    def _style(self) -> None:
        c = DARK
        self.setStyleSheet(f"""
            QMainWindow, QWidget {{ background: {c['bg']}; color: {c['text']};
                                   font-family: 'Segoe UI'; font-size: 10pt; }}
            #logo   {{ background: {c['accent_dark']}; border-radius: 10px;
                       font-size: 20px; color: white; }}
            #title    {{ font-size: 16pt; font-weight: 600; }}
            #subtitle {{ color: {c['muted']}; font-size: 9pt; }}
            #fieldLabel {{ color: {c['muted']}; }}
            QPlainTextEdit, QTextEdit {{
                background: {c['input']}; border: 1px solid {c['border']};
                border-radius: 8px; padding: 8px; color: {c['text']};
                selection-background-color: {c['accent_dark']}; }}
            #logBox {{ font-family: 'Consolas'; font-size: 9pt; }}
            QPushButton {{
                background: {c['surface2']}; border: 1px solid {c['border']};
                border-radius: 8px; padding: 9px 18px; color: {c['text']}; }}
            QPushButton:hover  {{ border-color: {c['accent']}; }}
            QPushButton:pressed {{ background: {c['surface']}; }}
            QPushButton:disabled {{ color: {c['muted']}; background: {c['surface']}; }}
            QPushButton#primary {{
                background: {c['accent_dark']}; border: none; color: white;
                font-weight: 600; }}
            QPushButton#primary:hover {{ background: {c['accent']}; }}
            QProgressBar {{ background: {c['surface']}; border-radius: 3px; }}
            QProgressBar::chunk {{ background: {c['accent']}; border-radius: 3px; }}
            #status {{ color: {c['muted']}; }}
            QScrollBar:vertical {{ background: transparent; width: 10px; }}
            QScrollBar::handle:vertical {{ background: {c['border']};
                                          border-radius: 5px; min-height: 30px; }}
            QScrollBar::add-line, QScrollBar::sub-line {{ height: 0; }}
        """)

    # ---------------------------------------------------------- handlers
    def _append_log(self, kind: str, msg: str) -> None:
        colors = {"info": DARK["muted"], "ok": DARK["success"], "err": DARK["error"]}
        self.log_box.appendHtml(
            f'<span style="color:{colors.get(kind, DARK["text"])}">'
            f'{html.escape(msg)}</span>')

    def on_grab(self) -> None:
        links = [ln.strip() for ln in self.input.toPlainText().splitlines() if ln.strip()]
        links = list(dict.fromkeys(links))
        if not links:
            self._append_log("err", "Paste at least one link first.")
            return
        self.log_box.clear()
        self.bar.setValue(0)
        self.bar.setVisible(True)
        self.status.setText("Working…")
        self.grab_btn.setEnabled(False)
        self.cancel_btn.setEnabled(True)
        self.worker = GrabWorker(links)
        self.worker.log.connect(self._append_log)
        self.worker.file_start.connect(
            lambda name, i: self.status.setText(f"[{i}] {name}"))
        self.worker.file_progress.connect(self.bar.setValue)
        self.worker.file_done.connect(
            lambda name, path: QtWidgets.QApplication.beep())
        self.worker.all_done.connect(self.on_done)
        self.worker.start()

    def on_cancel(self) -> None:
        if self.worker:
            self.worker.stop()
            self._append_log("info", "Cancelling after current step…")
        self.cancel_btn.setEnabled(False)

    def on_done(self, ok: int, fail: int) -> None:
        self.bar.setVisible(False)
        self.status.setText(f"Done — {ok} downloaded, {fail} failed."
                            if fail else f"Done — {ok} file(s) saved to  {DOWNLOADS_DIR}")
        self.grab_btn.setEnabled(True)
        self.cancel_btn.setEnabled(False)
        self.worker = None

    def on_open(self) -> None:
        DOWNLOADS_DIR.mkdir(parents=True, exist_ok=True)
        QtGui.QDesktopServices.openUrl(QtCore.QUrl.fromLocalFile(str(DOWNLOADS_DIR)))


def main() -> int:
    app = QtWidgets.QApplication(sys.argv)
    app.setApplicationName(APP_NAME)
    window = MainWindow()
    window.show()
    return app.exec_()


if __name__ == "__main__":
    raise SystemExit(main())
