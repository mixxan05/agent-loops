<#
  Agent-Loop-Report — Generator (Windows)

  Liest die Quelldateien roh ein, serialisiert sie zu JSON und ersetzt damit
  den Platzhalter im Template. Parst nichts: die Aufbereitung liegt im Template.

  Aufruf ohne Laufzeitwerte (manuell):  powershell -NoProfile -ExecutionPolicy Bypass -File loop\report.ps1 -ProjectDir .
  Aufruf durch den Runner:              mit -Iteration/-AktuelleTask/-Versuch/-Phase/-LaufAktiv
#>
param(
    [Parameter(Mandatory=$true)][string]$ProjectDir,
    [int]$Iteration = 0,
    [string]$AktuelleTask = "",
    [int]$Versuch = 0,
    [string]$Phase = "",
    [switch]$LaufAktiv
)

$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# Projektpfad absolut und ohne Wildcard-Auswertung auflösen (wie run-loop.ps1):
# [IO.File] löst relative Pfade gegen das Startverzeichnis des Prozesses auf, nicht
# gegen die PowerShell-Location — nach einem "cd" in einer offenen Sitzung liefe
# ".\loop\report.ps1 -ProjectDir ." sonst ins Leere oder in ein fremdes Projekt.
# Und Resolve-Path/Test-Path lesen "[" und "]" als Platzhalter.
$basis = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
$prozessCwd = [System.Environment]::CurrentDirectory
if ($prozessCwd -match '[\[\]]' -and $basis -notmatch '[\[\]]') { $basis = $prozessCwd }
if ($ProjectDir -match '^~([\\/]|$)') { $ProjectDir = $HOME + $ProjectDir.Substring(1) }
if (-not [System.IO.Path]::IsPathRooted($ProjectDir)) { $ProjectDir = Join-Path $basis $ProjectDir }
$ProjectDir = [System.IO.Path]::GetFullPath($ProjectDir)
if ($ProjectDir.Length -gt 3) { $ProjectDir = $ProjectDir.TrimEnd('\') }
$LoopDir  = Join-Path $ProjectDir "loop"
$StateDir = Join-Path $LoopDir "state"

function Test-Datei([string]$Pfad) { return [System.IO.File]::Exists($Pfad) }
# ReadAllText entfernt eine BOM am Dateianfang — report.sh tut dasselbe.
function Lies([string]$Pfad) {
    if (Test-Datei $Pfad) { return [System.IO.File]::ReadAllText($Pfad, $Utf8NoBom) }
    return ""
}
# Steuerzeichen entfernen — exakt wie report.sh (Paritätspunkt): erst
# ANSI-Farbsequenzen aus farbiger Gate-Ausgabe, dann alles unter U+0020 außer
# Tab, LF und CR. ConvertTo-Json würde sie sonst als Escape erhalten, und die
# Seite zeigte Reste wie "[31m".
function Saeubere([string]$Text) {
    $Text = [regex]::Replace($Text, '\x1b\[[0-9;]*[@-~]', '')
    return [regex]::Replace($Text, '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')
}
function Zahl($Wert) { $n = 0; if ("$Wert" -match '^\d+$' -and [int]::TryParse("$Wert", [ref]$n)) { return $n } return 0 }
# git direkt starten und seine Ausgabe ausdrücklich als UTF-8 lesen. Über
# "cmd /c" dekodierte PowerShell sie mit der Konsolen-Codepage (CP850) — aus
# "Zugangsschlüssel" in einem Commit-Titel wurde "Zugangsschl├╝ssel". Die
# Codepage umzustellen verbietet sich: Sie gilt für das ganze Terminal.
function GitAus([string]$ArgLine) {
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo("git", $ArgLine)
        $psi.WorkingDirectory = $ProjectDir
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $Utf8NoBom
        $p = [System.Diagnostics.Process]::Start($psi)
        $fehlerAusgabe = $p.StandardError.ReadToEndAsync()   # parallel leeren, sonst droht ein Deadlock
        $out = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
        $null = $fehlerAusgabe.Result
        if ($p.ExitCode -ne 0) { return "" }
        return $out.TrimEnd("`r", "`n")
    } catch { return "" }
}

$templatePfad = Join-Path $LoopDir "report-template.html"
if (-not (Test-Datei $templatePfad)) {
    Write-Output "  - Report übersprungen: report-template.html fehlt."
    exit 0
}

# --- Konfiguration: jeder Wert einzeln — ein kaputter Wert verdirbt keinen anderen ---
$agent = ""; $verifier = ""; $maxVersuche = 0; $maxIterationen = 0; $timeoutMinuten = 0
$cfg = $null
try { $cfg = Lies (Join-Path $LoopDir "loop.config.json") | ConvertFrom-Json } catch { }
if ($null -ne $cfg) {
    $agent = Saeubere ([string]$cfg.agent)
    $maxVersuche = Zahl $cfg.maxAttemptsPerTask
    $maxIterationen = Zahl $cfg.maxIterationsPerRun
    $timeoutMinuten = Zahl $cfg.agentTimeoutMinutes
    # Fehlt verifierEnabled, gilt es als an — wie in beiden Runnern.
    $verifierAn = $true
    if ($cfg.PSObject.Properties["verifierEnabled"]) { $verifierAn = ("$($cfg.verifierEnabled)" -match "^(?i)true$") }
    if ($verifierAn) {
        $verifier = if ([string]::IsNullOrWhiteSpace($cfg.verifierAgent)) { $agent } else { Saeubere ([string]$cfg.verifierAgent) }
    } else { $verifier = "deaktiviert" }
}

# --- Laufzeitwerte: Parameter haben Vorrang. Nur ein manueller Aufruf (ohne
# -LaufAktiv) greift auf state/current-task.txt zurück — während eines Laufs gibt
# der Runner die Task immer selbst an. ---
$taskJetzt = $AktuelleTask
if ($taskJetzt -eq "" -and -not $LaufAktiv) { $taskJetzt = Lies (Join-Path $StateDir "current-task.txt") }
$taskJetzt = (Saeubere $taskJetzt).Trim()
if ($taskJetzt -eq "") { $taskJetzt = $null }
$phaseJetzt = if (@("worker", "gates", "verifier") -ccontains $Phase) { $Phase } else { $null }

# --- Versuchszähler: nur gültige Paare "T-<n>": <Zahl> übernehmen ---
# attempts.json gehört dem Runner. Ist sie beschädigt (oder von einem Agenten
# manipuliert), darf das weder die Seite zerlegen noch fremde Schlüssel
# durchreichen — dieselbe Extraktion wie in report.sh.
$versucheMap = [ordered]@{}
foreach ($m in [regex]::Matches((Lies (Join-Path $StateDir "attempts.json")), '"(T-[0-9]+)"\s*:\s*([0-9]+)')) {
    $versucheMap[$m.Groups[1].Value] = Zahl $m.Groups[2].Value
}

# --- Commits ---
# Trenner als %x7C (git-Pretty-Platzhalter für das Byte 0x7C) statt eines rohen
# "|": identisch zum Bash-Generator und unempfindlich gegen jede Shell dazwischen.
$commits = @()
foreach ($zeile in ((GitAus "log -n 20 --format=%h%x7C%s") -split "`r?`n")) {
    $i = $zeile.IndexOf("|")
    if ($i -ge 1) { $commits += [pscustomobject]@{ sha = (Saeubere $zeile.Substring(0, $i)); titel = (Saeubere $zeile.Substring($i + 1)) } }
}

# --- Remote-URL für SHA-Verlinkung (nur GitHub; Schreibweise wie in report.sh) ---
$remote = (GitAus "config --get remote.origin.url").Trim().TrimEnd('/')
if ($remote -cmatch '^https://github\.com/(.+?)(\.git)?$') { $remote = "https://github.com/$($Matches[1])" }
elseif ($remote -cmatch '^git@github\.com:(.+?)(\.git)?$')  { $remote = "https://github.com/$($Matches[1])" }
else { $remote = $null }

# --- Diff mit Größengrenze (200 KB) ---
# Gekürzt wird nach Bytes und an einer UTF-8-Zeichengrenze, genau wie in
# report.sh: Liegt die Grenze in einem Mehrbytezeichen, rückt der Schnitt vor
# dessen erstes Byte (Folgebytes haben die Form 10xxxxxx). Früher zählte diese
# Fassung Zeichen, die Bash-Fassung Bytes — bei Umlauten im Diff wichen beide ab.
$diffGrenze = 204800
$diffPfad = Join-Path $StateDir "current-diff.patch"
$diff = $null; $diffGekuerzt = $false
if (Test-Datei $diffPfad) {
    $bytes = [System.IO.File]::ReadAllBytes($diffPfad)
    $start = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $start = 3 }
    $ende = $bytes.Length
    if ($ende -gt $diffGrenze) {
        $ende = $diffGrenze
        while ($ende -gt $start -and ($bytes[$ende] -band 0xC0) -eq 0x80) { $ende-- }
        $diffGekuerzt = $true
    }
    $diff = Saeubere ($Utf8NoBom.GetString($bytes, $start, [Math]::Max(0, $ende - $start)))
}

# --- Platzhalter-Gates: Dateien, die noch die unveränderte Vorlage enthalten ---
$platzhalterGates = @()
foreach ($g in @("gates.ps1", "gates.sh")) {
    if ((Lies (Join-Path $LoopDir $g)).Contains("Platzhalter-Gates aktiv")) { $platzhalterGates += "loop/$g" }
}

$verdict = Saeubere (Lies (Join-Path $StateDir "verdict.md"))
if ($verdict -eq "") { $verdict = $null }

# Zeitstempel kulturunabhängig erzeugen: ":" ist in .NET-Formatzeichenketten der
# kulturabhängige Zeittrenner (unter fi-FI etwa "."). InvariantCulture hält das
# Format stabil — und damit deckungsgleich mit "date +%H:%M" im Bash-Generator.
$erzeugt = (Get-Date).ToString("yyyy-MM-dd HH:mm", [System.Globalization.CultureInfo]::InvariantCulture)

$daten = [ordered]@{
    erzeugt          = $erzeugt
    projekt          = (Saeubere (Split-Path $ProjectDir -Leaf))
    loopAn           = (Test-Datei (Join-Path $StateDir "loop.enabled"))
    laufAktiv        = [bool]$LaufAktiv
    agent            = $agent
    verifier         = $verifier
    maxVersuche      = $maxVersuche
    aktuelleTask     = $taskJetzt
    aktuellerVersuch = $Versuch
    phase            = $phaseJetzt
    iteration        = $Iteration
    maxIterationen   = $maxIterationen
    timeoutMinuten   = $timeoutMinuten
    versuche         = $versucheMap
    remoteUrl        = $remote
    roh              = [ordered]@{
        todo         = Saeubere (Lies (Join-Path $LoopDir "tasks\todo.md"))
        done         = Saeubere (Lies (Join-Path $LoopDir "tasks\done.md"))
        eskalationen = Saeubere (Lies (Join-Path $StateDir "escalations.md"))
        lessons      = Saeubere (Lies (Join-Path $LoopDir "tasks\lessons.md"))
    }
    commits          = $commits
    verdict          = $verdict
    diffGekuerzt     = $diffGekuerzt
    diff             = $diff
    platzhalterGates = $platzhalterGates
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
# der geparste Wert ändert sich also nicht. (ConvertTo-Json in PowerShell 5.1
# maskiert "<" meist schon selbst — dieser Schritt garantiert es unabhängig davon.)
$json = $json.Replace("<", "\u003c")

$html = (Lies $templatePfad).Replace("/*{{LOOP_DATA}}*/", $json)

# Erst vollständig in eine Zwischendatei schreiben, dann in einem Schritt
# ersetzen: Ein Browser, der gerade neu lädt, sieht so nie eine halb geschriebene
# Seite — der fehlte womöglich das Nachladeskript am Dateiende, und die
# Live-Ansicht stünde. Die Zwischendatei liegt in state/ (gitignored), damit ein
# Abbruch nichts in einen WIP-Commit des Runners spült. UTF-8 ohne BOM.
$ziel = Join-Path $LoopDir "report.html"
if ([System.IO.Directory]::Exists($StateDir)) {
    $tmp = Join-Path $StateDir "report-seite.$PID"
    [System.IO.File]::WriteAllText($tmp, $html, $Utf8NoBom)
    try {
        # [NullString]::Value statt $null: PowerShell machte aus $null einen
        # Leerstring, und Replace würfe mit "leerer Pfad".
        if (Test-Datei $ziel) { [System.IO.File]::Replace($tmp, $ziel, [NullString]::Value) }
        else { [System.IO.File]::Move($tmp, $ziel) }
    } catch {
        # z. B. hält ein Virenscanner die Datei gerade offen — dann eben direkt.
        [System.IO.File]::WriteAllText($ziel, $html, $Utf8NoBom)
        if (Test-Datei $tmp) { [System.IO.File]::Delete($tmp) }
    }
} else {
    [System.IO.File]::WriteAllText($ziel, $html, $Utf8NoBom)
}
