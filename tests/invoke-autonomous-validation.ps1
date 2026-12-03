# Führt die tokenfreie Gesamtvalidierung aus: Windows-UI-Selbsttest,
# Installer-/Demo-End-to-End-Lauf und gerenderte Report-Prüfung.
# Exit 0 = alle Prüfungen bestanden, Exit 1 = mindestens ein Defekt.
param(
    [switch]$SkipDemo
)

$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$Root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$Failures = @()

function Invoke-Check([string]$Name, [scriptblock]$Body) {
    try {
        & $Body
        Write-Output "OK   $Name"
    } catch {
        Write-Output "FAIL $Name — $($_.Exception.Message)"
        $script:Failures += $Name
    }
}

Invoke-Check "Windows-Control-Center-Selbsttest" {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root "ui\windows\AgentLoopControlCenter.ps1") -SelfTest 2>&1
    if ($LASTEXITCODE -ne 0 -or "$out" -notmatch "OK: Control Center") { throw "Selbsttest fehlgeschlagen: $out" }
}

Invoke-Check "Windows-Control-Center-Dunkelmodus" {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root "ui\windows\AgentLoopControlCenter.ps1") -SelfTest -Theme dark 2>&1
    if ($LASTEXITCODE -ne 0 -or "$out" -notmatch "OK: Control Center") { throw "Dunkelmodus-Selbsttest fehlgeschlagen: $out" }
}

Invoke-Check "Windows-Launcher vorhanden" {
    $launcher = Join-Path $Root "ui\windows\Start-AgentLoopControlCenter.cmd"
    if (-not [System.IO.File]::Exists($launcher)) { throw "Launcher fehlt" }
    if ((Get-Content -LiteralPath $launcher -Raw) -notmatch "AgentLoopControlCenter\.ps1") { throw "Launcher verweist nicht auf die UI" }
}

if (-not $SkipDemo) {
    Invoke-Check "Demo-Installation und vollständiger Mock-Loop" {
        Push-Location -LiteralPath $Root
        try {
            & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root "demo\setup-demo.ps1") -Force | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "setup-demo.ps1 Exit ${LASTEXITCODE}" }
            $state = Join-Path $Root "demo-run\loop\state"
            [System.IO.Directory]::CreateDirectory($state) | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $state "loop.enabled"), "validation", (New-Object System.Text.UTF8Encoding($false)))
            $run = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root "demo-run\loop\run-loop.ps1") -ProjectDir (Join-Path $Root "demo-run") 2>&1
            if ($LASTEXITCODE -ne 0) { throw "run-loop.ps1 Exit ${LASTEXITCODE}: $((@($run) | Select-Object -Last 5) -join ' | ')" }
            if ("$run" -notmatch "Verifiziert erledigt: T-001, T-002" -or "$run" -notmatch "T-003") { throw "unerwartetes Demo-Ergebnis" }
        } finally { Pop-Location }
    }

    Invoke-Check "Gerenderter Report nach Volllauf" {
        $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root "demo\verify-report.ps1") -ProjectDir (Join-Path $Root "demo-run") -NachVollemLauf 2>&1
        if ($LASTEXITCODE -ne 0 -or "$out" -notmatch "alle Pr") { throw "verify-report fehlgeschlagen: $((@($out) | Select-Object -Last 5) -join ' | ')" }
    }
}

if ($Failures.Count -gt 0) {
    Write-Output "ERGEBNIS: $($Failures.Count) Prüfung(en) fehlgeschlagen."
    exit 1
}
Write-Output "ERGEBNIS: autonome Gesamtvalidierung bestanden."
exit 0
