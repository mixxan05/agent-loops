# =====================================================================
#  Agent Loop — Generischer Runner (PowerShell, Windows-primär)
#
#  Orchestriert Worker- und Verifier-Agenten über das dateibasierte
#  Loop-Protokoll (loop/). Der Agent ist reine Konfiguration
#  (loop/loop.config.json) — Claude Code, Codex, Cursor, Kimi, Mock
#  oder jede andere CLI. Prompts werden IMMER als Datei übergeben
#  ({PROMPT_FILE}, z. B. per stdin-Redirect) — {PROMPT_TEXT} ist
#  absichtlich nicht unterstützt (mehrzeilige Prompts würden von
#  cmd/bash verstümmelt bzw. als Shell-Code interpretiert).
#
#  Exit-Codes: 0 = fertig | 2 = Iterationslimit | 3 = Loop ist AUS
#              4 = kein Git-Repo | 5 = Konfigurations-/Protokollfehler
#              (auch: nicht committete Änderungen außerhalb von
#              loop/tasks/, Agent-CLI nicht startbar)
# =====================================================================
param(
    [string]$ProjectDir = "",
    [string]$Agent = "",
    [int]$MaxIterations = 0,
    [switch]$Manual
)

$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Invariant = [System.Globalization.CultureInfo]::InvariantCulture

# Projektpfad ohne Wildcard-Auswertung auflösen: Resolve-Path und Test-Path lesen
# "[" und "]" als Platzhalter ("app[v2]" träfe "app2"). Und PowerShell 5.1 wertet
# schon beim Start das Arbeitsverzeichnis so aus — steht die Location dann neben
# dem echten Verzeichnis, kennt nur noch der Prozess das richtige.
function Resolve-Projekt([string]$Pfad) {
    $basis = $ExecutionContext.SessionState.Path.CurrentFileSystemLocation.ProviderPath
    $prozessCwd = [System.Environment]::CurrentDirectory
    if ($prozessCwd -match '[\[\]]' -and $basis -notmatch '[\[\]]') { $basis = $prozessCwd }
    if ([string]::IsNullOrWhiteSpace($Pfad)) { $Pfad = $basis }
    if ($Pfad -match '^~([\\/]|$)') { $Pfad = $HOME + $Pfad.Substring(1) }
    if (-not [System.IO.Path]::IsPathRooted($Pfad)) { $Pfad = Join-Path $basis $Pfad }
    $Pfad = [System.IO.Path]::GetFullPath($Pfad)
    # Abschließenden Backslash entfernen (Tab-Vervollständigung hängt ihn an),
    # die Laufwerkswurzel "C:\" ausgenommen.
    if ($Pfad.Length -gt 3) { $Pfad = $Pfad.TrimEnd('\') }
    return $Pfad
}

# Kopfzeile einer Task (identisch im Bash-Runner): "## T-<Ziffern>: Titel
# [status: …] [critical: …]" — Status am ZEILENENDE verankert, damit ein
# "[status: …]" mitten im Titel weder Parsing noch Ersetzung trifft. [ \t] statt
# \s und [0-9] statt \d: \s spannte über Zeilenumbrüche, \d träfe auch andere
# Ziffernsysteme — die zeilenbasierte Bash-Fassung kennt beides nicht.
$KopfAnfang   = '(?m)^##[ \t]+'
$KopfTitel    = ':[ \t]*\S[^\r\n]*?[ \t]*\[status:[ \t]*'
$CriticalRest = '[ \t]*(?:\[critical:[^\]\r\n]*\])?[ \t\r]*$'

# ---------------------------------------------------------------- Helfer
# Durchgehend [System.IO.File]/[System.IO.Directory] statt Test-Path & Co.:
# Die .NET-Aufrufe kennen keine Wildcards, Klammern im Pfad sind also harmlos.
function Test-Datei([string]$Path) { return [System.IO.File]::Exists($Path) }
function Read-Utf8([string]$Path)  { return [System.IO.File]::ReadAllText($Path, $Utf8NoBom) }
function Write-Utf8([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom) }
function Append-Utf8([string]$Path, [string]$Text) {
    $alt = ""
    if (Test-Datei $Path) { $alt = Read-Utf8 $Path }
    Write-Utf8 $Path ($alt + $Text)
}
function Remove-Datei([string]$Path) { if (Test-Datei $Path) { [System.IO.File]::Delete($Path) } }
function Get-Zeitstempel { return (Get-Date).ToString("yyyy-MM-dd HH:mm", $Invariant) }
function Get-Kurz([string]$Sha) { if ($Sha.Length -gt 8) { return $Sha.Substring(0, 8) } return $Sha }

function Read-LoopConfig([string]$Dir) {
    $cfgPath = Join-Path $Dir "loop.config.json"
    if (-not (Test-Datei $cfgPath)) { throw "loop.config.json fehlt unter $Dir" }
    $cfg = Read-Utf8 $cfgPath | ConvertFrom-Json
    foreach ($feld in @("agent", "maxAttemptsPerTask", "maxIterationsPerRun", "agentTimeoutMinutes", "agents")) {
        if ($null -eq $cfg.PSObject.Properties[$feld]) { throw "Pflichtfeld '$feld' fehlt in loop.config.json" }
    }
    # Zahlenfelder strikt: "2.5" oder "drei" dürfen kein Limit stillschweigend verbiegen.
    foreach ($feld in @("maxAttemptsPerTask", "maxIterationsPerRun", "agentTimeoutMinutes")) {
        if ("$($cfg.$feld)" -notmatch '^[0-9]+$' -or [int]"$($cfg.$feld)" -lt 1) { throw "Pflichtfeld '$feld' muss eine ganze Zahl ≥ 1 sein (ist: '$($cfg.$feld)')" }
    }
    return $cfg
}

function Get-NextTask([string]$Todo) {
    $text = Read-Utf8 $Todo
    $regex = [regex]($KopfAnfang + '(T-[0-9]+):[ \t]*(\S[^\r\n]*?)[ \t]*\[status:[ \t]*(open|in-progress)\]' + $CriticalRest)
    $m = $regex.Match($text)
    if ($m.Success) {
        return @{ Id = $m.Groups[1].Value; Title = $m.Groups[2].Value; Status = $m.Groups[3].Value }
    }
    return $null
}

function Get-TaskStatus([string]$Todo, [string]$Id) {
    $text = Read-Utf8 $Todo
    $m = [regex]::Match($text, $KopfAnfang + [regex]::Escape($Id) + $KopfTitel + '([a-zA-Z-]+)\]' + $CriticalRest)
    if ($m.Success) { return $m.Groups[1].Value }
    return ""
}

function Get-TaskBlock([string]$Todo, [string]$Id) {
    $text = Read-Utf8 $Todo
    $start = [regex]::Match($text, $KopfAnfang + [regex]::Escape($Id) + ":")
    if (-not $start.Success) { return "" }
    $rest = $text.Substring($start.Index + 1)
    $next = [regex]::Match($rest, $KopfAnfang + "T-[0-9]+:")
    if ($next.Success) { return $text.Substring($start.Index, $next.Index + 1) }
    return $text.Substring($start.Index)
}

# Zahl der **Blocker:**-Zeilen im Task-Block.
function Get-BlockerZahl([string]$Todo, [string]$Id) {
    return [regex]::Matches((Get-TaskBlock $Todo $Id), '(?m)^\*\*Blocker:\*\*').Count
}

# Alle Kopfzeilen (erste je ID) — für den Vorher/Nachher-Vergleich um den Worker.
function Get-Kopfzeilen([string]$Todo) {
    $h = @{}
    foreach ($m in [regex]::Matches((Read-Utf8 $Todo), $KopfAnfang + '(T-[0-9]+):[^\r\n]*')) {
        if (-not $h.ContainsKey($m.Groups[1].Value)) { $h[$m.Groups[1].Value] = $m.Value }
    }
    return $h
}
function Set-Kopfzeile([string]$Todo, [string]$Id, [string]$Zeile) {
    $inhalt = Read-Utf8 $Todo
    $m = [regex]::Match($inhalt, $KopfAnfang + [regex]::Escape($Id) + ':[^\r\n]*')
    if (-not $m.Success) { return $false }
    Write-Utf8 $Todo ($inhalt.Remove($m.Index, $m.Length).Insert($m.Index, $Zeile))
    return $true
}

function Set-TaskStatus([string]$Todo, [string]$Id, [string]$NewStatus, [string]$KopfVorher = "") {
    $text = Read-Utf8 $Todo
    # [a-zA-Z-]+ statt Status-Alternation: repariert auch Protokollverstöße
    # des Workers (z. B. "DONE" oder Tippfehler), statt sie unsichtbar zu machen.
    $pattern = "(?m)^(##[ \t]+" + [regex]::Escape($Id) + ":[ \t]*\S[^\r\n]*?[ \t]*\[status:[ \t]*)([a-zA-Z-]+)(\](?:[ \t]*\[critical:[^\]\r\n]*\])?[ \t\r]*)$"
    Write-Utf8 $Todo ([regex]::Replace($text, $pattern, ('${1}' + $NewStatus + '${3}')))
    if ((Get-TaskStatus $Todo $Id) -ceq $NewStatus) { return }
    # Hat der Worker die Kopfzeile verbastelt (z. B. Text hinter dem Status), griffe
    # das Ersetzen ins Leere, und die Task bliebe still auf "done" — ungeprüft.
    # Dann die Kopfzeile von vor dem Worker mit dem neuen Status zurückschreiben.
    if ($KopfVorher -ne "") {
        # Nur das LETZTE "[status: …]" ersetzen — ein gleichlautender Text im Titel bleibt.
        $neu = [regex]::Replace($KopfVorher, '^(.*)\[status:[ \t]*[a-zA-Z-]+\]', ('${1}[status: ' + $NewStatus + ']'))
        Set-Kopfzeile $Todo $Id $neu | Out-Null
    }
    if ((Get-TaskStatus $Todo $Id) -cne $NewStatus) {
        Write-Output "FEHLER: Kopfzeile von $Id ist nicht reparierbar (Status '$NewStatus' ließ sich nicht setzen) — bitte loop/tasks/todo.md prüfen."
        exit 5
    }
}

function Add-TaskFeedback([string]$Todo, [string]$Id, [int]$Versuch, [string]$Quelle, [string]$Text) {
    # Anfang UND Ende behalten: Test-Runner und Builds melden den eigentlichen
    # Fehler meist zuletzt — die ersten 4000 Zeichen allein wären oft nur "PASSED".
    if ($Text.Length -gt 4000) { $Text = $Text.Substring(0, 800) + "`n... (gekürzt) ...`n" + $Text.Substring($Text.Length - 3200) }
    $eingerueckt = (($Text -split "`r?`n") | ForEach-Object { "  " + $_ }) -join "`n"
    $feedback = "`n**Feedback Versuch $Versuch (Quelle: $Quelle):**`n$eingerueckt`n"
    $inhalt = Read-Utf8 $Todo
    $start = [regex]::Match($inhalt, $KopfAnfang + [regex]::Escape($Id) + ":")
    if (-not $start.Success) { return }
    $rest = $inhalt.Substring($start.Index + 1)
    $next = [regex]::Match($rest, $KopfAnfang + "T-[0-9]+:")
    if ($next.Success) { $pos = $start.Index + 1 + $next.Index } else { $pos = $inhalt.Length }
    Write-Utf8 $Todo ($inhalt.Insert($pos, $feedback))
}

# Zustandsdateien in state/ werden einmal beim Start gelesen und danach nur noch
# geschrieben: Der Runner hält Versuche und Diff-Basen im Speicher — ein Agent,
# der die Dateien während des Laufs verändert, beeinflusst ihn so nicht.
function Read-Paare([string]$Pfad, [string]$Muster) {
    $h = [ordered]@{}
    if (Test-Datei $Pfad) {
        foreach ($m in [regex]::Matches((Read-Utf8 $Pfad), $Muster)) { $h[$m.Groups[1].Value] = $m.Groups[2].Value }
    }
    return $h
}
function Save-Attempts {
    $paare = @($script:attempts.Keys | ForEach-Object { "`"$_`": $($script:attempts[$_])" })
    Write-Utf8 $attemptsPath ("{" + ($paare -join ", ") + "}")
}
function Save-Basen {
    Write-Utf8 $basenPath ((@($script:basen.Keys | ForEach-Object { "$_ $($script:basen[$_])" }) -join "`n") + "`n")
}

# cmd.exe übernimmt die Umleitung in die Logdateien ("/s": nur das äußere
# Anführungszeichenpaar wird entfernt, der Rest bleibt wörtlich — so darf ein
# Preset auch mit einem gequoteten Programmpfad beginnen; "/d": keine
# AutoRun-Einträge). Der Agent erbt die Konsole — Strg+C erreicht ihn — und
# startet im Projekt-Root.
function Invoke-AgentCommand([string]$CmdTemplate, [string]$PromptPath, [int]$TimeoutMin, [string]$LogPath) {
    $cmd = $CmdTemplate.Replace("{PROMPT_FILE}", $PromptPath)
    $cmd = $cmd.Replace("{PROJECT_DIR}", $ProjectDir)
    $cmd = $cmd.Replace("{LOOP_DIR}", $LoopDir)
    $errPath = $LogPath + ".err"
    $psi = New-Object System.Diagnostics.ProcessStartInfo("cmd.exe", ("/d /s /c `"" + $cmd + " > `"" + $LogPath + "`" 2> `"" + $errPath + "`"`""))
    $psi.WorkingDirectory = $ProjectDir
    $psi.UseShellExecute = $false
    $proc = [System.Diagnostics.Process]::Start($psi)
    $fertig = $proc.WaitForExit($TimeoutMin * 60 * 1000)
    if (-not $fertig) {
        # Prozessbaum-Kill: $proc.Kill() würde nur die cmd.exe-Hülle beenden —
        # der eigentliche Agent liefe verwaist weiter und könnte das Repo
        # mutieren, während der Loop schon weiterarbeitet.
        cmd /c ("taskkill /T /F /PID " + $proc.Id + " >nul 2>&1")
        return 124
    }
    return $proc.ExitCode
}

# Die letzten Zeilen eines Agenten-Logs — gehören ins Feedback, damit ein
# "nicht eingeloggt" oder "Limit erreicht" nicht hinter "Status ist 'open'" verschwindet.
function Get-LogEnde([string]$LogPath) {
    $teile = @()
    foreach ($p in @($LogPath, ($LogPath + ".err"))) {
        if (Test-Datei $p) {
            $z = @((Read-Utf8 $p) -split "`r?`n" | Where-Object { $_.Trim() -ne "" })
            if ($z.Count -gt 0) { $teile += ($z | Select-Object -Last 15) }
        }
    }
    return ($teile -join "`n")
}

function Invoke-Gates {
    $ps1 = Join-Path $LoopDir "gates.ps1"
    if (-not (Test-Datei $ps1)) { return @{ Ok = $false; Output = "loop/gates.ps1 fehlt (fail-closed: rot)." } }
    # Vertrag: Gates laufen im Projekt-Root — unabhängig davon, von wo der
    # Runner gestartet wurde.
    Push-Location -LiteralPath $ProjectDir
    try {
        $inner = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $ps1 + '" 2>&1'
        $out = (cmd /c $inner) -join "`n"
        $ok = ($LASTEXITCODE -eq 0)
        Write-Utf8 (Join-Path $StateDir "gates-output.log") $out
        return @{ Ok = $ok; Output = $out }
    } finally {
        Pop-Location
    }
}

function Get-Verdict {
    $vPath = Join-Path $StateDir "verdict.md"
    if (-not (Test-Datei $vPath)) {
        return @{ Pass = $false; Begruendung = "Verifier hat kein verdict.md geschrieben (fail-closed: FAIL)." }
    }
    $text = Read-Utf8 $vPath
    $zeilen = $text -split "`r?`n" | Where-Object { $_.Trim() -ne "" }
    if ($zeilen.Count -eq 0) {
        return @{ Pass = $false; Begruendung = "verdict.md ist leer (fail-closed: FAIL)." }
    }
    $erste = @($zeilen)[0]
    # \b: "VERDICT: PASSED_WITH_CONCERNS" ist kein PASS (fail-closed).
    $m = [regex]::Match($erste, "^VERDICT:\s*(PASS|FAIL)\b", "IgnoreCase")
    if (-not $m.Success) {
        return @{ Pass = $false; Begruendung = "verdict.md ohne gültige VERDICT-Zeile (fail-closed: FAIL). Erste Zeile: $erste" }
    }
    $rest = (@($zeilen) | Select-Object -Skip 1) -join " "
    return @{ Pass = ($m.Groups[1].Value.ToUpper() -eq "PASS"); Begruendung = $rest }
}

# git direkt starten statt über cmd /c: keine Shell deutet %, ^, & oder | in den
# Argumenten, das Arbeitsverzeichnis ersetzt "git -C" (dessen Anführungszeichen
# ein abschließender Backslash maskieren würde), und die Ausgabe wird als UTF-8
# gelesen. stdout (Out) und stderr (Err) bleiben getrennt: Aufrufer parsen Out —
# eine harmlose Warnung wie "LF will be replaced by CRLF" darf dort nie als
# geänderte Datei auftauchen. Für Fehlermeldungen gibt es Text (beides).
function Invoke-Git([string]$ArgLine) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo("git", $ArgLine)
    $psi.WorkingDirectory = $ProjectDir
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $Utf8NoBom
    $psi.StandardErrorEncoding = $Utf8NoBom
    $p = [System.Diagnostics.Process]::Start($psi)
    $fehlerAusgabe = $p.StandardError.ReadToEndAsync()   # parallel leeren, sonst droht ein Deadlock
    $out = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    $err = $fehlerAusgabe.Result
    return @{ Code = $p.ExitCode; Out = $out.TrimEnd("`r", "`n"); Err = $err.TrimEnd("`r", "`n"); Text = ($out + $err).Trim() }
}
function Get-Head { return (Invoke-Git "rev-parse HEAD").Out.Trim() }

# Committet alles, falls es etwas gibt. Ok = $false nur, wenn der Commit selbst
# scheitert (z. B. ein pre-commit-Hook lehnt ab) — das ist ein Fehlversuch mit
# der echten Ursache, kein "leerer Diff".
function Invoke-GitCommitAll([string]$Message) {
    $status = (Invoke-Git "status --porcelain").Out
    if ($status.Trim() -eq "") { return @{ Ok = $true; Out = "" } }
    Invoke-Git "add -A" | Out-Null
    $c = Invoke-Git ("commit --quiet -m `"" + $Message + "`"")
    return @{ Ok = ($c.Code -eq 0); Out = $c.Text }
}

# Nicht committete Änderungen außerhalb von loop/tasks/ (-z: Pfade roh, ohne
# Quoting; bei Umbenennungen folgt der Quellpfad als eigenes Feld).
function Get-FremdeAenderungen {
    $felder = (Invoke-Git "status --porcelain -z").Out -split "`0"
    $fremd = @()
    for ($i = 0; $i -lt $felder.Count; $i++) {
        $f = $felder[$i]
        if ($f.Length -lt 4) { continue }
        if ($f.Substring(0, 2) -match '[RC]') { $i++ }
        $pfad = $f.Substring(3)
        if (-not $pfad.StartsWith("loop/tasks/")) { $fremd += $pfad }
    }
    return ,$fremd
}

# Arbeitsstand als Signatur: Status plus Inhalt aller Änderungen gegenüber HEAD.
function Get-Arbeitsstand {
    return (Invoke-Git "status --porcelain -uall").Out + "`n" + (Invoke-Git "diff HEAD").Out
}

# Write-Host statt Write-Output: Die Aufrufer verwerfen die Pipeline-Ausgabe
# (| Out-Null) — die Anleitung erschien sonst nie.
function Invoke-ManualStep([string]$Rolle, [string]$PromptPath) {
    Write-Host ""
    Write-Host ">>> MANUELLER MODUS ($Rolle) — für IDEs ohne Headless-CLI (z. B. Antigravity):"
    Write-Host ">>> 1. Öffne: $PromptPath"
    Write-Host ">>> 2. Füge den Inhalt als Prompt in deine IDE ein und lass den Agenten arbeiten."
    Write-Host ">>> 3. Wenn der Agent fertig ist, hier Enter drücken."
    Read-Host "    Bereit?" | Out-Null
    return 0
}

# Prompt mit fest zugewiesener Task: Runner und Agent wählen die Task nicht mehr
# unabhängig voneinander (eine BOM, ein Codeblock oder ein Parserunterschied
# ließen sie sonst verschiedene Tasks bearbeiten). Die Rollenzeile bleibt vorn.
function New-Prompt([string]$Vorlage, [string]$Zeile) {
    $teile = $Vorlage -split "`n", 2
    if ($teile.Count -lt 2) { return $Zeile + "`n`n" + $Vorlage }
    return $teile[0] + "`n`n" + $Zeile + "`n" + $teile[1]
}

# ------------------------------------------------------------ Vorprüfungen
# UTF-8 ab der ersten Ausgabe: Gates und Agenten (node, git, Python …) schreiben
# UTF-8 — mit der Standard-Codepage einer deutschen Konsole (850) würde ihr Text
# im Feedback zu "Gr├Â├ƒe". Und wer die Ausgabe des Runners umleitet (Logdatei,
# CI, ein aufrufender Agent), bekäme sonst die Meldungen der Vorprüfungen in
# CP850 und den Rest in UTF-8. Das finally ganz unten setzt die alte Einstellung
# auf jedem Weg hinaus zurück — auch bei den frühen exit-Aufrufen.
$alteKodierung = $null
try { $alteKodierung = [Console]::OutputEncoding; [Console]::OutputEncoding = $Utf8NoBom } catch { $alteKodierung = $null }
$laufGestartet = $false
try {
    $ProjectDir = Resolve-Projekt $ProjectDir
    if (-not [System.IO.Directory]::Exists($ProjectDir)) { Write-Output "FEHLER: Projektverzeichnis '$ProjectDir' existiert nicht."; exit 5 }
    $LoopDir   = Join-Path $ProjectDir "loop"
    $StateDir  = Join-Path $LoopDir "state"
    $TodoPath  = Join-Path $LoopDir "tasks\todo.md"
    $DonePath  = Join-Path $LoopDir "tasks\done.md"

    if (-not (Test-Datei (Join-Path $StateDir "loop.enabled"))) {
        Write-Output "Agent Loop ist AUS (Standard). Aktivieren: loop\loop-on.cmd (oder loop-on.sh) — dann erneut starten."
        exit 3
    }
    try { $probe = Invoke-Git "rev-parse HEAD" } catch { $probe = @{ Code = -1; Out = $_.Exception.Message } }
    if ($probe.Code -ne 0) {
        Write-Output "FEHLER: '$ProjectDir' ist kein Git-Repository mit mindestens einem Commit (oder git fehlt im PATH). Der Loop braucht Git (Diffs, Checkpoints)."
        exit 4
    }
    try { $cfg = Read-LoopConfig $LoopDir } catch { Write-Output "FEHLER: $($_.Exception.Message)"; exit 5 }
    if (-not (Test-Datei $TodoPath)) { Write-Output "FEHLER: $TodoPath fehlt."; exit 5 }

    $agentName = $cfg.agent
    if ($Agent -ne "") { $agentName = $Agent }
    $agentCfg = $cfg.agents.PSObject.Properties[$agentName]
    if (($null -eq $agentCfg -or [string]::IsNullOrWhiteSpace($agentCfg.Value.cmd)) -and -not $Manual) {
        Write-Output "FEHLER: Agent-Preset '$agentName' fehlt oder hat kein cmd (loop.config.json). Alternativ: -Manual verwenden."
        exit 5
    }
    $verifierName = $agentName
    if ($cfg.PSObject.Properties["verifierAgent"] -and -not [string]::IsNullOrWhiteSpace($cfg.verifierAgent)) { $verifierName = $cfg.verifierAgent }
    $verifierCfg = $cfg.agents.PSObject.Properties[$verifierName]
    # Strikt true/false (Groß-/Kleinschreibung egal) — ein "yes" oder "an" schaltete
    # den Verifier sonst still ab, und aus fail-closed würde fail-open.
    $verifierEnabled = $true
    if ($cfg.PSObject.Properties["verifierEnabled"]) {
        $wert = "$($cfg.verifierEnabled)"
        if ($wert -notmatch '^(?i)(true|false)$') { Write-Output "FEHLER: verifierEnabled muss true oder false sein (ist: '$wert')."; exit 5 }
        $verifierEnabled = ($wert -match '^(?i)true$')
    }
    if ($verifierEnabled -and -not $Manual) {
        if ($null -eq $verifierCfg -or [string]::IsNullOrWhiteSpace($verifierCfg.Value.cmd)) {
            Write-Output "FEHLER: Verifier-Preset '$verifierName' fehlt oder hat kein cmd (loop.config.json)."
            exit 5
        }
    }
    # {PROMPT_TEXT} ist nicht mehr unterstützt: cmd.exe verstümmelt mehrzeilige
    # Prompts stillschweigend, bash -c führt Prompt-Inhalte als Shell-Code aus.
    foreach ($pruefCfg in @($agentCfg, $verifierCfg)) {
        if ($null -ne $pruefCfg -and $pruefCfg.Value.cmd -match "\{PROMPT_TEXT\}") {
            Write-Output "FEHLER: Preset '$($pruefCfg.Name)' verwendet {PROMPT_TEXT} — das ist nicht mehr unterstützt (verstümmelt mehrzeilige Prompts bzw. öffnet Shell-Injection)."
            Write-Output "Bitte auf {PROMPT_FILE} umstellen, z. B.:  claude -p --permission-mode acceptEdits --allowedTools Bash,Read,Edit,Write,Glob,Grep --max-turns 80 < `"{PROMPT_FILE}`""
            exit 5
        }
    }

    $maxIter = [int]$cfg.maxIterationsPerRun
    if ($MaxIterations -gt 0) { $maxIter = $MaxIterations }
    $maxAttempts = [int]$cfg.maxAttemptsPerTask
    $timeoutMin  = [int]$cfg.agentTimeoutMinutes

    [System.IO.Directory]::CreateDirectory($StateDir) | Out-Null
    $attemptsPath = Join-Path $StateDir "attempts.json"
    $basenPath    = Join-Path $StateDir "task-base.txt"
    $inFlightPath = Join-Path $StateDir "in-flight.txt"
    $shaPath      = Join-Path $StateDir "last-verified-sha"

    # Stand der Loop-Definition zu Laufbeginn: Gates, Prompts, Config und Skripte
    # unter loop/ pflegt der Mensch. Ändert ein Worker sie, wird das zurückgesetzt
    # (siehe Prüfkette) — sonst könnte er im selben Versuch die Gates entschärfen
    # und dem Verifier ein "PASS" in den Prompt schreiben. Festgehalten VOR dem
    # Wiederanlauf: Die Reste eines abgebrochenen Versuchs dürfen keine
    # Manipulation zur neuen Wahrheit machen. Die Prompts liest der Runner deshalb
    # hier einmal und nicht erst nach dem Worker.
    $startSha = Get-Head
    $workerVorlage   = Read-Utf8 (Join-Path $LoopDir "PROMPT.md")
    $verifierVorlage = Read-Utf8 (Join-Path $LoopDir "VERIFIER.md")

    # Wiederanlauf nach einem abgebrochenen Lauf (Strg+C, Fenster geschlossen,
    # Absturz): Die Marke in-flight.txt nennt die Task, deren Versuch nicht zu Ende
    # kam. Ihre Reste gehören ihr — sie werden als WIP committet, sonst blockierte
    # die Prüfung auf ein sauberes Arbeitsverzeichnis. Und steht die Task schon auf
    # "done", hat der Worker sie abgehakt, aber niemand hat sie geprüft: Sie geht
    # zurück auf "open" und wird erneut bearbeitet und verifiziert.
    if (Test-Datei $inFlightPath) {
        $offen = (Read-Utf8 $inFlightPath).Trim()
        if ($offen -cmatch '^T-[0-9]+$') {
            $rest = Invoke-GitCommitAll "loop($offen): Reste eines abgebrochenen Versuchs [wip]"
            if (-not $rest.Ok) { Write-Output "FEHLER: Reste des abgebrochenen Versuchs von $offen ließen sich nicht committen: $($rest.Out)"; exit 5 }
            if ((Get-TaskStatus $TodoPath $offen) -ceq "done") {
                Set-TaskStatus $TodoPath $offen "open"
                Write-Output "HINWEIS: Der vorige Lauf wurde während $offen abgebrochen — die Task war abgehakt, aber nie verifiziert. Sie wird erneut bearbeitet und geprüft."
            }
        }
        Remove-Datei $inFlightPath
    }

    # Sauberes Arbeitsverzeichnis verlangen: Worker und Runner committen mit
    # "git add -A". Nicht committete Änderungen landeten sonst ungeprüft im Commit
    # der ersten Task und in ihrem Verifier-Diff — etwa die frisch installierten
    # loop/-Dateien (Scope-Verstoß, die Task eskaliert nach drei Versuchen) oder eine
    # vergessene .env. Ausnahme loop/tasks/: Dort trägt der Mensch Tasks ein und
    # schreibt der Runner sein Protokoll.
    $fremd = Get-FremdeAenderungen
    if ($fremd.Count -gt 0) {
        Write-Output "FEHLER: Nicht committete Änderungen außerhalb von loop/tasks/. Der Loop committet mit 'git add -A' —"
        Write-Output "sie landeten sonst ungeprüft im Commit und im Verifier-Diff der ersten Task:"
        $fremd | Select-Object -First 10 | ForEach-Object { Write-Output "  $_" }
        if ($fremd.Count -gt 10) { Write-Output "  … und $($fremd.Count - 10) weitere" }
        Write-Output "Bitte committen, verwerfen oder in .gitignore aufnehmen — dann erneut starten."
        exit 5
    }

    if (-not (Test-Datei $shaPath)) { Write-Utf8 $shaPath (Get-Head) }

    $attempts = @{}
    foreach ($e in (Read-Paare $attemptsPath '"(T-[0-9]+)"\s*:\s*([0-9]+)').GetEnumerator()) { $attempts[$e.Key] = [int]$e.Value }
    $basen = Read-Paare $basenPath '(?m)^(T-[0-9]+)[ \t]+([0-9a-f]{7,64})[ \t\r]*$'

    # Report-Erzeugung: bewusst fail-open — ein Fehler hier darf den Lauf nie beeinflussen.
    $reportHinweise = @{}
    function Update-Report([int]$Iter, [string]$TaskId, [int]$Vers, [bool]$Aktiv, [string]$Phase) {
        $skript = Join-Path $LoopDir "report.ps1"
        if (-not (Test-Datei $skript)) { return }
        $argumente = @("-NoProfile","-ExecutionPolicy","Bypass","-File",$skript,
                       "-ProjectDir",$ProjectDir,"-Iteration",$Iter,"-Versuch",$Vers)
        if ($TaskId -ne "") { $argumente += @("-AktuelleTask",$TaskId) }
        if ($Phase -ne "") { $argumente += @("-Phase",$Phase) }
        if ($Aktiv) { $argumente += "-LaufAktiv" }
        # stderr verwerfen, Exit-Code auswerten: Ein scheiternder Kindprozess wirft
        # keine Ausnahme — ohne das erschiene bei jedem Aufruf ein roher Fehlerblock.
        $alt = $ErrorActionPreference; $ErrorActionPreference = "Continue"
        try { $aus = @(& powershell @argumente 2>$null); $code = $LASTEXITCODE } catch { $aus = @(); $code = -1 }
        finally { $ErrorActionPreference = $alt }
        if ($code -ne 0) { $aus += "  - Hinweis: Report konnte nicht erzeugt werden (Exit $code)." }
        # report.ps1 schreibt nur im Problemfall etwas (etwa "report-template.html
        # fehlt") — das soll man sehen, aber nicht bei jedem Aufruf erneut.
        foreach ($z in $aus) {
            $z = "$z"
            if ($z.Trim() -ne "" -and -not $script:reportHinweise.ContainsKey($z)) { $script:reportHinweise[$z] = $true; Write-Output $z }
        }
    }

    Write-Output "Agent Loop gestartet — Projekt: $ProjectDir | Agent: $agentName | Verifier: $(if ($verifierEnabled) { $verifierName } else { 'deaktiviert' }) | max. $maxIter Iterationen"
    if ((Test-Datei (Join-Path $LoopDir "gates.ps1")) -and (Read-Utf8 (Join-Path $LoopDir "gates.ps1")).Contains("Platzhalter-Gates aktiv")) {
        Write-Output "WARNUNG: loop/gates.ps1 enthält noch die Platzhalter-Gates — geprüft wird dann nur vom Verifier. Checks eintragen (siehe loop/GATES.md)."
    }

    # ------------------------------------------------------------ Hauptschleife
    $iteration = 0
    $erledigt = @(); $eskaliert = @()
    # Ab hier läuft ein Lauf: Erst jetzt räumt das finally current-task.txt ab und
    # schreibt den Abschluss-Report. Ein zweiter Runner, der an den Vorprüfungen
    # scheitert, darf die Anzeige eines laufenden nicht beenden.
    $laufGestartet = $true
    Update-Report 0 "" 0 $true ""

    while ($true) {
        $task = Get-NextTask $TodoPath
        if ($null -eq $task) { break }

        $iteration++
        if ($iteration -gt $maxIter) {
            Write-Output "ABBRUCH: Iterationslimit ($maxIter) erreicht — Sicherheitsnetz gegen Endlosschleifen."
            exit 2
        }

        $bisher = 0
        if ($attempts.ContainsKey($task.Id)) { $bisher = $attempts[$task.Id] }
        if ($bisher -ge $maxAttempts) {
            # Eine eskalierte Task öffnet nur ein Mensch wieder — nachdem er sie
            # nachgeschärft hat. Sie bekommt ein neues Versuchsbudget statt eines
            # einzigen Restversuchs ("Versuch 4/3").
            $attempts.Remove($task.Id); Save-Attempts
            Write-Output "  (Versuchszähler für $($task.Id) zurückgesetzt — die Task wurde nach einer Eskalation wieder geöffnet)"
            $bisher = 0
        }
        $versuch = $bisher + 1
        Write-Output "[Iteration $iteration] $($task.Id) '$($task.Title)' — Versuch $versuch"

        # Diff-Basis dieser Task: der Stand vor ihrem ersten Versuch. So sieht der
        # Verifier alle ihre Versuche — auch über Läufe hinweg —, aber keine
        # Commits, die der Mensch zwischen zwei Läufen gemacht hat.
        if (-not $basen.Contains($task.Id)) { $basen[$task.Id] = Get-Head; Save-Basen }
        $basis = $basen[$task.Id]

        # --- Worker ---
        Write-Utf8 $inFlightPath $task.Id
        Write-Utf8 (Join-Path $StateDir "current-task.txt") $task.Id
        # Der Report zeigt ab jetzt, woran gerade gearbeitet wird — nicht erst,
        # wenn der Versuch vorbei ist.
        Update-Report $iteration $task.Id $versuch $true "worker"
        $kopfVorher = Get-Kopfzeilen $TodoPath
        $blockerVorher = Get-BlockerZahl $TodoPath $task.Id
        $promptPath = Join-Path $StateDir "current-prompt.md"
        Write-Utf8 $promptPath (New-Prompt $workerVorlage "**Runner:** Deine Task in diesem Durchlauf ist **$($task.Id)** („$($task.Title)“) — bearbeite genau diese eine Task.")
        $workerLog = Join-Path $StateDir "worker-output.log"
        $timeoutHit = $false
        if ($Manual) {
            Invoke-ManualStep "WORKER" $promptPath | Out-Null
        } else {
            $env:AGENT_LOOP_ROLLE = "worker"
            $code = Invoke-AgentCommand $agentCfg.Value.cmd $promptPath $timeoutMin $workerLog
            Remove-Item Env:AGENT_LOOP_ROLLE -ErrorAction SilentlyContinue
            if ($code -eq 124) { $timeoutHit = $true }
            # Die Agent-CLI ließ sich gar nicht starten (9009 = "Befehl nicht
            # gefunden") oder brach ohne jede Änderung mit Fehler ab (nicht
            # eingeloggt, Limit erreicht, Netz weg): Das liegt nicht an der Task.
            # Jeder weitere Versuch verbrannte nur den Backlog — Lauf abbrechen,
            # Versuch nicht zählen.
            if (-not $timeoutHit -and $code -ne 0 -and ($code -eq 9009 -or (Invoke-Git "status --porcelain").Out.Trim() -eq "")) {
                Write-Output "ABBRUCH: Die Agent-CLI '$agentName' ist mit Exit-Code $code gescheitert, ohne etwas zu ändern — vermutlich nicht installiert, nicht angemeldet oder ein Limit erreicht. Der Versuch zählt nicht."
                $logEnde = Get-LogEnde $workerLog
                if ($logEnde -ne "") { Write-Output "Letzte Ausgabe:"; ($logEnde -split "`n") | ForEach-Object { Write-Output "  $_" } }
                exit 5
            }
        }

        # Nicht committete Änderungen sichern — auch nach Timeout, damit
        # History und Diff vollständig bleiben (Parität zum Bash-Runner).
        $wip = Invoke-GitCommitAll "loop($($task.Id)): Versuch $versuch [wip]"

        # --- Fehlversuch-Prüfkette (fail-closed) ---
        $fehlerQuelle = ""; $fehlerText = ""; $blocker = $false

        if ($timeoutHit) {
            $fehlerQuelle = "runner"
            $fehlerText = "Agent-Timeout nach $timeoutMin Minuten — Prozessbaum beendet."
        }

        if ($fehlerQuelle -eq "" -and -not $wip.Ok) {
            $fehlerQuelle = "runner"
            $fehlerText = "WIP-Commit fehlgeschlagen (z. B. pre-commit-Hook): $($wip.Out)"
        }

        # Vertrauensgrenze 1: Die Loop-Definition gehört dem Menschen.
        if ($fehlerQuelle -eq "") {
            # -z: Pfade roh — ohne -z setzte git Namen mit Umlauten in Anführungszeichen.
            $def = @(((Invoke-Git ("diff --name-only -z " + $startSha + " HEAD -- loop `":(exclude)loop/tasks`"")).Out -split "`0") | Where-Object { $_ -ne "" })
            if ($def.Count -gt 0) {
                foreach ($d in $def) {
                    if ((Invoke-Git ("cat-file -e `"" + $startSha + ":" + $d + "`"")).Code -eq 0) { Invoke-Git ("checkout " + $startSha + " -- `"" + $d + "`"") | Out-Null }
                    else { Invoke-Git ("rm -q -f -- `"" + $d + "`"") | Out-Null }
                }
                Invoke-GitCommitAll "loop($($task.Id)): Loop-Definition wiederhergestellt" | Out-Null
                $fehlerQuelle = "runner"
                $fehlerText = "Protokollverstoß: Der Worker hat die Loop-Definition verändert ($($def -join ', ')) — zurückgesetzt. Gates, Prompts, Config und Skripte unter loop/ pflegt ausschließlich der Mensch."
            }
        }

        # Vertrauensgrenze 2: Fremde Tasks sind tabu — ein "nebenbei" abgehakter
        # Nachbar gälte sonst als erledigt, ohne je geprüft zu werden.
        if ($fehlerQuelle -eq "") {
            $kopfNachher = Get-Kopfzeilen $TodoPath
            $verletzt = @($kopfVorher.Keys | Where-Object { $_ -ne $task.Id -and $kopfNachher[$_] -cne $kopfVorher[$_] } | Sort-Object)
            if ($verletzt.Count -gt 0) {
                foreach ($id in $verletzt) { Set-Kopfzeile $TodoPath $id $kopfVorher[$id] | Out-Null }
                $fehlerQuelle = "runner"
                $fehlerText = "Protokollverstoß: Der Worker hat fremde Task(s) verändert ($($verletzt -join ', ')) — Kopfzeilen zurückgesetzt. Bearbeite ausschließlich die zugewiesene Task."
            }
        }

        if ($fehlerQuelle -eq "") {
            $statusJetzt = Get-TaskStatus $TodoPath $task.Id
            # -cne: case-sensitiv — "DONE" ist ein Protokollverstoß, kein Erfolg.
            if ($statusJetzt -cne "done") {
                $fehlerQuelle = "runner"
                $fehlerText = "Task wurde nicht abgeschlossen (Status ist '$statusJetzt' statt 'done'). Entweder Blocker oder Abbruch — siehe loop/state/worker-output.log (Fehlerausgabe: worker-output.log.err)."
                # PROMPT.md, Regel 10: Mit einer neuen **Blocker:**-Notiz gibt der Worker
                # die Task ab. Derselbe Auftrag scheiterte wieder — sie geht sofort an den Menschen.
                if ((Get-BlockerZahl $TodoPath $task.Id) -gt $blockerVorher) {
                    $blocker = $true
                    $fehlerText = "Der Worker hat einen Blocker gemeldet (siehe **Blocker:** im Task-Block). Kein neuer Versuch."
                }
                $logEnde = Get-LogEnde $workerLog
                if ($logEnde -ne "") { $fehlerText += "`nLetzte Ausgabe des Agenten:`n$logEnde" }
            }
        }

        if ($fehlerQuelle -eq "") {
            Update-Report $iteration $task.Id $versuch $true "gates"
            $gates = Invoke-Gates
            if (-not $gates.Ok) { $fehlerQuelle = "gates"; $fehlerText = $gates.Output }
        }

        if ($fehlerQuelle -eq "") {
            $patchPath = Join-Path $StateDir "current-diff.patch"
            # Fail-closed: alten Patch entfernen, damit ein fehlschlagender
            # git-diff nie einen veralteten Diff an den Verifier durchreicht.
            Remove-Datei $patchPath
            $diffErg = Invoke-Git ("diff " + $basis + " HEAD --output=`"" + $patchPath + "`"")
            # "Leer" heißt: außerhalb von loop/tasks/ nichts geändert. Den
            # Statuswechsel in todo.md enthält jeder WIP-Commit — gemessen am
            # ganzen Diff wäre keine Task je leer gewesen.
            $inhalt = Invoke-Git ("diff --quiet " + $basis + " HEAD -- . `":(exclude)loop/tasks`"")
            if ($diffErg.Code -ne 0 -or -not (Test-Datei $patchPath) -or $inhalt.Code -gt 1) {
                $fehlerQuelle = "runner"
                $fehlerText = "git diff fehlgeschlagen (fail-closed): $($diffErg.Text) $($inhalt.Text)"
            } elseif ($inhalt.Code -eq 0) {
                $fehlerQuelle = "runner"
                $fehlerText = "Leerer Diff — außerhalb von loop/tasks/ wurde nichts geändert. Eine Task ohne Änderung kann nicht 'done' sein."
            }
        }

        if ($fehlerQuelle -eq "" -and $verifierEnabled) {
            Remove-Datei (Join-Path $StateDir "verdict.md")
            # current-task.txt erneut schreiben — der Worker hätte sie verändern können.
            Write-Utf8 (Join-Path $StateDir "current-task.txt") $task.Id
            Write-Utf8 $promptPath (New-Prompt $verifierVorlage "**Runner:** Zu prüfen ist **$($task.Id)** („$($task.Title)“); der Diff liegt in loop/state/current-diff.patch.")
            $verifierLog = Join-Path $StateDir "verifier-output.log"
            Update-Report $iteration $task.Id $versuch $true "verifier"
            $standVorher = Get-Arbeitsstand
            if ($Manual) {
                Invoke-ManualStep "VERIFIER" $promptPath | Out-Null
            } else {
                # Der Stop-Hook erkennt daran die Verifier-Session und fordert dort
                # keine Nacharbeit am Code (siehe stop-gate.sh).
                $env:AGENT_LOOP_ROLLE = "verifier"
                Invoke-AgentCommand $verifierCfg.Value.cmd $promptPath $timeoutMin $verifierLog | Out-Null
                Remove-Item Env:AGENT_LOOP_ROLLE -ErrorAction SilentlyContinue
            }
            if ((Get-Arbeitsstand) -cne $standVorher) {
                # Der Verifier darf nur sein Urteil schreiben. Seine Änderungen
                # landeten sonst im Commit der nächsten Task — gesichert, nicht verworfen.
                Invoke-Git ("stash push --include-untracked -m `"loop($($task.Id)): Änderungen des Verifiers`"") | Out-Null
                $fehlerQuelle = "runner"
                $fehlerText = "Der Verifier hat Dateien verändert (fail-closed) — sein Urteil zählt nicht. Die Änderungen liegen in 'git stash list'."
            } else {
                $verdict = Get-Verdict
                if (-not $verdict.Pass) { $fehlerQuelle = "verifier"; $fehlerText = $verdict.Begruendung }
            }
        }

        # --- Ergebnis ---
        if ($fehlerQuelle -eq "") {
            $headSha = Get-Head
            Write-Utf8 $shaPath $headSha
            Append-Utf8 $DonePath "- $($task.Id) | $($task.Title) | $headSha | $(Get-Zeitstempel)`n"
            if ($attempts.ContainsKey($task.Id)) { $attempts.Remove($task.Id); Save-Attempts }
            $basen.Remove($task.Id); Save-Basen
            $erledigt += $task.Id
            Write-Output "  -> ERFOLG: Gates grün, $(if ($verifierEnabled) { 'Verifier PASS' } else { 'Verifier deaktiviert' }) — verifiziert bei $(Get-Kurz $headSha)"
        } else {
            Add-TaskFeedback $TodoPath $task.Id $versuch $fehlerQuelle $fehlerText
            # Ein Blocker verbraucht das ganze Versuchsbudget: Nach dem Wiederöffnen durch
            # den Menschen beginnt die Task wie nach jeder Eskalation von vorn.
            $zaehler = $(if ($blocker) { $maxAttempts } else { $versuch })
            $attempts[$task.Id] = $zaehler; Save-Attempts
            if ($zaehler -ge $maxAttempts) {
                Set-TaskStatus $TodoPath $task.Id "escalated" $kopfVorher[$task.Id]
                $headSha = Get-Head
                Write-Utf8 $shaPath $headSha
                Append-Utf8 (Join-Path $StateDir "escalations.md") "`n---`nEskaliert am $(Get-Zeitstempel) (Quelle: $fehlerQuelle):`nNicht verifizierte Reste in Commits $(Get-Kurz $basis)..$(Get-Kurz $headSha) — bei Bedarf zurücksetzen.`n`n$(Get-TaskBlock $TodoPath $task.Id)`n"
                $basen.Remove($task.Id); Save-Basen
                $eskaliert += $task.Id
                Write-Output "  -> FEHLVERSUCH ($fehlerQuelle), Versuch $versuch/$maxAttempts — ESKALIERT"
            } else {
                Set-TaskStatus $TodoPath $task.Id "open" $kopfVorher[$task.Id]
                Write-Output "  -> FEHLVERSUCH ($fehlerQuelle), Versuch $versuch/$maxAttempts — Feedback in todo.md geschrieben"
            }
        }
        # Versuch regulär zu Ende — erst jetzt fällt die Marke für den Wiederanlauf.
        Remove-Datei $inFlightPath
    }

    # ------------------------------------------------------------ Zusammenfassung
    Write-Output ""
    Write-Output "=============================================="
    Write-Output " Agent Loop beendet nach $iteration Iteration(en)"
    Write-Output "   Verifiziert erledigt: $(if ($erledigt.Count) { $erledigt -join ', ' } else { 'keine' })"
    Write-Output "   Eskaliert (deine Inbox: loop/state/escalations.md): $(if ($eskaliert.Count) { $eskaliert -join ', ' } else { 'keine' })"
    Write-Output "=============================================="
} finally {
    # Läuft auf JEDEM Weg hinaus — regulär, Iterationslimit (exit 2), Strg+C oder
    # unerwarteter Fehler. Sonst bliebe current-task.txt liegen, und die
    # Übersichtsseite behauptete für immer einen aktiven Lauf. Die Marke
    # in-flight.txt bleibt dagegen absichtlich stehen, falls ein Versuch nicht zu
    # Ende kam — sie steuert den Wiederanlauf.
    if ($laufGestartet) {
        Remove-Item Env:AGENT_LOOP_ROLLE -ErrorAction SilentlyContinue
        Remove-Datei (Join-Path $StateDir "current-task.txt")
        Update-Report $iteration "" 0 $false ""
    }
    if ($null -ne $alteKodierung) { try { [Console]::OutputEncoding = $alteKodierung } catch { } }
}
exit 0
