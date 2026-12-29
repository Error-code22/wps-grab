@echo off
REM ============================================================
REM  WPS Grab - quick launcher
REM  Downloads a document from a WPS/KDocs share link.
REM  No WPS app, no account needed.
REM ============================================================
title WPS Grab
cd /d "%~dp0"

:loop
echo.
echo  ============================================
echo    WPS GRAB - paste a share link, get a file
echo  ============================================
echo.
set /p LINK="  Paste WPS/KDocs link (or right-click to paste): "

REM Skip empty input
if "%LINK%"=="" goto loop

echo.
python wps_test.py "%LINK%"
echo.
echo  --------------------------------------------
choice /c YN /m "  Grab another? [Y/N]"
if errorlevel 2 goto end
goto loop

:end
echo.
echo  Done. Files are saved in this folder.
pause
