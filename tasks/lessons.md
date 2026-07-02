# Lessons — Toolkit-Entwicklung

- **PS 5.1 + Umlaute:** `.ps1`-Dateien immer UTF-8 **mit BOM** speichern — ohne BOM
  parst Windows PowerShell 5.1 sie als ANSI und deutsche Zeichen (—, ä, ö, ü)
  zerbrechen Strings. Markdown/JSON/`.cmd` dagegen UTF-8 **ohne** BOM
  (BOM stört cmd.exe und manche JSON-Parser). `.cmd` braucht `chcp 65001`.
- **PS-Dateien lesen/schreiben:** In Runner-Skripten nie `Get-Content`/`Out-File`
  ohne explizites `-Encoding UTF8` bzw. `[System.IO.File]`-APIs — PS 5.1-Default
  liest ANSI und schreibt UTF-16.
- **Gates/Hooks als Subprozess aufrufen:** Ein per `&` in-process aufgerufenes
  Skript, das `exit 1` macht, beendet den Aufrufer (Runner!). Gates immer via
  `powershell -NoProfile -ExecutionPolicy Bypass -File …` starten.
