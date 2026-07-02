@echo off
rem Agent Loop ausschalten (per Doppelklick) - das ist der Standardzustand
set "FLAG=%~dp0state\loop.enabled"
if exist "%FLAG%" del /q "%FLAG%"
echo.
echo   ==========================================
echo     Agent Loop: AUS  (Standard)
echo     Einschalten: loop-on.cmd
echo   ==========================================
echo.
timeout /t 4 >nul 2>&1
