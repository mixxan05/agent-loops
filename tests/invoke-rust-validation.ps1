param(
    [switch]$SkipBuild
)
$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Repo = Split-Path $PSScriptRoot -Parent
$RustDir = Join-Path $Repo "rust"
$Target = Join-Path $Repo "demo-rust-run"
$env:PATH = "C:\ProgramData\mingw64\mingw64\bin;$env:USERPROFILE\.cargo\bin;$env:PATH"

function Step([string]$Name) { Write-Output ""; Write-Output "== $Name ==" }
function Require([bool]$Condition, [string]$Message) {
    if (-not $Condition) { Write-Output "FEHLER: $Message"; exit 1 }
}

if (-not $SkipBuild) {
    Step "Rust Release-Build"
    & cargo build --release --manifest-path (Join-Path $RustDir "Cargo.toml")
    Require ($LASTEXITCODE -eq 0) "cargo build --release"
}

$Cli = Join-Path $RustDir "target\release\agent-loop.exe"
$Ui = Join-Path $RustDir "target\release\agent-loop-control-center.exe"
Require (Test-Path $Cli) "agent-loop.exe fehlt"
Require (Test-Path $Ui) "agent-loop-control-center.exe fehlt"

Step "Rust Selftests"
& $Cli selftest
Require ($LASTEXITCODE -eq 0) "agent-loop selftest"
& $Ui --selftest
Require ($LASTEXITCODE -eq 0) "control-center selftest"

Step "Fehlerfall: Installation ohne Ziel"
$installOhneZiel = & $Cli install 2>&1 | Out-String
Require ($LASTEXITCODE -eq 2) "install ohne --target muss Exit 2 liefern"
Require ($installOhneZiel.Contains("install erfordert --target")) "install ohne --target ohne klare Fehlermeldung"

Step "Frisches Rust-Demo projekt"
if (Test-Path $Target) { Remove-Item -LiteralPath $Target -Recurse -Force -Confirm:$false }
New-Item -ItemType Directory $Target | Out-Null
Copy-Item (Join-Path $Repo "demo\projekt\app") (Join-Path $Target "app") -Recurse
& git -C $Target init -q | Out-Null
& git -C $Target add -A | Out-Null
& git -C $Target -c user.email=demo@loop -c user.name=demo commit -qm "Demo-Projekt initial" | Out-Null
Require ($LASTEXITCODE -eq 0) "Demo-Git-Initialcommit"

Step "Rust Installer"
& $Cli install --target $Target --agent claude-code --toolkit-root $Repo
Require ($LASTEXITCODE -eq 0) "Rust-Installer Exit $LASTEXITCODE"
Require (Test-Path (Join-Path $Target "loop\loop.config.json")) "loop.config.json fehlt"
Require (Test-Path (Join-Path $Target "AGENTS.md")) "AGENTS.md fehlt"
Require (Test-Path (Join-Path $Target ".claude\settings.json")) "Claude settings fehlen"

Step "Fehlerfall: Loop ausgeschaltet"
$ausOutput = & $Cli run --project-dir $Target 2>&1 | Out-String
Require ($LASTEXITCODE -eq 3) "ausgeschalteter Loop muss Exit 3 liefern"
Require ($ausOutput.Contains("Agent Loop ist AUS")) "ausgeschalteter Loop ohne erwartete Meldung"

Step "Fehlerfall: schreibgeschuetzte .gitignore"
$EdgeTarget = Join-Path $Repo "demo-rust-edge"
if (Test-Path $EdgeTarget) { Remove-Item -LiteralPath $EdgeTarget -Recurse -Force -Confirm:$false }
New-Item -ItemType Directory $EdgeTarget | Out-Null
& git -C $EdgeTarget init -q | Out-Null
[System.IO.File]::WriteAllText((Join-Path $EdgeTarget ".gitkeep"), "", $Utf8NoBom)
& git -C $EdgeTarget add -A | Out-Null
& git -C $EdgeTarget -c user.email=demo@loop -c user.name=demo commit -qm "Edge initial" | Out-Null
$edgeGitignore = Join-Path $EdgeTarget ".gitignore"
[System.IO.File]::WriteAllText($edgeGitignore, "# locked`n", $Utf8NoBom)
[System.IO.File]::SetAttributes($edgeGitignore, [System.IO.FileAttributes]::ReadOnly)
$edgeOutput = & $Cli install --target $EdgeTarget --agent claude-code --toolkit-root $Repo 2>&1 | Out-String
$edgeExit = $LASTEXITCODE
[System.IO.File]::SetAttributes($edgeGitignore, [System.IO.FileAttributes]::Normal)
Remove-Item -LiteralPath $EdgeTarget -Recurse -Force -Confirm:$false
Require ($edgeExit -eq 5) "schreibgeschuetzte .gitignore muss Exit 5 liefern (war $edgeExit)"
Require ($edgeOutput.Contains(".gitignore konnte nicht wirksam geschrieben werden")) "schreibgeschuetzte .gitignore ohne klare Fehlermeldung"

Step "Demo-Verdrahtung"
$zielLoop = Join-Path $Target "loop"
Copy-Item (Join-Path $Repo "demo\mock-agent.ps1") (Join-Path $zielLoop "mock-agent.ps1")
Copy-Item (Join-Path $Repo "demo\projekt\gates-demo.ps1") (Join-Path $zielLoop "gates.ps1") -Force
Copy-Item (Join-Path $Repo "demo\projekt\gates-demo.sh") (Join-Path $zielLoop "gates.sh") -Force
Copy-Item (Join-Path $Repo "demo\tasks-demo.md") (Join-Path $zielLoop "tasks\todo.md") -Force
$cfgPfad = Join-Path $zielLoop "loop.config.json"
$cfg = [System.IO.File]::ReadAllText($cfgPfad, $Utf8NoBom)
$cfg = ([regex]'("agent"\s*:\s*")[^"]*(")').Replace($cfg, '${1}mock${2}', 1)
[System.IO.File]::WriteAllText($cfgPfad, $cfg, $Utf8NoBom)
& git -C $Target add -A | Out-Null
& git -C $Target -c user.email=demo@loop -c user.name=demo commit -qm "Agent Loop installiert (Rust-Demo)" | Out-Null
Require ($LASTEXITCODE -eq 0) "Demo-Verdrahtung committen"

New-Item -ItemType Directory -Force (Join-Path $zielLoop "state") | Out-Null
[System.IO.File]::WriteAllText((Join-Path $zielLoop "state\loop.enabled"), "enabled", $Utf8NoBom)

Step "Rust Runner End-to-End"
$runnerOutput = & $Cli run --project-dir $Target 2>&1 | Out-String
$runnerExit = $LASTEXITCODE
Write-Output $runnerOutput
Require ($runnerExit -eq 0) "Rust-Runner Exit $runnerExit"
Require ($runnerOutput.Contains("ERFOLG")) "kein Erfolg im Runner-Output"
Require ($runnerOutput.Contains("ESKALIERT")) "keine Eskalation im Runner-Output"

$todo = [System.IO.File]::ReadAllText((Join-Path $zielLoop "tasks\todo.md"), $Utf8NoBom)
foreach ($pair in @(@("T-001","done"), @("T-002","done"), @("T-003","escalated"))) {
    $pattern = "(?m)^##\s+" + [regex]::Escape($pair[0]) + ":\s*.+?\s*\[status:\s*" + $pair[1] + "\]"
    Require ([regex]::IsMatch($todo, $pattern)) "Endzustand $($pair[0]) != $($pair[1])"
}
Require (Test-Path (Join-Path $zielLoop "report.html")) "report.html fehlt"
Require (-not [string]::IsNullOrWhiteSpace([System.IO.File]::ReadAllText((Join-Path $zielLoop "state\escalations.md"), $Utf8NoBom))) "escalations.md leer"

Step "Gerenderter Rust-Report"
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Repo "demo\verify-report.ps1") -ProjectDir $Target -NachVollemLauf
Require ($LASTEXITCODE -eq 0) "verify-report"

Write-Output ""
Write-Output "ERGEBNIS: Rust-Gesamtvalidierung bestanden."
exit 0
