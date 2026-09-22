# =====================================================================
#  Agent Loop — Installer (Windows/PowerShell)
#
#  Installiert das Loop-Protokoll in ein Zielprojekt:
#    powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Target C:\pfad\zum\projekt [-Agent claude-code]
#
#  Exit-Codes: 0 = ok | 4 = kein Git-Repo / git fehlt | 5 = bereits
#              installiert, Zielpfad fehlt, unbekannter Agent oder
#              unlesbare .claude/settings.json (dann ist nichts verändert)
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

# Dateien des Nutzers werden nur byteweise gelesen und nur ERGÄNZT, nie neu
# geschrieben: Eine ANSI-kodierte CLAUDE.md oder .gitignore verlöre beim
# Dekodieren als UTF-8 ihre Umlaute unwiderruflich (aus dem Muster "*.müll"
# würde eines, das nichts mehr trifft). Latin-1 bildet jedes Byte 1:1 ab —
# ASCII-Marker und -Muster bleiben so in jeder Kodierung erkennbar.
function Read-Bytes([string]$Path) {
    return [System.Text.Encoding]::GetEncoding(28591).GetString([System.IO.File]::ReadAllBytes($Path))
}
function Add-Text([string]$Datei, [string]$Text) {
    $bytes = [System.IO.File]::ReadAllBytes($Datei)
    $trenner = ""
    if ($bytes.Length -gt 0) { $trenner = if ($bytes[$bytes.Length - 1] -eq 10) { "`n" } else { "`n`n" } }
    [System.IO.File]::AppendAllText($Datei, $trenner + $Text, $Utf8NoBom)
}

function Add-MarkierterAbschnitt([string]$Datei, [string]$AbschnittDatei) {
    $abschnitt = Read-Utf8 $AbschnittDatei
    if ([System.IO.File]::Exists($Datei)) {
        if ((Read-Bytes $Datei).Contains("<!-- agent-loop:start -->")) {
            Write-Output "  - $(Split-Path $Datei -Leaf): Agent-Loop-Abschnitt existiert bereits — übersprungen."
            return
        }
        Add-Text $Datei $abschnitt
    } else {
        Write-Utf8 $Datei $abschnitt
    }
    Write-Output "  - $(Split-Path $Datei -Leaf): Agent-Loop-Abschnitt ergänzt."
}

# Genau ein Schlüssel in exakter Schreibweise: PSObject.Properties vergleicht
# ohne Groß-/Kleinschreibung, Claude Code aber mit — ein "Hooks" nähme den
# Stop-Hook scheinbar auf und ließe ihn trotzdem wirkungslos.
function Get-Schluessel($Objekt, [string]$Name) {
    return @($Objekt.PSObject.Properties | Where-Object { $_.Name -ieq $Name })
}

# ---------------------------------------------------------- Vorprüfungen
# Pfad ohne Wildcard-Auswertung auflösen: Test-Path und Resolve-Path lesen "["
# und "]" als Platzhalter — ein Projekt "app[v2]" hieße sonst "existiert nicht"
# oder, schlimmer, die Installation träfe ein Nachbarverzeichnis "app2".
$eingabe = $Target
if ($eingabe.Contains('"')) {
    # Typischer Bedienfehler: In  -Target "C:\mein projekt\"  maskiert der letzte
    # Backslash das schließende Anführungszeichen (Windows-Kommandozeilenregel).
    Write-Output "FEHLER: Zielpfad '$eingabe' enthält ein Anführungszeichen — den abschließenden Backslash weglassen: -Target `"C:\mein projekt`""
    exit 5
}
$basisPfad = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
# PowerShell 5.1 wertet beim Start schon das Arbeitsverzeichnis als Wildcard aus:
# Aus "app[v2]" wird so die Location "app2", falls es die gibt. Das echte
# Verzeichnis kennt dann nur noch der Prozess.
$prozessCwd = [System.Environment]::CurrentDirectory
if ($prozessCwd -match '[\[\]]' -and $basisPfad -notmatch '[\[\]]') { $basisPfad = $prozessCwd }
if ($Target -match '^~([\\/]|$)') { $Target = $HOME + $Target.Substring(1) }
$Target = if ([System.IO.Path]::IsPathRooted($Target)) { $Target } else { Join-Path $basisPfad $Target }
$Target = [System.IO.Path]::GetFullPath($Target)
if (-not [System.IO.Directory]::Exists($Target)) { Write-Output "FEHLER: Zielpfad '$eingabe' existiert nicht."; exit 5 }
# Abschließenden Backslash entfernen (Tab-Vervollständigung hängt ihn an), die
# Laufwerkswurzel "C:\" ausgenommen.
if ($Target.Length -gt 3) { $Target = $Target.TrimEnd('\') }

if ($null -eq (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Output "FEHLER: git wurde nicht gefunden (PATH). Der Loop braucht Git (Diffs für den Verifier, Commits als Checkpoints)."
    exit 4
}
# "\." am Ende: In  git -C "C:\"  würde der Backslash das schließende
# Anführungszeichen maskieren.
cmd /c ("git -C `"" + $Target.TrimEnd('\') + "\.`" rev-parse HEAD >nul 2>&1") | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Output "FEHLER: '$Target' ist kein Git-Repository mit mindestens einem Commit."
    Write-Output "Der Loop braucht Git (Diffs für den Verifier, Commits als Checkpoints)."
    Write-Output "Einrichten mit:  git -C `"$Target`" init  und einem ersten Commit — dann Installer erneut ausführen."
    exit 4
}

$zielLoop = Join-Path $Target "loop"
if ([System.IO.Directory]::Exists($zielLoop) -or [System.IO.File]::Exists($zielLoop)) {
    Write-Output "FEHLER: '$zielLoop' existiert bereits — Installation abgebrochen (nichts überschrieben)."
    exit 5
}

# Agent VOR jeder Änderung prüfen: Ein Tippfehler ("claude") oder Zeichen wie
# "$1" landeten sonst ungeprüft in loop.config.json.
$presets = @((Read-Utf8 (Join-Path $Quelle "template\loop\loop.config.json") | ConvertFrom-Json).agents.PSObject.Properties |
             ForEach-Object { $_.Name })
if ($Agent -ne "" -and $presets -cnotcontains $Agent) {
    Write-Output "FEHLER: Unbekannter Agent '$Agent'. Verfügbar: $($presets -join ', ')"
    exit 5
}

# Eine vorhandene .claude/settings.json ebenfalls VORAB prüfen — scheiterte das
# erst in Schritt 5, stünde eine halbe Installation da, und ein zweiter Versuch
# würde wegen des vorhandenen loop/ verweigert.
$settingsPfad = Join-Path $Target ".claude\settings.json"
$settings = $null
if ($Agent -ceq "claude-code" -and [System.IO.File]::Exists($settingsPfad)) {
    $problem = ""
    try { $settings = Read-Utf8 $settingsPfad | ConvertFrom-Json } catch { $problem = "kein gültiges JSON" }
    if ($problem -eq "" -and $settings -isnot [System.Management.Automation.PSCustomObject]) { $problem = "kein JSON-Objekt" }
    if ($problem -eq "") {
        $hooks = Get-Schluessel $settings "hooks"
        if ($hooks.Count -gt 0 -and $hooks[0].Name -cne "hooks") { $problem = "Schlüssel '$($hooks[0].Name)' statt 'hooks'" }
        elseif ($hooks.Count -gt 0 -and $null -ne $hooks[0].Value -and $hooks[0].Value -isnot [System.Management.Automation.PSCustomObject]) { $problem = "'hooks' ist kein Objekt" }
        elseif ($hooks.Count -gt 0 -and $null -ne $hooks[0].Value) {
            $stop = Get-Schluessel $hooks[0].Value "Stop"
            if ($stop.Count -gt 0 -and $stop[0].Name -cne "Stop") { $problem = "Schlüssel '$($stop[0].Name)' statt 'Stop'" }
        }
    }
    if ($problem -ne "") {
        Write-Output "FEHLER: .claude/settings.json: $problem. Bitte korrigieren und erneut installieren — es wurde nichts verändert."
        exit 5
    }
}

Write-Output "Agent Loop wird installiert nach: $Target"

# ------------------------------------------------- 1) Kern + Runner kopieren
Copy-Item -LiteralPath (Join-Path $Quelle "template\loop") -Destination $zielLoop -Recurse
Copy-Item -LiteralPath (Join-Path $Quelle "runners\generic\run-loop.ps1") -Destination (Join-Path $zielLoop "run-loop.ps1")
Copy-Item -LiteralPath (Join-Path $Quelle "runners\generic\run-loop.sh")  -Destination (Join-Path $zielLoop "run-loop.sh")
Write-Output "  - loop/ mit Protokoll, Gates, Toggle und Runnern angelegt."

# ------------------------------------------------- 2) Default-Agent setzen
if ($Agent -ne "") {
    $cfgPfad = Join-Path $zielLoop "loop.config.json"
    $cfg = Read-Utf8 $cfgPfad
    # Instanz-Overload mit Count (nur das erste Vorkommen) und MatchEvaluator:
    # So wird der Name nie als Ersetzungsmuster ("$1") gelesen. Die statische
    # Überladung mit ", 1" wäre übrigens RegexOptions.IgnoreCase, kein Count!
    $cfgNeu = ([regex]'("agent"\s*:\s*")[^"]*(")').Replace($cfg, { param($m) $m.Groups[1].Value + $Agent + $m.Groups[2].Value }, 1)
    Write-Utf8 $cfgPfad $cfgNeu
    Write-Output "  - Standard-Agent auf '$Agent' gesetzt."
}

# ------------------------------------------------- 3) AGENTS.md / CLAUDE.md
Add-MarkierterAbschnitt (Join-Path $Target "AGENTS.md") (Join-Path $Quelle "template\AGENTS-abschnitt.md")
Add-MarkierterAbschnitt (Join-Path $Target "CLAUDE.md") (Join-Path $Quelle "template\CLAUDE-abschnitt.md")

# ------------------------------------------------- 4) .gitignore ergänzen
$gi = Join-Path $Target ".gitignore"
$snippet = Read-Utf8 (Join-Path $Quelle "template\gitignore-snippet.txt")
if ([System.IO.File]::Exists($gi)) {
    $giInhalt = Read-Bytes $gi
    if ($giInhalt -notmatch '(?m)^/?loop/state/?\s*$') {
        Add-Text $gi $snippet
        Write-Output "  - .gitignore: loop/state/ und loop/report.html ergänzt."
    } elseif ($giInhalt -notmatch '(?m)^/?loop/report\.html\s*$') {
        # Bestandsinstallation: state/ ist da, report.html fehlt noch
        Add-Text $gi "# Agent Loop — erzeugte Übersichtsseite`nloop/report.html`n"
        Write-Output "  - .gitignore: loop/report.html ergänzt."
    } else {
        Write-Output "  - .gitignore: Einträge bereits vorhanden."
    }
} else {
    Write-Utf8 $gi $snippet
    Write-Output "  - .gitignore angelegt (loop/state/, loop/report.html)."
}

# ------------------------------------------------- 5) .gitattributes ergänzen
# Zeilenenden der Loop-Skripte festschreiben: Ohne Regel bekämen Windows-Klone
# des Projekts (core.autocrlf) die .sh-Dateien mit CRLF, und eine Bash außerhalb
# von Git Bash (WSL, Cygwin) bricht daran ab — auch der Stop-Hook.
$ga = Join-Path $Target ".gitattributes"
$gaSnippet = Read-Utf8 (Join-Path $Quelle "template\gitattributes-snippet.txt")
if (-not [System.IO.File]::Exists($ga)) {
    Write-Utf8 $ga $gaSnippet
    Write-Output "  - .gitattributes angelegt (Zeilenenden der Loop-Skripte)."
} elseif ((Read-Bytes $ga) -notmatch '(?m)^/?loop/\*\.sh\s') {
    Add-Text $ga $gaSnippet
    Write-Output "  - .gitattributes: Zeilenenden der Loop-Skripte ergänzt."
} else {
    Write-Output "  - .gitattributes: Einträge bereits vorhanden."
}

# ------------------------------------------------- 6) Claude-Code-Extras
if ($Agent -ceq "claude-code") {
    Copy-Item -LiteralPath (Join-Path $Quelle "runners\claude-code\stop-gate.sh") -Destination (Join-Path $zielLoop "stop-gate.sh")

    $agentsDir = Join-Path $Target ".claude\agents"
    [System.IO.Directory]::CreateDirectory($agentsDir) | Out-Null
    $verifierZiel = Join-Path $agentsDir "loop-verifier.md"
    if ([System.IO.File]::Exists($verifierZiel)) {
        Write-Output "  - HINWEIS: .claude/agents/loop-verifier.md existiert bereits — NICHT überschrieben."
    } else {
        Copy-Item -LiteralPath (Join-Path $Quelle "runners\claude-code\agents\loop-verifier.md") -Destination $verifierZiel
        Write-Output "  - Subagent loop-verifier nach .claude/agents/ installiert."
    }

    # Das Backup landet in loop/state/ (gitignored): Neben der settings.json
    # nähme es der Runner mit "git add -A" in den nächsten Commit auf.
    $backup = Join-Path $zielLoop "state\settings.json.bak"
    $hookTemplate = Read-Utf8 (Join-Path $Quelle "runners\claude-code\settings-template.json") | ConvertFrom-Json
    if ($null -eq $settings) {
        Copy-Item -LiteralPath (Join-Path $Quelle "runners\claude-code\settings-template.json") -Destination $settingsPfad
        Write-Output "  - .claude/settings.json mit Stop-Hook angelegt."
    } elseif ((Get-Schluessel $settings "hooks").Count -eq 0 -or $null -eq $settings.hooks) {
        Copy-Item -LiteralPath $settingsPfad -Destination $backup -Force
        $settings | Add-Member -MemberType NoteProperty -Name "hooks" -Value $hookTemplate.hooks -Force
        Write-Utf8 $settingsPfad (ConvertTo-Json $settings -Depth 32)
        Write-Output "  - .claude/settings.json: hooks-Block ergänzt (Backup: loop/state/settings.json.bak; die Datei wird dabei neu formatiert)."
    } elseif ((Get-Schluessel $settings.hooks "Stop").Count -eq 0 -or @($settings.hooks.Stop).Count -eq 0) {
        # Kein Stop-Eintrag oder nur ein leeres Array — beides heißt: noch kein Stop-Hook.
        Copy-Item -LiteralPath $settingsPfad -Destination $backup -Force
        $settings.hooks | Add-Member -MemberType NoteProperty -Name "Stop" -Value $hookTemplate.hooks.Stop -Force
        Write-Utf8 $settingsPfad (ConvertTo-Json $settings -Depth 32)
        Write-Output "  - .claude/settings.json: Stop-Hook ergänzt (Backup: loop/state/settings.json.bak; die Datei wird dabei neu formatiert)."
    } else {
        Write-Output "  - HINWEIS: .claude/settings.json hat bereits einen Stop-Hook — NICHT verändert."
        Write-Output "    Bitte manuell ergänzen (Vorlage: runners/claude-code/settings-template.json im Toolkit)."
    }

    # Claude Code führt Hook-Kommandos unter Windows mit Git Bash aus. Fehlt sie,
    # läuft der Befehl in PowerShell ins Leere — und JEDES Session-Ende meldet
    # einen Hook-Fehler, auch bei ausgeschaltetem Loop.
    $bashGefunden = $false
    $kandidaten = @()
    if ($env:CLAUDE_CODE_GIT_BASH_PATH) { $kandidaten += $env:CLAUDE_CODE_GIT_BASH_PATH }
    $gitDir = Split-Path (Get-Command git).Source -Parent
    for ($i = 0; $i -lt 3 -and $gitDir; $i++) { $kandidaten += (Join-Path $gitDir "bin\bash.exe"); $gitDir = Split-Path $gitDir -Parent }
    if ($env:ProgramFiles) { $kandidaten += (Join-Path $env:ProgramFiles "Git\bin\bash.exe") }
    foreach ($k in $kandidaten) { if ([System.IO.File]::Exists($k)) { $bashGefunden = $true; break } }
    if (-not $bashGefunden) {
        Write-Output "  - WARNUNG: Git Bash nicht gefunden. Claude Code braucht sie unter Windows, um Hooks auszuführen —"
        Write-Output "    ohne sie scheitert der Stop-Hook bei jedem Session-Ende. Git for Windows installieren"
        Write-Output "    oder den Stop-Eintrag aus .claude/settings.json wieder entfernen."
    }
}

# ------------------------------------------------- Abschluss
Write-Output ""
Write-Output "Installation abgeschlossen. Der Agent Loop ist AUS (Standard)."
Write-Output "  Nächste Schritte:"
Write-Output "  1. loop\gates.ps1 + gates.sh mit deinen Projekt-Checks befüllen (siehe loop\GATES.md)"
Write-Output "  2. Tasks in loop\tasks\todo.md eintragen"
Write-Output "  3. Installation committen — der Runner startet nur mit sauberem Arbeitsverzeichnis:"
Write-Output "       git -C `"$Target`" add -A"
Write-Output "       git -C `"$Target`" commit -m `"Agent Loop installiert`""
Write-Output "  4. Einschalten:  $zielLoop\loop-on.cmd   (Doppelklick; Ausschalten: loop-off.cmd)"
Write-Output "     Starten:      powershell -NoProfile -ExecutionPolicy Bypass -File `"$zielLoop\run-loop.ps1`" -ProjectDir `"$Target`""
exit 0
