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
# =====================================================================
param(
    [string]$ProjectDir = "",
    [string]$Agent = "",
    [int]$MaxIterations = 0,
    [switch]$Manual
)

$ErrorActionPreference = "Stop"
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if ([string]::IsNullOrWhiteSpace($ProjectDir)) { $ProjectDir = (Get-Location).Path }
$ProjectDir = (Resolve-Path $ProjectDir).Path
$LoopDir   = Join-Path $ProjectDir "loop"
$StateDir  = Join-Path $LoopDir "state"
$TodoPath  = Join-Path $LoopDir "tasks\todo.md"
$DonePath  = Join-Path $LoopDir "tasks\done.md"

# Statuszeile ist am ZEILENENDE verankert — ein "[status: …]" mitten im
# Titel kann so weder Parsing noch Ersetzung treffen (identisch im Bash-Runner).
$CriticalRest = '\s*(?:\[critical:[^\]]*\])?\s*$'

# ---------------------------------------------------------------- Helfer
function Read-Utf8([string]$Path)  { return [System.IO.File]::ReadAllText($Path, $Utf8NoBom) }
function Write-Utf8([string]$Path, [string]$Text) { [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom) }
function Append-Utf8([string]$Path, [string]$Text) {
    $alt = ""
    if (Test-Path $Path) { $alt = Read-Utf8 $Path }
    Write-Utf8 $Path ($alt + $Text)
}

function Read-LoopConfig([string]$Dir) {
    $cfgPath = Join-Path $Dir "loop.config.json"
    if (-not (Test-Path $cfgPath)) { throw "loop.config.json fehlt unter $Dir" }
    $cfg = Read-Utf8 $cfgPath | ConvertFrom-Json
    foreach ($feld in @("agent", "maxAttemptsPerTask", "maxIterationsPerRun", "agentTimeoutMinutes", "agents")) {
        if ($null -eq $cfg.PSObject.Properties[$feld]) { throw "Pflichtfeld '$feld' fehlt in loop.config.json" }
    }
    return $cfg
}

function Get-NextTask([string]$Todo) {
    $text = Read-Utf8 $Todo
    $regex = [regex]('(?m)^##\s+(T-\d+):\s*(.+?)\s*\[status:\s*(open|in-progress)\]' + $CriticalRest)
    $m = $regex.Match($text)
    if ($m.Success) {
        return @{ Id = $m.Groups[1].Value; Title = $m.Groups[2].Value; Status = $m.Groups[3].Value }
    }
    return $null
}

function Get-TaskStatus([string]$Todo, [string]$Id) {
    $text = Read-Utf8 $Todo
    $m = [regex]::Match($text, "(?m)^##\s+" + [regex]::Escape($Id) + ":\s*.+?\s*\[status:\s*([a-zA-Z-]+)\]" + $CriticalRest)
    if ($m.Success) { return $m.Groups[1].Value }
    return ""
}

function Get-TaskBlock([string]$Todo, [string]$Id) {
    $text = Read-Utf8 $Todo
    $start = [regex]::Match($text, "(?m)^##\s+" + [regex]::Escape($Id) + ":")
    if (-not $start.Success) { return "" }
    $rest = $text.Substring($start.Index + 1)
    $next = [regex]::Match($rest, "(?m)^##\s+T-\d+:")
    if ($next.Success) { return $text.Substring($start.Index, $next.Index + 1) }
    return $text.Substring($start.Index)
}

function Set-TaskStatus([string]$Todo, [string]$Id, [string]$NewStatus) {
    $text = Read-Utf8 $Todo
    # [a-zA-Z-]+ statt Status-Alternation: repariert auch Protokollverstöße
    # des Workers (z. B. "DONE" oder Tippfehler), statt sie unsichtbar zu machen.
    $pattern = "(?m)^(##\s+" + [regex]::Escape($Id) + ":\s*.+?\s*\[status:\s*)([a-zA-Z-]+)(\](?:\s*\[critical:[^\]]*\])?\s*)$"
    $neu = [regex]::Replace($text, $pattern, ('${1}' + $NewStatus + '${3}'))
    Write-Utf8 $Todo $neu
}

function Add-TaskFeedback([string]$Todo, [string]$Id, [int]$Versuch, [string]$Quelle, [string]$Text) {
    if ($Text.Length -gt 4000) { $Text = $Text.Substring(0, 4000) + "`n... (gekürzt)" }
    $eingerueckt = (($Text -split "`r?`n") | ForEach-Object { "  " + $_ }) -join "`n"
    $feedback = "`n**Feedback Versuch $Versuch (Quelle: $Quelle):**`n$eingerueckt`n"
    $inhalt = Read-Utf8 $Todo
    $start = [regex]::Match($inhalt, "(?m)^##\s+" + [regex]::Escape($Id) + ":")
    if (-not $start.Success) { return }
    $rest = $inhalt.Substring($start.Index + 1)
    $next = [regex]::Match($rest, "(?m)^##\s+T-\d+:")
    if ($next.Success) { $pos = $start.Index + 1 + $next.Index } else { $pos = $inhalt.Length }
    Write-Utf8 $Todo ($inhalt.Insert($pos, $feedback))
}

function Get-Attempts([string]$Pfad) {
    $h = @{}
    if (Test-Path $Pfad) {
        $o = Read-Utf8 $Pfad | ConvertFrom-Json
        foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = [int]$p.Value }
    }
    return $h
}
function Save-Attempts([string]$Pfad, [hashtable]$H) {
    if ($H.Count -eq 0) { Write-Utf8 $Pfad "{}" } else { Write-Utf8 $Pfad (ConvertTo-Json $H) }
}

function Invoke-AgentCommand([string]$CmdTemplate, [string]$PromptPath, [int]$TimeoutMin, [string]$LogPath) {
    $cmd = $CmdTemplate.Replace("{PROMPT_FILE}", $PromptPath)
    $cmd = $cmd.Replace("{PROJECT_DIR}", $ProjectDir)
    $cmd = $cmd.Replace("{LOOP_DIR}", $LoopDir)
    $errPath = $LogPath + ".err"
    $proc = Start-Process -FilePath "cmd.exe" -ArgumentList ("/c " + $cmd) -WorkingDirectory $ProjectDir `
        -NoNewWindow -PassThru -RedirectStandardOutput $LogPath -RedirectStandardError $errPath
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

function Invoke-Gates {
    $ps1 = Join-Path $LoopDir "gates.ps1"
    if (-not (Test-Path $ps1)) { return @{ Ok = $false; Output = "loop/gates.ps1 fehlt (fail-closed: rot)." } }
    # Vertrag: Gates laufen im Projekt-Root — unabhängig davon, von wo der
    # Runner gestartet wurde.
    Push-Location $ProjectDir
    try {
        $inner = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $ps1 + '" 2>&1'
        $out = (cmd /c $inner) -join "`n"
        return @{ Ok = ($LASTEXITCODE -eq 0); Output = $out }
    } finally {
        Pop-Location
    }
}

function Get-Verdict {
    $vPath = Join-Path $StateDir "verdict.md"
    if (-not (Test-Path $vPath)) {
        return @{ Pass = $false; Begruendung = "Verifier hat kein verdict.md geschrieben (fail-closed: FAIL)." }
    }
    $text = Read-Utf8 $vPath
    $zeilen = $text -split "`r?`n" | Where-Object { $_.Trim() -ne "" }
    if ($zeilen.Count -eq 0) {
        return @{ Pass = $false; Begruendung = "verdict.md ist leer (fail-closed: FAIL)." }
    }
    $erste = @($zeilen)[0]
    $m = [regex]::Match($erste, "^VERDICT:\s*(PASS|FAIL)", "IgnoreCase")
    if (-not $m.Success) {
        return @{ Pass = $false; Begruendung = "verdict.md ohne gültige VERDICT-Zeile (fail-closed: FAIL). Erste Zeile: $erste" }
    }
    $rest = (@($zeilen) | Select-Object -Skip 1) -join " "
    return @{ Pass = ($m.Groups[1].Value.ToUpper() -eq "PASS"); Begruendung = $rest }
}

# Alle git-Aufrufe über cmd /c (merged stderr) — PS 5.1 wirft sonst bei
# harmlosen stderr-Warnungen (CRLF etc.) unter ErrorActionPreference=Stop.
function Invoke-Git([string]$ArgLine) {
    $out = cmd /c ("git -C `"$ProjectDir`" $ArgLine 2>&1")
    return @{ Code = $LASTEXITCODE; Out = (@($out) -join "`n") }
}

function Invoke-GitCommitAll([string]$Message) {
    $status = (Invoke-Git "status --porcelain").Out
    if ($status.Trim() -ne "") {
        Invoke-Git "add -A" | Out-Null
        Invoke-Git ("commit --quiet -m `"" + $Message + "`"") | Out-Null
        return $true
    }
    return $false
}

function Invoke-ManualStep([string]$Rolle, [string]$PromptPath) {
    Write-Output ""
    Write-Output ">>> MANUELLER MODUS ($Rolle) — für IDEs ohne Headless-CLI (z. B. Antigravity):"
    Write-Output ">>> 1. Öffne: $PromptPath"
    Write-Output ">>> 2. Füge den Inhalt als Prompt in deine IDE ein und lass den Agenten arbeiten."
    Write-Output ">>> 3. Wenn der Agent fertig ist, hier Enter drücken."
    Read-Host "    Bereit?" | Out-Null
    return 0
}

# ------------------------------------------------------------ Vorprüfungen
if (-not (Test-Path (Join-Path $StateDir "loop.enabled"))) {
    Write-Output "Agent Loop ist AUS (Standard). Aktivieren: loop\loop-on.cmd (oder loop-on.sh) — dann erneut starten."
    exit 3
}
$probe = Invoke-Git "rev-parse HEAD"
if ($probe.Code -ne 0) {
    Write-Output "FEHLER: '$ProjectDir' ist kein Git-Repository mit mindestens einem Commit. Der Loop braucht Git (Diffs, Checkpoints)."
    exit 4
}
try { $cfg = Read-LoopConfig $LoopDir } catch { Write-Output "FEHLER: $($_.Exception.Message)"; exit 5 }
if (-not (Test-Path $TodoPath)) { Write-Output "FEHLER: $TodoPath fehlt."; exit 5 }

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
# Strikte Bool-Auswertung: auch der String "false" muss AUS bedeuten
# ([bool]"false" wäre in PowerShell $true).
$verifierEnabled = $true
if ($cfg.PSObject.Properties["verifierEnabled"]) { $verifierEnabled = ("$($cfg.verifierEnabled)" -match "^(?i)true$") }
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
        Write-Output "Bitte auf {PROMPT_FILE} umstellen, z. B.:  claude -p --permission-mode acceptEdits < `"{PROMPT_FILE}`""
        exit 5
    }
}

$maxIter = [int]$cfg.maxIterationsPerRun
if ($MaxIterations -gt 0) { $maxIter = $MaxIterations }
$maxAttempts = [int]$cfg.maxAttemptsPerTask
$timeoutMin  = [int]$cfg.agentTimeoutMinutes

$attemptsPath = Join-Path $StateDir "attempts.json"
$shaPath      = Join-Path $StateDir "last-verified-sha"
if (-not (Test-Path $shaPath)) {
    Write-Utf8 $shaPath ((Invoke-Git "rev-parse HEAD").Out.Trim())
}

# Report-Erzeugung: bewusst fail-open — ein Fehler hier darf den Lauf nie beeinflussen.
function Update-Report([int]$Iter, [string]$TaskId, [int]$Vers, [bool]$Aktiv) {
    try {
        $skript = Join-Path $LoopDir "report.ps1"
        if (-not (Test-Path $skript)) { return }
        $argumente = @("-NoProfile","-ExecutionPolicy","Bypass","-File",$skript,
                       "-ProjectDir",$ProjectDir,"-Iteration",$Iter,"-Versuch",$Vers)
        if ($TaskId -ne "") { $argumente += @("-AktuelleTask",$TaskId) }
        if ($Aktiv) { $argumente += "-LaufAktiv" }
        & powershell @argumente | Out-Null
    } catch {
        Write-Output "  - Hinweis: Report konnte nicht erzeugt werden ($($_.Exception.Message))."
    }
}

Write-Output "Agent Loop gestartet — Projekt: $ProjectDir | Agent: $agentName | Verifier: $(if ($verifierEnabled) { $verifierName } else { 'deaktiviert' }) | max. $maxIter Iterationen"
Update-Report 0 "" 0 $true

# ------------------------------------------------------------ Hauptschleife
$iteration = 0
$erledigt = @(); $eskaliert = @()

while ($true) {
    $task = Get-NextTask $TodoPath
    if ($null -eq $task) { break }

    $iteration++
    if ($iteration -gt $maxIter) {
        Write-Output "ABBRUCH: Iterationslimit ($maxIter) erreicht — Sicherheitsnetz gegen Endlosschleifen."
        exit 2
    }

    $attempts = Get-Attempts $attemptsPath
    $versuch = 1
    if ($attempts.ContainsKey($task.Id)) { $versuch = $attempts[$task.Id] + 1 }
    Write-Output "[Iteration $iteration] $($task.Id) '$($task.Title)' — Versuch $versuch"

    # --- Worker ---
    Write-Utf8 (Join-Path $StateDir "current-task.txt") $task.Id
    $promptPath = Join-Path $StateDir "current-prompt.md"
    Write-Utf8 $promptPath (Read-Utf8 (Join-Path $LoopDir "PROMPT.md"))
    $workerLog = Join-Path $StateDir "worker-output.log"
    $timeoutHit = $false
    if ($Manual) {
        Invoke-ManualStep "WORKER" $promptPath | Out-Null
    } else {
        $code = Invoke-AgentCommand $agentCfg.Value.cmd $promptPath $timeoutMin $workerLog
        if ($code -eq 124) { $timeoutHit = $true }
    }

    # Nicht committete Änderungen sichern — auch nach Timeout, damit
    # History und Diff vollständig bleiben (Parität zum Bash-Runner).
    Invoke-GitCommitAll "loop($($task.Id)): Versuch $versuch [wip]" | Out-Null

    # --- Fehlversuch-Prüfkette (fail-closed) ---
    $fehlerQuelle = ""; $fehlerText = ""

    if ($timeoutHit) {
        $fehlerQuelle = "runner"
        $fehlerText = "Agent-Timeout nach $timeoutMin Minuten — Prozessbaum beendet."
    }

    if ($fehlerQuelle -eq "") {
        $statusJetzt = Get-TaskStatus $TodoPath $task.Id
        # -cne: case-sensitiv — "DONE" ist ein Protokollverstoß, kein Erfolg.
        if ($statusJetzt -cne "done") {
            $fehlerQuelle = "runner"
            $fehlerText = "Task wurde nicht abgeschlossen (Status ist '$statusJetzt' statt 'done'). Entweder Blocker oder Abbruch — siehe loop/state/worker-output.log (Fehlerausgabe: worker-output.log.err)."
        }
    }

    if ($fehlerQuelle -eq "") {
        $gates = Invoke-Gates
        if (-not $gates.Ok) { $fehlerQuelle = "gates"; $fehlerText = $gates.Output }
    }

    if ($fehlerQuelle -eq "") {
        $shaAlt = (Read-Utf8 $shaPath).Trim()
        $patchPath = Join-Path $StateDir "current-diff.patch"
        # Fail-closed: alten Patch entfernen, damit ein fehlschlagender
        # git-diff nie einen veralteten Diff an den Verifier durchreicht.
        if (Test-Path $patchPath) { Remove-Item $patchPath -Force }
        $diffErg = Invoke-Git ("diff " + $shaAlt + " HEAD --output=`"" + $patchPath + "`"")
        if ($diffErg.Code -ne 0 -or -not (Test-Path $patchPath)) {
            $fehlerQuelle = "runner"
            $fehlerText = "git diff fehlgeschlagen (fail-closed): $($diffErg.Out)"
        } elseif ((Get-Item $patchPath).Length -eq 0) {
            $fehlerQuelle = "runner"
            $fehlerText = "Leerer Diff — es wurden keine Änderungen committet. Eine Task ohne Änderung kann nicht 'done' sein."
        }
    }

    if ($fehlerQuelle -eq "" -and $verifierEnabled) {
        $verdictPath = Join-Path $StateDir "verdict.md"
        if (Test-Path $verdictPath) { Remove-Item $verdictPath -Force }
        Write-Utf8 $promptPath (Read-Utf8 (Join-Path $LoopDir "VERIFIER.md"))
        $verifierLog = Join-Path $StateDir "verifier-output.log"
        if ($Manual) {
            Invoke-ManualStep "VERIFIER" $promptPath | Out-Null
        } else {
            Invoke-AgentCommand $verifierCfg.Value.cmd $promptPath $timeoutMin $verifierLog | Out-Null
        }
        $verdict = Get-Verdict
        if (-not $verdict.Pass) { $fehlerQuelle = "verifier"; $fehlerText = $verdict.Begruendung }
    }

    # --- Ergebnis ---
    if ($fehlerQuelle -eq "") {
        $headSha = (Invoke-Git "rev-parse HEAD").Out.Trim()
        Write-Utf8 $shaPath $headSha
        Append-Utf8 $DonePath "- $($task.Id) | $($task.Title) | $headSha | $(Get-Date -Format 'yyyy-MM-dd HH:mm')`n"
        if ($attempts.ContainsKey($task.Id)) { $attempts.Remove($task.Id); Save-Attempts $attemptsPath $attempts }
        $erledigt += $task.Id
        Write-Output "  -> ERFOLG: Gates grün, Verifier PASS — verifiziert bei $($headSha.Substring(0,8))"
        Update-Report $iteration "" 0 $true
    } else {
        Add-TaskFeedback $TodoPath $task.Id $versuch $fehlerQuelle $fehlerText
        $attempts[$task.Id] = $versuch; Save-Attempts $attemptsPath $attempts
        if ($versuch -ge $maxAttempts) {
            Set-TaskStatus $TodoPath $task.Id "escalated"
            # Nicht verifizierte Reste der eskalierten Task würden sonst im
            # Diff der NÄCHSTEN Task auftauchen und deren Verifier-Urteil
            # vergiften — deshalb rückt last-verified-sha dokumentiert vor.
            $headSha = (Invoke-Git "rev-parse HEAD").Out.Trim()
            $shaAltEsk = (Read-Utf8 $shaPath).Trim()
            Write-Utf8 $shaPath $headSha
            Append-Utf8 (Join-Path $StateDir "escalations.md") "`n---`nEskaliert am $(Get-Date -Format 'yyyy-MM-dd HH:mm') (Quelle: $fehlerQuelle):`nNicht verifizierte Reste in Commits $($shaAltEsk.Substring(0,8))..$($headSha.Substring(0,8)) — bei Bedarf zurücksetzen.`n`n$(Get-TaskBlock $TodoPath $task.Id)`n"
            $eskaliert += $task.Id
            Write-Output "  -> FEHLVERSUCH ($fehlerQuelle), Versuch $versuch/$maxAttempts — ESKALIERT"
            Update-Report $iteration $task.Id $versuch $true
        } else {
            Set-TaskStatus $TodoPath $task.Id "open"
            Write-Output "  -> FEHLVERSUCH ($fehlerQuelle), Versuch $versuch/$maxAttempts — Feedback in todo.md geschrieben"
            Update-Report $iteration $task.Id $versuch $true
        }
    }
}

# ------------------------------------------------------------ Zusammenfassung
Write-Output ""
Write-Output "=============================================="
# Laufende Task ist beendet — sonst zeigt ein späterer manueller Report-Aufruf
# die letzte Task als vermeintlich aktiv ("Versuch 0/3").
Remove-Item (Join-Path $StateDir "current-task.txt") -ErrorAction SilentlyContinue
Update-Report $iteration "" 0 $false
Write-Output " Agent Loop beendet nach $iteration Iteration(en)"
Write-Output "   Verifiziert erledigt: $(if ($erledigt.Count) { $erledigt -join ', ' } else { 'keine' })"
Write-Output "   Eskaliert (deine Inbox: loop/state/escalations.md): $(if ($eskaliert.Count) { $eskaliert -join ', ' } else { 'keine' })"
Write-Output "=============================================="
exit 0
