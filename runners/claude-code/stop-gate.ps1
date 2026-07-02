# =====================================================================
#  Agent Loop — Claude-Code-Stop-Hook (wird nach <projekt>/loop/ installiert)
#
#  Blockiert das Session-Ende (Exit-Code 2), solange die Quality Gates
#  rot sind — aber NUR, wenn der Agent Loop eingeschaltet ist.
#
#  Zuverlässigkeits-Garantien:
#  1. Loop AUS (loop/state/loop.enabled fehlt) -> sofort exit 0,
#     der Hook ist bei normaler Arbeit vollständig unsichtbar.
#  2. stop_hook_active gesetzt -> exit 0 (verhindert Endlos-Blockade).
#  3. Gates laufen als eigener Prozess — ein 'exit 1' in gates.ps1
#     kann diesen Hook nicht mit falschem Code beenden.
# =====================================================================
$eingabe = ""
try { $eingabe = [Console]::In.ReadToEnd() } catch {}
if ($eingabe -match '"stop_hook_active"\s*:\s*true') { exit 0 }

$flag = Join-Path $PSScriptRoot "state\loop.enabled"
if (-not (Test-Path $flag)) { exit 0 }

$gates = Join-Path $PSScriptRoot "gates.ps1"
if (-not (Test-Path $gates)) { exit 0 }

$inner = 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $gates + '" 2>&1'
$ausgabe = (cmd /c $inner) -join "`n"
if ($LASTEXITCODE -ne 0) {
    $kurz = $ausgabe
    if ($kurz.Length -gt 1500) { $kurz = $kurz.Substring(0, 1500) + "`n... (gekürzt)" }
    [Console]::Error.WriteLine("Agent Loop: Quality Gates sind ROT — Session-Ende blockiert. Behebe die folgenden Fehler und beende erneut:`n" + $kurz)
    exit 2
}
exit 0
