# =====================================================================
#  Agent Loop — Installer (Windows/PowerShell)
#
#  Installiert das Loop-Protokoll in ein Zielprojekt:
#    .\install.ps1 -Target C:\pfad\zum\projekt [-Agent claude-code]
#
#  Exit-Codes: 0 = ok | 4 = kein Git-Repo | 5 = bereits installiert /
#              Zielpfad fehlt
#  Nach der Installation ist der Loop AUS (Standard) — aktivieren per
#  <projekt>\loop\loop-on.cmd
# =====================================================================
param(
    [Parameter(Mandatory = $true)][string]$Target,
    [string]$Agent = ""
)

$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Quelle = $PSScriptRoot

function Read-Utf8([string]$Path)  { return [System.IO.File]::ReadAllText($Path, $Utf8NoBom) }
function Write-Utf8([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom) }

function Add-MarkierterAbschnitt([string]$Datei, [string]$AbschnittDatei) {
    $abschnitt = Read-Utf8 $AbschnittDatei
    if (Test-Path $Datei) {
        $inhalt = Read-Utf8 $Datei
        if ($inhalt.Contains("<!-- agent-loop:start -->")) {
            Write-Output "  - $(Split-Path $Datei -Leaf): Agent-Loop-Abschnitt existiert bereits — übersprungen."
            return
        }
        Write-Utf8 $Datei ($inhalt.TrimEnd() + "`n`n" + $abschnitt)
    } else {
        Write-Utf8 $Datei $abschnitt
    }
    Write-Output "  - $(Split-Path $Datei -Leaf): Agent-Loop-Abschnitt ergänzt."
}

# ---------------------------------------------------------- Vorprüfungen
if (-not (Test-Path $Target)) { Write-Output "FEHLER: Zielpfad '$Target' existiert nicht."; exit 5 }
$Target = (Resolve-Path $Target).Path

cmd /c ("git -C `"" + $Target + "`" rev-parse HEAD >nul 2>&1") | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Output "FEHLER: '$Target' ist kein Git-Repository mit mindestens einem Commit."
    Write-Output "Der Loop braucht Git (Diffs für den Verifier, Commits als Checkpoints)."
    Write-Output "Einrichten mit:  git -C `"$Target`" init  und einem ersten Commit — dann Installer erneut ausführen."
    exit 4
}

$zielLoop = Join-Path $Target "loop"
if (Test-Path $zielLoop) {
    Write-Output "FEHLER: '$zielLoop' existiert bereits — Installation abgebrochen (nichts überschrieben)."
    exit 5
}

Write-Output "Agent Loop wird installiert nach: $Target"

# ------------------------------------------------- 1) Kern + Runner kopieren
Copy-Item (Join-Path $Quelle "template\loop") $zielLoop -Recurse
Copy-Item (Join-Path $Quelle "runners\generic\run-loop.ps1") (Join-Path $zielLoop "run-loop.ps1")
Copy-Item (Join-Path $Quelle "runners\generic\run-loop.sh")  (Join-Path $zielLoop "run-loop.sh")
Write-Output "  - loop/ mit Protokoll, Gates, Toggle und Runnern angelegt."

# ------------------------------------------------- 2) Default-Agent setzen
if ($Agent -ne "") {
    $cfgPfad = Join-Path $zielLoop "loop.config.json"
    $cfg = Read-Utf8 $cfgPfad
    # Instanz-Overload: (input, replacement, count) — nur das erste Vorkommen.
    # Die statische Überladung mit ", 1" wäre RegexOptions.IgnoreCase, kein Count!
    $cfgNeu = ([regex]'("agent"\s*:\s*")[^"]*(")').Replace($cfg, ('${1}' + $Agent + '${2}'), 1)
    Write-Utf8 $cfgPfad $cfgNeu
    Write-Output "  - Standard-Agent auf '$Agent' gesetzt."
}

# ------------------------------------------------- 3) AGENTS.md / CLAUDE.md
Add-MarkierterAbschnitt (Join-Path $Target "AGENTS.md") (Join-Path $Quelle "template\AGENTS-abschnitt.md")
Add-MarkierterAbschnitt (Join-Path $Target "CLAUDE.md") (Join-Path $Quelle "template\CLAUDE-abschnitt.md")

# ------------------------------------------------- 4) .gitignore ergänzen
$gi = Join-Path $Target ".gitignore"
$snippet = Read-Utf8 (Join-Path $Quelle "template\gitignore-snippet.txt")
if (Test-Path $gi) {
    $giInhalt = Read-Utf8 $gi
    if ($giInhalt -notmatch '(?m)^loop/state/') {
        Write-Utf8 $gi ($giInhalt.TrimEnd() + "`n`n" + $snippet)
        Write-Output "  - .gitignore: loop/state/ und loop/report.html ergänzt."
    } elseif ($giInhalt -notmatch '(?m)^loop/report\.html') {
        # Bestandsinstallation: state/ ist da, report.html fehlt noch
        Write-Utf8 $gi ($giInhalt.TrimEnd() + "`n`n# Agent Loop — erzeugte Übersichtsseite`nloop/report.html`n")
        Write-Output "  - .gitignore: loop/report.html ergänzt."
    } else {
        Write-Output "  - .gitignore: Einträge bereits vorhanden."
    }
} else {
    Write-Utf8 $gi $snippet
    Write-Output "  - .gitignore angelegt (loop/state/)."
}

# ------------------------------------------------- 5) Claude-Code-Extras
if ($Agent -eq "claude-code") {
    Copy-Item (Join-Path $Quelle "runners\claude-code\stop-gate.sh") (Join-Path $zielLoop "stop-gate.sh")

    $agentsDir = Join-Path $Target ".claude\agents"
    if (-not (Test-Path $agentsDir)) { New-Item -ItemType Directory $agentsDir -Force | Out-Null }
    $verifierZiel = Join-Path $agentsDir "loop-verifier.md"
    if (Test-Path $verifierZiel) {
        Write-Output "  - HINWEIS: .claude/agents/loop-verifier.md existiert bereits — NICHT überschrieben."
    } else {
        Copy-Item (Join-Path $Quelle "runners\claude-code\agents\loop-verifier.md") $verifierZiel
        Write-Output "  - Subagent loop-verifier nach .claude/agents/ installiert."
    }

    $settingsPfad = Join-Path $Target ".claude\settings.json"
    $hookTemplate = Read-Utf8 (Join-Path $Quelle "runners\claude-code\settings-template.json") | ConvertFrom-Json
    if (-not (Test-Path $settingsPfad)) {
        if (-not (Test-Path (Join-Path $Target ".claude"))) { New-Item -ItemType Directory (Join-Path $Target ".claude") | Out-Null }
        Copy-Item (Join-Path $Quelle "runners\claude-code\settings-template.json") $settingsPfad
        Write-Output "  - .claude/settings.json mit Stop-Hook angelegt."
    } else {
        $settings = Read-Utf8 $settingsPfad | ConvertFrom-Json
        if ($null -eq $settings.PSObject.Properties["hooks"]) {
            Copy-Item $settingsPfad ($settingsPfad + ".bak") -Force
            $settings | Add-Member -MemberType NoteProperty -Name "hooks" -Value $hookTemplate.hooks
            Write-Utf8 $settingsPfad (ConvertTo-Json $settings -Depth 12)
            Write-Output "  - .claude/settings.json: hooks-Block ergänzt (Backup: settings.json.bak; Hinweis: die Datei wird dabei neu formatiert)."
        } elseif ($null -eq $settings.hooks.PSObject.Properties["Stop"]) {
            Copy-Item $settingsPfad ($settingsPfad + ".bak") -Force
            $settings.hooks | Add-Member -MemberType NoteProperty -Name "Stop" -Value $hookTemplate.hooks.Stop
            Write-Utf8 $settingsPfad (ConvertTo-Json $settings -Depth 12)
            Write-Output "  - .claude/settings.json: Stop-Hook ergänzt (Backup: settings.json.bak; Hinweis: die Datei wird dabei neu formatiert)."
        } else {
            Write-Output "  - HINWEIS: .claude/settings.json hat bereits einen Stop-Hook — NICHT verändert."
            Write-Output "    Bitte manuell ergänzen (Vorlage: runners/claude-code/settings-template.json im Toolkit)."
        }
    }
}

# ------------------------------------------------- Abschluss
Write-Output ""
Write-Output "Installation abgeschlossen. Der Agent Loop ist AUS (Standard)."
Write-Output "  Einschalten:  $zielLoop\loop-on.cmd   (Doppelklick)"
Write-Output "  Ausschalten:  $zielLoop\loop-off.cmd  (Doppelklick)"
Write-Output "  Starten:      powershell -File `"$zielLoop\run-loop.ps1`" -ProjectDir `"$Target`""
Write-Output "  Vorher:       loop\gates.ps1 + gates.sh mit deinen Projekt-Checks befüllen,"
Write-Output "                Tasks in loop\tasks\todo.md eintragen."
exit 0
