@echo off
title WPS Grab
cd /d "%~dp0"

REM Use pythonw (no console window) if available, otherwise python
where pythonw >nul 2>&1
if %errorlevel%==0 (
    start "" pythonw wps_grab_gui.py
) else (
    start "" python wps_grab_gui.py
)
