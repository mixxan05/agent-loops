@echo off
setlocal
cd /d "%~dp0"
start "Agent Loop Control Center" powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AgentLoopControlCenter.ps1" %*
endlocal
