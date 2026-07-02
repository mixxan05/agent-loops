# =====================================================================
#  Agent Loop — Demo-Setup
#
#  Baut ein frisches Demo-Projekt (Standard: <toolkit>\demo-run), Git-Repo
#  inklusive, installiert das Toolkit hinein (testet also den Installer mit)
#  und verdrahtet Mock-Agent, Demo-Gates und Demo-Backlog.
#
#    .\demo\setup-demo.ps1 [-Ziel <pfad>] [-Force]
#
#  Danach:  loop-on + run-loop — komplett tokenfrei.
# =====================================================================
param(
    [string]$Ziel = "",
    [switch]$Force
)
$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Toolkit = Split-Path $PSScriptRoot -Parent

if ($Ziel -eq "") { $Ziel = Join-Path $Toolkit "demo-run" }

if (Test-Path $Ziel) {
    if (-not $Force) {
        Write-Output "FEHLER: '$Ziel' existiert bereits. Mit -Force neu aufbauen."
        exit 5
    }
    Remove-Item -LiteralPath $Ziel -Recurse -Force -Confirm:$false
}
New-Item -ItemType Directory $Ziel | Out-Null

# 1) Demo-Projekt kopieren + Git initialisieren
Copy-Item (Join-Path $PSScriptRoot "projekt\app") (Join-Path $Ziel "app") -Recurse
cmd /c ("git -C `"" + $Ziel + "`" init -q 2>&1") | Out-Null
cmd /c ("git -C `"" + $Ziel + "`" add -A 2>&1") | Out-Null
cmd /c ("git -C `"" + $Ziel + "`" -c user.email=demo@loop -c user.name=demo commit -qm `"Demo-Projekt initial`" 2>&1") | Out-Null

# 2) Toolkit installieren (mit Claude-Code-Extras, damit stop-gate testbar ist)
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Toolkit "install.ps1") -Target $Ziel -Agent claude-code
if ($LASTEXITCODE -ne 0) { Write-Output "FEHLER: Installer scheiterte (Exit $LASTEXITCODE)."; exit 5 }

# 3) Demo-Verdrahtung: Mock-Agent, Demo-Gates, Demo-Backlog
$zielLoop = Join-Path $Ziel "loop"
Copy-Item (Join-Path $PSScriptRoot "mock-agent.ps1") (Join-Path $zielLoop "mock-agent.ps1")
Copy-Item (Join-Path $PSScriptRoot "projekt\gates-demo.ps1") (Join-Path $zielLoop "gates.ps1") -Force
Copy-Item (Join-Path $PSScriptRoot "projekt\gates-demo.sh")  (Join-Path $zielLoop "gates.sh") -Force
Copy-Item (Join-Path $PSScriptRoot "tasks-demo.md") (Join-Path $zielLoop "tasks\todo.md") -Force

$cfgPfad = Join-Path $zielLoop "loop.config.json"
$cfg = [System.IO.File]::ReadAllText($cfgPfad, $Utf8NoBom)
# Instanz-Overload (input, replacement, count) — die statische Variante mit
# ", 1" wäre RegexOptions.IgnoreCase, kein Count.
$cfg = ([regex]'("agent"\s*:\s*")[^"]*(")').Replace($cfg, '${1}mock${2}', 1)
[System.IO.File]::WriteAllText($cfgPfad, $cfg, $Utf8NoBom)

cmd /c ("git -C `"" + $Ziel + "`" add -A 2>&1") | Out-Null
cmd /c ("git -C `"" + $Ziel + "`" -c user.email=demo@loop -c user.name=demo commit -qm `"Agent Loop installiert (Demo-Verdrahtung)`" 2>&1") | Out-Null

Write-Output ""
Write-Output "Demo bereit unter: $Ziel  (Agent: mock, Loop: AUS)"
Write-Output "  1) Einschalten:  $zielLoop\loop-on.cmd"
Write-Output "  2) Loop starten: powershell -NoProfile -ExecutionPolicy Bypass -File `"$zielLoop\run-loop.ps1`" -ProjectDir `"$Ziel`""
Write-Output "  Erwartung: T-001 verifiziert, T-002 nach Gate-Feedback verifiziert, T-003 eskaliert."
exit 0
