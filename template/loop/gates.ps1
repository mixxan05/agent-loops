# =====================================================================
#  Agent Loop — Harte Quality Gates (PowerShell)
#
#  Vertrag: Exit 0 = grün. Jeder andere Exit-Code = rot.
#  Diagnose auf stdout ausgeben — sie wird dem Agenten als Feedback
#  in die Task geschrieben.
#
#  WICHTIG: Diese Datei ist der Hebel des gesamten Loops.
#  Leere Gates = kein Schutz. Trage die Checks deines Projekts ein
#  (Beispiele unten) und halte gates.sh funktionsgleich.
# =====================================================================
$ErrorActionPreference = "Continue"
Set-Location (Join-Path $PSScriptRoot "..")   # ins Projekt-Root wechseln

# --- Beispiel Node/TypeScript ----------------------------------------
# cmd /c "npm test --silent 2>&1" | Write-Output
# if ($LASTEXITCODE -ne 0) { Write-Output "GATE ROT: npm test fehlgeschlagen"; exit 1 }
# cmd /c "npx tsc --noEmit 2>&1" | Write-Output
# if ($LASTEXITCODE -ne 0) { Write-Output "GATE ROT: Typfehler (tsc)"; exit 1 }

# --- Beispiel Python ---------------------------------------------------
# cmd /c "python -m pytest -q 2>&1" | Write-Output
# if ($LASTEXITCODE -ne 0) { Write-Output "GATE ROT: pytest fehlgeschlagen"; exit 1 }

# --- Beispiel .NET ------------------------------------------------------
# cmd /c "dotnet build -v q 2>&1" | Write-Output
# if ($LASTEXITCODE -ne 0) { Write-Output "GATE ROT: Build fehlgeschlagen"; exit 1 }

Write-Output "WARNUNG: Platzhalter-Gates aktiv — es sind noch keine Projekt-Checks eingetragen (loop/gates.ps1)."
exit 0
