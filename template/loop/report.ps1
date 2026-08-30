<#
  Agent-Loop-Report — Generator (Windows)

  Liest die Quelldateien roh ein, serialisiert sie zu JSON und ersetzt damit
  den Platzhalter im Template. Parst nichts: die Aufbereitung liegt im Template.

  Aufruf ohne Parameter (manuell):   .\loop\report.ps1 -ProjectDir .
  Aufruf durch den Runner:           mit -Iteration/-AktuelleTask/-Versuch/-LaufAktiv
#>
param(
    [Parameter(Mandatory=$true)][string]$ProjectDir,
    [int]$Iteration = 0,
    [string]$AktuelleTask = "",
    [int]$Versuch = 0,
    [switch]$LaufAktiv
)

$ErrorActionPreference = "Stop"
$LoopDir  = Join-Path $ProjectDir "loop"
$StateDir = Join-Path $LoopDir "state"

function Lies([string]$Pfad) {
    if (Test-Path $Pfad) { return [System.IO.File]::ReadAllText($Pfad, [System.Text.UTF8Encoding]::new($false)) }
    return ""
}
function GitAus([string]$ArgLine) {
    $out = cmd /c ("git -C `"$ProjectDir`" $ArgLine 2>&1")
    if ($LASTEXITCODE -ne 0) { return "" }
    return (@($out) -join "`n")
}

# --- Konfiguration (für Agentennamen und Grenzwerte) ---
$agent = ""; $verifier = ""; $maxVersuche = 0; $maxIterationen = 0
$cfgPfad = Join-Path $LoopDir "loop.config.json"
if (Test-Path $cfgPfad) {
    try {
        $cfg = Lies $cfgPfad | ConvertFrom-Json
        $agent = [string]$cfg.agent
        $maxVersuche = [int]$cfg.maxAttemptsPerTask
        $maxIterationen = [int]$cfg.maxIterationsPerRun
        $verifierAn = ("$($cfg.verifierEnabled)" -match "^(?i)true$")
        if ($verifierAn) {
            $verifier = if ([string]::IsNullOrWhiteSpace($cfg.verifierAgent)) { $agent } else { [string]$cfg.verifierAgent }
        } else { $verifier = "deaktiviert" }
    } catch { }
}

# --- Laufzeitwerte: Parameter haben Vorrang, sonst aus state/ ---
$taskJetzt = if ($AktuelleTask -ne "") { $AktuelleTask } else { (Lies (Join-Path $StateDir "current-task.txt")).Trim() }
if ($taskJetzt -eq "") { $taskJetzt = $null }

$versucheMap = @{}
$attPfad = Join-Path $StateDir "attempts.json"
if (Test-Path $attPfad) {
    try {
        $obj = Lies $attPfad | ConvertFrom-Json
        foreach ($p in $obj.PSObject.Properties) { $versucheMap[$p.Name] = [int]$p.Value }
    } catch { }
}

# --- Commits ---
# Trenner als %x7C statt "|": GitAus geht über cmd /c, und dort wäre ein rohes
# "|" ein Pipe-Operator — git bekäme es nie zu sehen, der Aufruf schlüge fehl
# und die Commit-Liste bliebe leer. %x7C ist ein git-Pretty-Platzhalter für das
# Byte 0x7C; die Ausgabe ist unverändert "sha|titel".
$commits = @()
$logAus = GitAus "log --oneline -n 20 --format=%h%x7C%s"
if ($logAus -ne "") {
    foreach ($zeile in ($logAus -split "`r?`n")) {
        if ($zeile -match '^([0-9a-f]+)\|(.*)$') {
            $commits += [pscustomobject]@{ sha = $Matches[1]; titel = $Matches[2] }
        }
    }
}

# --- Remote-URL für SHA-Verlinkung ---
$remote = (GitAus "config --get remote.origin.url").Trim()
if ($remote -match '^https://github\.com/(.+?)(\.git)?$') { $remote = "https://github.com/$($Matches[1])" }
elseif ($remote -match '^git@github\.com:(.+?)(\.git)?$')  { $remote = "https://github.com/$($Matches[1])" }
else { $remote = $null }

# --- Diff mit Größengrenze ---
$diffGrenze = 200KB
$diffPfad = Join-Path $StateDir "current-diff.patch"
$diff = $null; $diffGekuerzt = $false
if (Test-Path $diffPfad) {
    $diff = Lies $diffPfad
    if ($diff.Length -gt $diffGrenze) { $diff = $diff.Substring(0, $diffGrenze); $diffGekuerzt = $true }
}

$verdict = Lies (Join-Path $StateDir "verdict.md")
if ($verdict -eq "") { $verdict = $null }

# Zeitstempel kulturunabhängig erzeugen: ":" ist in .NET-Formatzeichenketten der
# kulturabhängige Zeittrenner (unter fi-FI etwa "."). InvariantCulture hält das
# Format stabil — und damit deckungsgleich mit "date +%H:%M" im Bash-Generator.
$erzeugt = (Get-Date).ToString("yyyy-MM-dd HH:mm", [System.Globalization.CultureInfo]::InvariantCulture)

$daten = [ordered]@{
    erzeugt          = $erzeugt
    projekt          = (Split-Path $ProjectDir -Leaf)
    loopAn           = (Test-Path (Join-Path $StateDir "loop.enabled"))
    laufAktiv        = [bool]$LaufAktiv
    agent            = $agent
    verifier         = $verifier
    maxVersuche      = $maxVersuche
    aktuelleTask     = $taskJetzt
    aktuellerVersuch = $Versuch
    iteration        = $Iteration
    maxIterationen   = $maxIterationen
    versuche         = $versucheMap
    remoteUrl        = $remote
    roh              = [ordered]@{
        todo         = Lies (Join-Path $LoopDir "tasks\todo.md")
        done         = Lies (Join-Path $LoopDir "tasks\done.md")
        eskalationen = Lies (Join-Path $StateDir "escalations.md")
        lessons      = Lies (Join-Path $LoopDir "tasks\lessons.md")
    }
    commits          = $commits
    verdict          = $verdict
    diffGekuerzt     = $diffGekuerzt
    diff             = $diff
}

$json = $daten | ConvertTo-Json -Depth 6 -Compress

# SICHERHEITSKRITISCH: jedes "<" maskieren. Das deckt zwei verschiedene
# Ausbruchswege aus dem Datenblock ab:
#   1. Ein "</script>" im Agenten-Text beendet den Block direkt.
#   2. Ein "<!--" gefolgt von "<script" (ohne "-->" oder "</script") schiebt den
#      HTML-Tokenizer in den Zustand "script data double escaped". Er frisst dann
#      den Rest der Seite, JSON.parse läuft nie, und die Seite bleibt ohne jede
#      Fehlermeldung leer. Genau dieses Muster entsteht, wenn der bei 200 KB
#      abgeschnittene Diff über eine HTML-Datei mitten im Text endet.
# "\u003c" ist in JSON-Zeichenketten gültig und liefert beim Parsen wieder "<";
# der geparste Wert ändert sich also nicht.
$json = $json.Replace("<", "\u003c")

$templatePfad = Join-Path $LoopDir "report-template.html"
if (-not (Test-Path $templatePfad)) {
    Write-Output "  - Report übersprungen: report-template.html fehlt."
    exit 0
}
$html = (Lies $templatePfad).Replace("/*{{LOOP_DATA}}*/", $json)

# UTF-8 ohne BOM schreiben
[System.IO.File]::WriteAllText((Join-Path $LoopDir "report.html"), $html, [System.Text.UTF8Encoding]::new($false))
