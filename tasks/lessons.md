# Lessons — Toolkit-Entwicklung

- **PS 5.1 + Umlaute:** `.ps1`-Dateien immer UTF-8 **mit** BOM speichern — ohne BOM
  parst Windows PowerShell 5.1 sie als ANSI und deutsche Zeichen (—, ä, ö, ü)
  zerbrechen Strings. Markdown/JSON dagegen UTF-8 **ohne** BOM (BOM stört manche
  JSON-Parser).
- **`.cmd` bleibt reines ASCII:** cmd.exe liest Batch-Dateien in der OEM-Codepage
  (z. B. 850) — UTF-8-Umlaute würden verstümmelt, eine BOM bricht die erste Zeile.
  Texte in `.cmd` so formulieren, dass keine Umlaute nötig sind (kein `chcp`).
- **PS-Dateien lesen/schreiben:** In Runner-Skripten nie `Get-Content`/`Out-File`
  ohne explizites `-Encoding UTF8` bzw. `[System.IO.File]`-APIs — PS 5.1-Default
  liest ANSI und schreibt UTF-16.
- **Gates/Hooks als Subprozess aufrufen:** Ein per `&` in-process aufgerufenes
  Skript, das `exit 1` macht, beendet den Aufrufer (Runner!). Gates immer via
  `powershell -NoProfile -ExecutionPolicy Bypass -File …` starten.
- **Mehrzeilige Texte nie als Shell-Argument:** `cmd /c` verwirft bei
  mehrzeiligen Argumenten stillschweigend alles ab Zeile 2; `bash -c` führt
  Backticks/`$()` im Text aus. Immer Datei + stdin-Redirect (`< "datei"`).
- **`[regex]::Replace($s, $p, $r, 1)` ist NICHT „nur erstes Vorkommen":** Die
  statische Überladung deutet `1` als `RegexOptions.IgnoreCase`. Count gibt es
  nur am Instanz-Overload: `([regex]$p).Replace($s, $r, 1)`.
- **PS-Skripte dekodieren stdin mit OEM-Codepage:** Ein PowerShell-Skript als
  Agent-CLI sollte den Prompt als Datei-Argument nehmen (wie der Mock), nicht
  über stdin — sonst Umlaut-Mojibake unter PS 5.1.
- **Prozessbaum killen, nicht die Hülle:** `$proc.Kill()` auf `cmd.exe`
  hinterlässt verwaiste Kindprozesse. `taskkill /T /F /PID …` verwenden.
- **git aus PowerShell nicht über `cmd /c`:** stderr unter
  `ErrorActionPreference=Stop` wird zur Ausnahme, `cmd` deutet `|`, `%`, `^`, `&`,
  und die Ausgabe wird mit der Konsolen-Codepage dekodiert (aus „ü" wird „├╝").
  git per `ProcessStartInfo` starten, stdout und stderr getrennt als UTF-8 lesen —
  und nur stdout parsen (eine CRLF-Warnung ist keine geänderte Datei).
- **Pfade in PowerShell 5.1:** `Test-Path`/`Resolve-Path` lesen `[` `]` als
  Wildcards, schon das Startverzeichnis wird so aufgelöst („app[v2]" → „app2").
  `[System.IO.File]` löst relative Pfade gegen das Prozessverzeichnis auf, nicht
  gegen `$PWD`. Also: selbst absolut machen, `[System.IO.File]`/`Directory` nutzen.
  Ein abschließender Backslash maskiert in `"C:\proj\"` das Anführungszeichen.
- **Git Bash wandelt Pfade für native Programme nicht immer um:** Enthält ein
  POSIX-Pfad `'`, `[`, `]`, `*`, `?` oder `;`, bekommt `git.exe`/`powershell.exe`
  ihn roh. Abhilfe: `cygpath -m` (Mischform `C:/…`) bzw. git per `cd` starten.
- **Bash 5.2 `patsub_replacement`:** `&` und `\` im Ersatzteil von
  `${var//muster/ersatz}` sind Sonderzeichen. Ersatz aus einer gequoteten Variable
  nehmen (`"$var"`) oder die Option abschalten.
- **awk und große Daten:** `awk -v` wertet Escape-Sequenzen im Wert aus, und über
  die Umgebung (`ENVIRON`) ist unter Linux bei 128 KiB je Zeichenkette Schluss —
  große Daten als Datei übergeben. `BINMODE=3`, sonst frisst MSYS-awk jedes CR.
- **Werkzeuge verändern Backslash-Folgen:** Beim Übergeben von Befehlen an die
  Shell wurde `\\` halbiert, beim Schreiben von Dateien wurde die JSON-Escape-Folge
  für `<` (Backslash + `u003c`) zu einem rohen `<`. So entstanden `loop⏎eport.ps1`
  und `demo<VT>erify-report.ps1` in der Doku. Dateien mit Backslash-Folgen über ein
  Skript schreiben, das den Backslash aus `chr(92)` baut, und nach jeder
  Doku-Änderung auf Steuerzeichen prüfen.
- **Tests müssen scheitern können:** Der erste Paritätstest verglich nur ein Feld
  über `$(…)` (schneidet Zeilenumbrüche ab), eine Umlaut-Prüfung suchte „ü" in einer
  Datei, deren Template selbst „ü" enthielt. Jede neue Prüfung einmal gegen einen
  absichtlich kaputten Stand laufen lassen.
- **Strg+C erreicht nichts, was unter `timeout` läuft:** GNU `timeout` legt sich
  ohne `--foreground` in eine eigene Prozessgruppe. Aus einem Skript gestartet,
  bekommt das Kommando das Strg+C des Terminals nie, und Bash führt einen
  `INT`-Trap erst aus, wenn das Vordergrund-Kommando fertig ist — der Runner
  reagierte erst 87 s nach Strg+C. Solche Kommandos im Hintergrund starten und mit
  `wait` warten (kehrt beim ersten Signal mit Trap zurück), im Trap `timeout`
  beenden. Testen mit Terminal-Semantik: Skript per `set -m` in eine eigene
  Prozessgruppe, dann `kill -INT -- -<pgid>`. In einem von Python erzeugten
  Windows-Konsolenfenster kam ein `CTRL_C_EVENT` bei MSYS-Bash gar nicht als
  `SIGINT` an — das taugt nicht als Test für den Bash-Runner.
- **Konsolen-Kodierung vor der ersten Ausgabe setzen:** PowerShell kodiert
  umgeleitete Ausgabe mit dem `[Console]::OutputEncoding` des Augenblicks. Stellt
  der Runner erst vor der Hauptschleife auf UTF-8 um, landet alles davor in CP850
  — zwei Kodierungen in einer Logdatei. Vor der ersten Ausgabe umstellen und in
  einem `finally` zurücksetzen, das auch frühe `exit`-Aufrufe abdeckt.
- **Zeitmessung in Tests:** Eine Pipeline wartet auf alle Glieder —
  `( sleep 5; echo ) | cmd` dauert mindestens 5 s, auch wenn `cmd` sofort endet.
  Prozess-Substitution (`cmd < <(sleep 5; echo)`) misst nur `cmd`. Und MSYS-`grep`
  entfernt im Textmodus Wagenrücklauf-Zeichen vor dem Vergleich: Eine Suche nach
  verirrten CR findet dort nie etwas — bytegenau mit Python prüfen.
