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
# Ins Projekt-Root wechseln. -LiteralPath, weil "[" und "]" im Pfad sonst als
# Platzhalter gelten — die Gates liefen dann still im falschen Verzeichnis.
try { Set-Location -LiteralPath (Join-Path $PSScriptRoot "..") -ErrorAction Stop }
catch { Write-Output ("GATE ROT: Projekt-Root nicht erreichbar: " + $_.Exception.Message); exit 1 }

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

# Diese Zeile löschen, sobald echte Checks eingetragen sind — an ihr erkennen
# Runner und Übersichtsseite, dass die Gates noch Platzhalter sind.
Write-Output "WARNUNG: Platzhalter-Gates aktiv — es sind noch keine Projekt-Checks eingetragen (loop/gates.ps1)."
exit 0
