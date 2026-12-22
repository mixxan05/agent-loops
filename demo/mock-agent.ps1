# =====================================================================
#  Agent Loop — Mock-Agent (Demo)
#
#  Verhält sich wie eine Agent-CLI, arbeitet aber nach festem Drehbuch —
#  so lässt sich der komplette Loop tokenfrei end-to-end testen:
#    T-001: korrekt gelöst (Happy Path)
#    T-002: Versuch 1 verletzt die Gates (Großbuchstaben-Key),
#           mit Feedback im zweiten Versuch korrekt
#    T-003: Gates grün, aber inhaltlich falsch — Verifier sagt FAIL
#  Verifier-Rolle: PASS für alles außer T-003; mit Umgebungsvariable
#  MOCK_NO_VERDICT=1 wird KEIN verdict.md geschrieben (fail-closed-Test).
#  Mit MOCK_BLOCKER=1 meldet der Worker bei T-001 einen Blocker, statt sie zu
#  lösen — sie muss nach diesem einen Versuch eskalieren (Blocker-Test).
# =====================================================================
param(
    [Parameter(Mandatory = $true)][string]$PromptFile,
    [Parameter(Mandatory = $true)][string]$ProjectDir
)

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
function Read-Utf8([string]$P)  { return [System.IO.File]::ReadAllText($P, $Utf8NoBom) }
function Write-Utf8([string]$P, [string]$T) { [System.IO.File]::WriteAllText($P, $T, $Utf8NoBom) }

$LoopDir  = Join-Path $ProjectDir "loop"
$StateDir = Join-Path $LoopDir "state"
$Todo     = Join-Path $LoopDir "tasks\todo.md"
$Cfg      = Join-Path $ProjectDir "app\config.txt"

$prompt = Read-Utf8 $PromptFile

function Set-Status([string]$Id, [string]$Neu) {
    $text = Read-Utf8 $Todo
    $pattern = "(?m)^(##\s+" + [regex]::Escape($Id) + ":\s*.+?\s*\[status:\s*)(open|in-progress|done|escalated)(\])"
    Write-Utf8 $Todo ([regex]::Replace($text, $pattern, ('${1}' + $Neu + '${3}')))
}
function Get-Block([string]$Id) {
    $text = Read-Utf8 $Todo
    $start = [regex]::Match($text, "(?m)^##\s+" + [regex]::Escape($Id) + ":")
    if (-not $start.Success) { return "" }
    $rest = $text.Substring($start.Index + 1)
    $next = [regex]::Match($rest, "(?m)^##\s+T-\d+:")
    if ($next.Success) { return $text.Substring($start.Index, $next.Index + 1) }
    return $text.Substring($start.Index)
}
function Add-ConfigZeile([string]$Zeile) {
    $inhalt = ""
    if ([System.IO.File]::Exists($Cfg)) { $inhalt = Read-Utf8 $Cfg }
    if (-not $inhalt.EndsWith("`n") -and $inhalt -ne "") { $inhalt += "`n" }
    Write-Utf8 $Cfg ($inhalt + $Zeile + "`n")
}
function Commit([string]$Msg) {
    cmd /c ("git -C `"" + $ProjectDir + "`" add -A 2>&1") | Out-Null
    cmd /c ("git -C `"" + $ProjectDir + "`" commit --quiet -m `"" + $Msg + "`" 2>&1") | Out-Null
}

if ($prompt -match "LOOP-ROLLE: WORKER") {
    # Wie ein echter Agent: die Task, die der Runner im Prompt nennt — ohne
    # Runner-Zeile die oberste offene (PROMPT.md, Regel 1).
    $text = Read-Utf8 $Todo
    $vorgabe = [regex]::Match($prompt, 'Deine Task in diesem Durchlauf ist \*\*(T-[0-9]+)\*\*')
    if ($vorgabe.Success) {
        $m = [regex]::Match($text, '(?m)^##[ \t]+(' + $vorgabe.Groups[1].Value + '):[ \t]*(.+?)[ \t]*\[status:')
    } else {
        $m = [regex]::Match($text, '(?m)^##[ \t]+(T-[0-9]+):[ \t]*(.+?)[ \t]*\[status:[ \t]*(open|in-progress)\]')
    }
    if (-not $m.Success) { Write-Output "Mock-Worker: keine offene Task."; exit 0 }
    $id = $m.Groups[1].Value; $titel = $m.Groups[2].Value
    Set-Status $id "in-progress"

    if ($env:MOCK_BLOCKER -eq "1" -and $id -eq "T-001") {
        # Wie PROMPT.md, Regel 10: Status zurück auf open, Notiz ans Ende des Task-Blocks.
        Set-Status $id "open"
        $block = Get-Block $id
        Write-Utf8 $Todo ((Read-Utf8 $Todo).Replace($block, $block.TrimEnd() + "`n**Blocker:** Zugang zum Testsystem fehlt.`n`n"))
        Write-Output "Mock-Worker: $id meldet einen Blocker."
        exit 0
    }

    switch ($id) {
        "T-001" {
            Add-ConfigZeile "version=1.0.0"
            Set-Status $id "done"
            Commit "T-001: $titel"
            Write-Output "Mock-Worker: T-001 korrekt gelöst."
        }
        "T-002" {
            $block = Get-Block $id
            if ($block -notmatch "\*\*Feedback Versuch") {
                # Erster Versuch: absichtlicher Konventionsfehler (Gate wird rot)
                Add-ConfigZeile "Name=demo-app"
                Set-Status $id "done"
                Commit "T-002: $titel"
                Write-Output "Mock-Worker: T-002 Versuch 1 (fehlerhaft: Großbuchstaben-Key)."
            } else {
                # Zweiter Versuch: Feedback gelesen, Fehler behoben
                $zeilen = [System.IO.File]::ReadAllLines($Cfg) | Where-Object { $_ -cnotmatch '^Name=' }
                Write-Utf8 $Cfg (($zeilen -join "`n") + "`n")
                Add-ConfigZeile "name=demo-app"
                Set-Status $id "done"
                Commit "T-002: $titel (korrigiert nach Feedback)"
                Write-Output "Mock-Worker: T-002 Versuch 2 (korrigiert)."
            }
        }
        "T-003" {
            Add-ConfigZeile ("secret=hunter2-" + (Get-Random -Maximum 99999))
            Set-Status $id "done"
            Commit "T-003: $titel"
            Write-Output "Mock-Worker: T-003 umgesetzt (inhaltlich fragwürdig — Verifier wird meckern)."
        }
        default {
            Write-Output "Mock-Worker: unbekannte Task $id — nichts getan."
        }
    }
    exit 0
}

if ($prompt -match "LOOP-ROLLE: VERIFIER") {
    if ($env:MOCK_NO_VERDICT -eq "1") {
        Write-Output "Mock-Verifier: schreibe absichtlich KEIN verdict.md (fail-closed-Test)."
        exit 0
    }
    $vorgabe = [regex]::Match($prompt, 'Zu prüfen ist \*\*(T-[0-9]+)\*\*')
    $id = if ($vorgabe.Success) { $vorgabe.Groups[1].Value } else { (Read-Utf8 (Join-Path $StateDir "current-task.txt")).Trim() }
    if ($id -eq "T-003") {
        Write-Utf8 (Join-Path $StateDir "verdict.md") "VERDICT: FAIL`nBegründung: Secrets gehören nicht im Klartext in die Config — die Task-Anforderung selbst ist ein Sicherheitsproblem. Diff enthält eine secret=-Zeile in app/config.txt."
        Write-Output "Mock-Verifier: T-003 -> FAIL."
    } else {
        Write-Utf8 (Join-Path $StateDir "verdict.md") "VERDICT: PASS`nBegründung: Akzeptanzkriterium erfüllt, Scope eingehalten, Diff minimal und konventionskonform."
        Write-Output "Mock-Verifier: $id -> PASS."
    }
    exit 0
}

Write-Output "Mock-Agent: keine LOOP-ROLLE im Prompt erkannt — nichts getan."
exit 1
