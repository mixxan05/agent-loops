@echo off
rem Agent Loop einschalten (per Doppelklick)
set "STATE=%~dp0state"
if not exist "%STATE%" mkdir "%STATE%"
>"%STATE%\loop.enabled" echo aktiviert am %date% %time%
echo.
echo   ==========================================
echo     Agent Loop: AN
echo     Ausschalten: loop-off.cmd
echo   ==========================================
echo.
timeout /t 4 >nul 2>&1
