@echo off
setlocal
cd /d "%~dp0"
set "RUST_UI=%~dp0..\..\rust\target\release\agent-loop-control-center.exe"
if exist "%RUST_UI%" (
  start "Agent Loop Control Center" "%RUST_UI%" %*
) else (
  start "Agent Loop Control Center" powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0AgentLoopControlCenter.ps1" %*
)
endlocal
