# Agent-Loop-Report — Implementierungsplan

> **Für ausführende Agenten:** ERFORDERLICHER SUB-SKILL: Nutze `superpowers:subagent-driven-development` (empfohlen) oder `superpowers:executing-plans`, um diesen Plan Task für Task umzusetzen. Die Schritte verwenden Checkbox-Syntax (`- [ ]`) zur Fortschrittsverfolgung.

**Ziel:** Eine einzelne, self-contained HTML-Datei, die Backlog, laufende Task, verifizierte Arbeit und Eskalationen zusammenführt — erzeugt vom Runner, lesbar per Doppelklick, ohne Server.

**Architektur:** Ein Generator je Plattform (`report.ps1` / `report.sh`) liest die Quelldateien als Rohtext, serialisiert sie zu JSON und ersetzt damit einen Platzhalter in einem statischen HTML-Template. Die gesamte Aufbereitung liegt im Template und existiert nur einmal. Die Runner enthalten keine Formatierungslogik, sondern rufen den Generator mit Laufzeitparametern auf.

**Tech-Stack:** PowerShell 5.1+, Bash, reines HTML/CSS/JavaScript ohne Bibliotheken. Keine neuen Laufzeitabhängigkeiten.

**Spec:** [docs/superpowers/specs/2026-08-30-agent-loop-report-design.md](../specs/2026-08-30-agent-loop-report-design.md)

## Globale Randbedingungen

- **Keine neuen Abhängigkeiten.** Kein Node, kein npm, keine externen Assets, keine CDN-Referenzen. Die erzeugte Datei muss offline über `file://` funktionieren.
- **Encoding:** `.ps1`-Dateien werden UTF-8 **mit** BOM geschrieben (Pflicht für Windows PowerShell 5.1 bei Umlauten). Alle anderen Dateien — `.sh`, `.html`, `.md`, `.json` — UTF-8 **ohne** BOM.
- **Sprache:** Deutsch mit echten Umlauten (ä, ö, ü, ß) in Code-Kommentaren, Ausgaben und Oberflächentexten. Keine Transliteration zu `ae`, `oe`, `ue`, `ss`.
- **Zeilenenden** werden über die bestehende `.gitattributes` geregelt; keine Änderung daran.
- **Fail-open:** Kein Fehler im Report-Pfad darf einen Loop-Lauf beeinflussen — weder Exit-Code noch Versuchszähler noch Iterationsfortschritt.
- **Keine HTML-Interpretation fremder Inhalte:** Werte aus den Quelldateien werden ausschließlich über `textContent` gesetzt, nie über `innerHTML`.
- **Datenvertrag** ist Spec §4 und für beide Generatoren bindend.
- **Ablageort** der erzeugten Datei: `<projekt>/loop/report.html`.

---

## Dateistruktur

**Neu:**

| Datei | Verantwortung |
|---|---|
| `template/loop/report-template.html` | Statisches Gerüst: Aufbau, Gestaltung, gesamte Darstellungslogik. Enthält den Platzhalter `/*{{LOOP_DATA}}*/`. |
| `template/loop/report.ps1` | Generator Windows: sammelt Rohdaten, erzeugt JSON, schreibt `loop/report.html`. |
| `template/loop/report.sh` | Generator Unix: funktionsgleich zu `report.ps1`. |
| `demo/verify-report.ps1` | Prüfskript: verifiziert den erzeugten Report gegen die Kriterien aus Spec §9. |

**Geändert:**

| Datei | Änderung |
|---|---|
| `runners/generic/run-loop.ps1` | Drei Aufrufpunkte des Generators (nach Zeile 249, 346/360/363, vor 371) |
| `runners/generic/run-loop.sh` | Dieselben drei Aufrufpunkte (nach Zeile 233, 312/319/322, vor 330) |
| `template/gitignore-snippet.txt` | Zeile `loop/report.html` ergänzen |
| `install.ps1` | Zweite Idempotenzprüfung für `loop/report.html` in der `.gitignore` |
| `install.sh` | Dieselbe zweite Prüfung |
| `README.md`, `README.de.md` | Abschnitt zum Report, Dateiliste ergänzen |
| `CHANGELOG.md` | Eintrag unter „Unreleased" |
| `CONTRIBUTING.md` | Prüfskript in den Demo-als-Testsuite-Ablauf aufnehmen |

`install.ps1`/`install.sh` kopieren `template/loop/` rekursiv — die drei neuen Dateien dort werden dadurch automatisch mitinstalliert. Es ist **keine** Ergänzung der Kopierlogik nötig.

---

### Task 1: Prüfskript, das den fehlenden Report bemängelt

Beginnt die Kette bewusst mit dem Test: Das Skript prüft alle Kriterien aus Spec §9 und muss zu Anfang scheitern, weil es noch keinen Report gibt.

**Dateien:**
- Erstellen: `demo/verify-report.ps1`

**Schnittstellen:**
- Konsumiert: nichts
- Produziert: Skript mit Parameter `-ProjectDir <pfad>`; Exit 0 = alle Prüfungen bestanden, Exit 1 = mindestens eine fehlgeschlagen. Wird von Task 3, 5, 8 und 9 erneut ausgeführt.

- [ ] **Schritt 1: Prüfskript schreiben**

Erstelle `demo/verify-report.ps1` (UTF-8 **mit** BOM):

```powershell
<#
  Prüft den erzeugten Report gegen die Kriterien aus Spec §9.
  Aufruf:  .\demo\verify-report.ps1 -ProjectDir .\demo-run
  Exit 0 = alles bestanden, Exit 1 = mindestens eine Prüfung fehlgeschlagen.
#>
param([Parameter(Mandatory=$true)][string]$ProjectDir)

$ErrorActionPreference = "Stop"
$fehler = 0
function Pruefe([string]$Name, [bool]$Bedingung) {
    if ($Bedingung) {
        Write-Output "  OK      $Name"
    } else {
        Write-Output "  FEHLER  $Name"
        $script:fehler++
    }
}

$reportPfad = Join-Path $ProjectDir "loop\report.html"
Write-Output "Prüfe Report: $reportPfad"

Pruefe "Datei existiert" (Test-Path $reportPfad)
if (-not (Test-Path $reportPfad)) {
    Write-Output ""
    Write-Output "ERGEBNIS: $fehler Prüfung(en) fehlgeschlagen."
    exit 1
}

$inhalt = [System.IO.File]::ReadAllText($reportPfad, [System.Text.UTF8Encoding]::new($false))

Pruefe "Platzhalter wurde ersetzt" (-not $inhalt.Contains("{{LOOP_DATA}}"))
Pruefe "Charset-Deklaration vorhanden" ($inhalt -match '<meta\s+charset="utf-8">')
Pruefe "Kein BOM am Dateianfang" ((Get-Content $reportPfad -Encoding Byte -TotalCount 3) -join ',' -ne '239,187,191')

# Eingebettetes JSON extrahieren und auf Gültigkeit prüfen
$treffer = [regex]::Match($inhalt, '<script type="application/json" id="loop-daten">(.*?)</script>', 'Singleline')
Pruefe "JSON ist eingebettet" $treffer.Success
# Kein rohes </script> im Datenblock — sonst bräche der Block auf und Markup
# aus Agenten-Text könnte ausgeführt werden.
Pruefe "Datenblock enthält kein rohes </script>" (-not ($treffer.Success -and $treffer.Groups[1].Value -match '</script'))
if ($treffer.Success) {
    $daten = $null
    try { $daten = $treffer.Groups[1].Value | ConvertFrom-Json } catch { }
    Pruefe "JSON ist syntaktisch gültig" ($null -ne $daten)
    if ($null -ne $daten) {
        foreach ($feld in @("erzeugt","projekt","loopAn","laufAktiv","agent","roh","commits")) {
            Pruefe "Pflichtfeld '$feld' vorhanden" ($null -ne $daten.PSObject.Properties[$feld])
        }
        Pruefe "roh.todo ist befüllt" (-not [string]::IsNullOrWhiteSpace($daten.roh.todo))
    }
}

Pruefe "Umlaute intakt (Suche nach 'ü')" ($inhalt.Contains("ü"))

Write-Output ""
if ($fehler -eq 0) {
    Write-Output "ERGEBNIS: alle Prüfungen bestanden."
    exit 0
} else {
    Write-Output "ERGEBNIS: $fehler Prüfung(en) fehlgeschlagen."
    exit 1
}
```

- [ ] **Schritt 2: Prüfskript ausführen und Fehlschlag bestätigen**

```powershell
.\demo\setup-demo.ps1 -Force
.\demo\verify-report.ps1 -ProjectDir .\demo-run
```

Erwartet: `FEHLER  Datei existiert`, danach `ERGEBNIS: 1 Prüfung(en) fehlgeschlagen.`, Exit-Code 1.

- [ ] **Schritt 3: Committen**

```bash
git add demo/verify-report.ps1
git commit -m "Test: Prüfskript für den Agent-Loop-Report (schlägt noch fehl)"
```

---

### Task 2: Generator PowerShell — Datensammlung und JSON

Erzeugt `loop/report.html` aus Template und Daten. Das Template existiert noch nicht; deshalb legt dieser Task ein minimales Platzhalter-Template an, das Task 3 ersetzt.

**Dateien:**
- Erstellen: `template/loop/report.ps1`
- Erstellen: `template/loop/report-template.html` (vorläufig minimal)

**Schnittstellen:**
- Konsumiert: Prüfskript aus Task 1
- Produziert: `report.ps1` mit den Parametern `-ProjectDir <pfad>` (Pflicht), `-Iteration <int>`, `-AktuelleTask <string>`, `-Versuch <int>`, `-LaufAktiv` (Schalter). Ausgabe: `<ProjectDir>/loop/report.html`. Diese Signatur nutzt Task 6 (Runner-Integration).

- [ ] **Schritt 1: Vorläufiges Template anlegen**

Erstelle `template/loop/report-template.html` (UTF-8 **ohne** BOM):

```html
<!doctype html>
<html lang="de">
<head>
<meta charset="utf-8">
<title>Agent Loop — Report</title>
</head>
<body>
<div id="app">Wird geladen …</div>
<script type="application/json" id="loop-daten">/*{{LOOP_DATA}}*/</script>
<script>
window.LOOP_DATA = (function () {
  try { return JSON.parse(document.getElementById("loop-daten").textContent); }
  catch (e) { return null; }
})();
document.getElementById("app").textContent =
  "Daten geladen: " + (window.LOOP_DATA ? "ja" : "nein");
</script>
</body>
</html>
```

**Warum ein eigener Datenblock statt einer Zuweisung im Code:** Bei `window.LOOP_DATA = /*{{LOOP_DATA}}*/ null;` würde nach der Ersetzung `window.LOOP_DATA = {…} null;` dastehen — ein Syntaxfehler, der die ganze Seite lahmlegt. Der `application/json`-Block wird vom Browser nicht ausgeführt; vor der Ersetzung ist sein Inhalt ungültiges JSON, was das `try/catch` zu `null` auffängt.

- [ ] **Schritt 2: Generator schreiben**

Erstelle `template/loop/report.ps1` (UTF-8 **mit** BOM):

```powershell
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
# %x7C ist der git-Platzhalter für "|". Ein literales Pipe-Zeichen würde von
# cmd.exe als Operator geparst, der git-Aufruf schlüge mit Exit 255 fehl und
# die Commit-Liste bliebe still leer.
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

$daten = [ordered]@{
    erzeugt          = (Get-Date -Format "yyyy-MM-dd HH:mm")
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

# SICHERHEITSKRITISCH: JEDES "<" maskieren, nicht nur "</".
# "</script>" bricht den Datenblock auf; "<!--" gefolgt von "<script" schickt
# den HTML-Tokenizer in "script data double escaped" und verschluckt den Block
# ebenso — die Seite bliebe still auf "Wird geladen ...". \u003c ist in JSON
# gültig und liefert beim Parsen wieder "<".
$json = $json.Replace("<", "\u003c")

$templatePfad = Join-Path $LoopDir "report-template.html"
if (-not (Test-Path $templatePfad)) {
    Write-Output "  - Report übersprungen: report-template.html fehlt."
    exit 0
}
$html = (Lies $templatePfad).Replace("/*{{LOOP_DATA}}*/", $json)

# UTF-8 ohne BOM schreiben
[System.IO.File]::WriteAllText((Join-Path $LoopDir "report.html"), $html, [System.Text.UTF8Encoding]::new($false))
```

- [ ] **Schritt 3: Generator gegen die Demo laufen lassen**

```powershell
.\demo\setup-demo.ps1 -Force
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run
.\demo\verify-report.ps1 -ProjectDir .\demo-run
```

Erwartet: Alle Prüfungen bestanden, Exit 0. `setup-demo.ps1` kopiert `template/loop/` mit, die neuen Dateien liegen also bereits in `demo-run/loop/`.

- [ ] **Schritt 4: Fehlendes Template prüfen (fail-open)**

```powershell
Remove-Item .\demo-run\loop\report-template.html
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run
echo "Exit: $LASTEXITCODE"
```

Erwartet: Meldung `Report übersprungen: report-template.html fehlt.` und Exit-Code **0**, kein Abbruch.

- [ ] **Schritt 5: Committen**

```bash
git add template/loop/report.ps1 template/loop/report-template.html
git commit -m "Report-Generator (PowerShell): Datensammlung und JSON-Einbettung"
```

---

### Task 3: Template — Gerüst, Gestaltung, Statusleiste

Ersetzt das minimale Template durch das echte Gerüst mit Gestaltung und der Statusleiste. Backlog, Posteingang und die übrigen Bereiche folgen in Task 4 und 5.

**Dateien:**
- Ändern: `template/loop/report-template.html` (vollständig ersetzen)

**Schnittstellen:**
- Konsumiert: `window.LOOP_DATA` nach Datenvertrag Spec §4
- Produziert: die Hilfsfunktionen `el(tag, klasse, text)` und `setzeText(ziel, text)` sowie die Container-IDs `#status`, `#posteingang`, `#backlog`, `#verifiziert`, `#formular`, `#lessons`. Tasks 4 und 5 füllen diese Container.

- [ ] **Schritt 1: Template vollständig ersetzen**

Ersetze `template/loop/report-template.html` (UTF-8 **ohne** BOM):

```html
<!doctype html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Agent Loop — Report</title>
<style>
  :root {
    --hg: #ffffff; --vg: #1a1a1a; --gedaempft: #6b7280; --rahmen: #e5e7eb;
    --karte: #f9fafb; --gruen: #059669; --rot: #dc2626; --gelb: #d97706; --blau: #2563eb;
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --hg: #111317; --vg: #e5e7eb; --gedaempft: #9ca3af; --rahmen: #2a2f3a;
      --karte: #191d24; --gruen: #34d399; --rot: #f87171; --gelb: #fbbf24; --blau: #60a5fa;
    }
  }
  * { box-sizing: border-box; }
  body {
    margin: 0; background: var(--hg); color: var(--vg);
    font: 15px/1.5 -apple-system, "Segoe UI", system-ui, sans-serif;
  }
  .huelle { max-width: 62rem; margin: 0 auto; padding: 0 1rem 4rem; }
  header {
    position: sticky; top: 0; z-index: 10; background: var(--hg);
    border-bottom: 1px solid var(--rahmen); padding: .75rem 0; margin-bottom: 1.5rem;
  }
  .kopfzeile { display: flex; flex-wrap: wrap; gap: .5rem 1.25rem; align-items: baseline; }
  .punkt { display: inline-block; width: .6rem; height: .6rem; border-radius: 50%; margin-right: .4rem; }
  .an { background: var(--gruen); } .aus { background: var(--gedaempft); }
  .zaehler { color: var(--gedaempft); font-size: .875rem; }
  h2 { font-size: .8rem; text-transform: uppercase; letter-spacing: .06em;
       color: var(--gedaempft); margin: 2rem 0 .75rem; }
  .karte { background: var(--karte); border: 1px solid var(--rahmen);
           border-radius: .5rem; padding: .75rem 1rem; margin-bottom: .5rem; }
  .karte.warnung { border-left: 3px solid var(--gelb); }
  .zeile { display: flex; gap: .75rem; align-items: baseline; flex-wrap: wrap; }
  .kennung { font-family: ui-monospace, Consolas, monospace; color: var(--gedaempft); }
  .titel { font-weight: 600; flex: 1; min-width: 12rem; }
  .marke { font-size: .78rem; padding: .1rem .5rem; border-radius: 1rem; border: 1px solid var(--rahmen); }
  .m-offen { color: var(--gedaempft); }
  .m-arbeit { color: var(--blau); border-color: var(--blau); }
  .m-fertig { color: var(--gruen); border-color: var(--gruen); }
  .m-eskaliert { color: var(--rot); border-color: var(--rot); }
  details > summary { cursor: pointer; color: var(--gedaempft); font-size: .875rem; margin-top: .5rem; }
  details[open] > summary { margin-bottom: .5rem; }
  pre { white-space: pre-wrap; word-break: break-word; font-size: .8125rem;
        background: var(--hg); border: 1px solid var(--rahmen); border-radius: .375rem;
        padding: .625rem; overflow-x: auto; margin: .375rem 0; }
  .leer { color: var(--gedaempft); font-style: italic; }
  .schalter { font-size: .8125rem; color: var(--gedaempft); display: flex; align-items: center; gap: .35rem; }
  a { color: var(--blau); }
</style>
</head>
<body>
<div class="huelle">
  <header><div id="status"></div></header>
  <main>
    <div id="posteingang"></div>
    <div id="backlog"></div>
    <div id="verifiziert"></div>
    <div id="formular"></div>
    <div id="lessons"></div>
  </main>
</div>

<script type="application/json" id="loop-daten">/*{{LOOP_DATA}}*/</script>
<script>
window.LOOP_DATA = (function () {
  try { return JSON.parse(document.getElementById("loop-daten").textContent); }
  catch (e) { return null; }
})();

(function () {
  "use strict";
  var D = window.LOOP_DATA;

  // --- Sichere Element-Erzeugung: NIEMALS innerHTML mit fremdem Text ---
  function el(tag, klasse, text) {
    var e = document.createElement(tag);
    if (klasse) { e.className = klasse; }
    if (text !== undefined && text !== null) { e.textContent = String(text); }
    return e;
  }
  function setzeText(ziel, text) { ziel.textContent = text === null || text === undefined ? "" : String(text); }
  window.LOOP_UI = { el: el, setzeText: setzeText };

  if (!D) {
    document.getElementById("status").appendChild(
      el("div", "leer", "Keine Daten eingebettet — bitte report.ps1 bzw. report.sh ausführen."));
    return;
  }

  // ---------------- Statusleiste ----------------
  var kopf = el("div", "kopfzeile");

  var zustand = el("div");
  zustand.appendChild(el("span", "punkt " + (D.loopAn ? "an" : "aus")));
  zustand.appendChild(el("strong", null, D.loopAn ? "Loop AN" : "Loop AUS"));
  if (D.laufAktiv) { zustand.appendChild(el("span", "zaehler", " · Lauf aktiv")); }
  kopf.appendChild(zustand);

  if (D.aktuelleTask) {
    var t = D.aktuelleTask + " · Versuch " + D.aktuellerVersuch;
    if (D.maxVersuche) { t += "/" + D.maxVersuche; }
    if (D.iteration) { t += " · Iteration " + D.iteration + "/" + D.maxIterationen; }
    kopf.appendChild(el("div", "zaehler", t));
  }

  kopf.appendChild(el("div", "zaehler", "Agent: " + (D.agent || "—") + " · Verifier: " + (D.verifier || "—")));
  kopf.appendChild(el("div", "zaehler", "Stand: " + D.erzeugt));

  var st = document.getElementById("status");
  st.appendChild(kopf);
  st.appendChild(el("div", "zaehler", "Projekt: " + D.projekt));
})();
</script>
</body>
</html>
```

- [ ] **Schritt 2: Report neu erzeugen und prüfen**

```powershell
.\demo\setup-demo.ps1 -Force
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run
.\demo\verify-report.ps1 -ProjectDir .\demo-run
```

Erwartet: alle Prüfungen bestanden, Exit 0.

- [ ] **Schritt 3: Sichtprüfung**

Öffne `demo-run\loop\report.html` im Browser. Erwartet: Statusleiste mit „Loop AUS", Agent- und Verifier-Namen, Zeitstempel, Projektname. Umlaute korrekt dargestellt.

- [ ] **Schritt 4: Committen**

```bash
git add template/loop/report-template.html
git commit -m "Report-Template: Gerüst, Gestaltung und Statusleiste"
```

---

### Task 4: Template — Taskblock-Parser und Backlog

**Dateien:**
- Ändern: `template/loop/report-template.html` (Skriptblock erweitern)

**Schnittstellen:**
- Konsumiert: `el()`, `setzeText()` aus Task 3; `D.roh.todo`, `D.versuche`, `D.maxVersuche`
- Produziert: `parseTasks(rohText)` → Array von Objekten `{id, titel, status, kritisch, ziel, akzeptanz:[{erledigt, text}], scope, feedback:[{versuch, quelle, text}]}`. Task 5 nutzt diese Funktion für den Posteingang.

- [ ] **Schritt 1: Parser und Backlog-Darstellung ergänzen**

Füge in `report-template.html` vor dem **letzten** Vorkommen von `})();` ein. **Achtung, der Anker ist mehrdeutig:** Die Zeichenfolge steht zweimal in der Datei — das erste Vorkommen schließt die Funktion, die `window.LOOP_DATA` lädt; wird dort eingefügt, ist die Seite zerstört. Das richtige Vorkommen ist das letzte und folgt unmittelbar auf die Zeile `st.appendChild(el("div", "zaehler", "Projekt: " + D.projekt));` bzw. auf den zuletzt ergänzten Block.

```javascript
  // ---------------- Taskblock-Parser ----------------
  // Format siehe Toolkit-Spec §5. Die Statuszeile wird wie in beiden Runnern
  // am Zeilenende verankert, damit ein "[status: done]" im Titel nicht stört.
  function parseTasks(roh) {
    if (!roh) { return []; }
    var zeilen = String(roh).split(/\r?\n/);
    var kopf = /^##\s+(T-[0-9A-Za-z_-]+):\s*(.*?)\s*\[status:\s*([A-Za-z-]+)\]\s*(?:\[critical:\s*(\w+)\])?\s*$/;
    var tasks = [], akt = null, feld = null, aktFeedback = null;

    function schliesse() {
      if (akt) { tasks.push(akt); }
      akt = null; feld = null; aktFeedback = null;
    }

    for (var i = 0; i < zeilen.length; i++) {
      var z = zeilen[i], m = z.match(kopf);
      if (m) {
        schliesse();
        akt = { id: m[1], titel: m[2], status: m[3], kritisch: (m[4] || "no") === "yes",
                ziel: "", akzeptanz: [], scope: "", feedback: [] };
        continue;
      }
      if (!akt) { continue; }

      var fb = z.match(/^\*\*Feedback Versuch\s+(\d+)\s*\(Quelle:\s*([^)]*)\)\:\*\*\s*(.*)$/);
      if (fb) {
        aktFeedback = { versuch: parseInt(fb[1], 10), quelle: fb[2].trim(), text: fb[3] };
        akt.feedback.push(aktFeedback);
        feld = "feedback";
        continue;
      }
      var mz = z.match(/^\*\*Ziel:\*\*\s*(.*)$/);
      if (mz) { akt.ziel = mz[1]; feld = "ziel"; aktFeedback = null; continue; }
      if (/^\*\*Akzeptanz:\*\*/.test(z)) { feld = "akzeptanz"; aktFeedback = null; continue; }
      var ms = z.match(/^\*\*Scope:\*\*\s*(.*)$/);
      if (ms) { akt.scope = ms[1]; feld = "scope"; aktFeedback = null; continue; }
      var mb = z.match(/^\*\*Blocker:\*\*\s*(.*)$/);
      if (mb) { akt.feedback.push({ versuch: 0, quelle: "blocker", text: mb[1] }); feld = null; continue; }

      if (feld === "akzeptanz") {
        var mk = z.match(/^-\s*\[([ xX])\]\s*(.*)$/);
        if (mk) { akt.akzeptanz.push({ erledigt: mk[1].toLowerCase() === "x", text: mk[2] }); continue; }
      }
      if (feld === "feedback" && aktFeedback && z.trim() !== "") {
        aktFeedback.text += (aktFeedback.text ? "\n" : "") + z;
      }
    }
    schliesse();
    return tasks;
  }
  window.LOOP_UI.parseTasks = parseTasks;

  var ALLE = parseTasks(D.roh && D.roh.todo);

  // ---------------- Gemeinsame Task-Karte ----------------
  var MARKE = { "open": ["m-offen", "offen"], "in-progress": ["m-arbeit", "in Arbeit"],
                "done": ["m-fertig", "erledigt"], "escalated": ["m-eskaliert", "eskaliert"] };

  function taskKarte(task, warnung) {
    var karte = el("div", "karte" + (warnung ? " warnung" : ""));
    var zeile = el("div", "zeile");
    zeile.appendChild(el("span", "kennung", task.id));
    zeile.appendChild(el("span", "titel", task.titel));
    if (task.kritisch) { zeile.appendChild(el("span", "marke m-eskaliert", "kritisch")); }
    var mk = MARKE[task.status] || ["m-offen", task.status];
    zeile.appendChild(el("span", "marke " + mk[0], mk[1]));
    var n = D.versuche && D.versuche[task.id];
    if (n) { zeile.appendChild(el("span", "zaehler", "Versuch " + n + "/" + D.maxVersuche)); }
    karte.appendChild(zeile);

    var det = el("details");
    var erledigt = task.akzeptanz.filter(function (a) { return a.erledigt; }).length;
    det.appendChild(el("summary", null,
      "Ziel · Akzeptanz (" + erledigt + "/" + task.akzeptanz.length + ") · Scope"
      + (task.feedback.length ? " · " + task.feedback.length + " Rückmeldung(en)" : "")));

    if (task.ziel) { det.appendChild(el("div", null, "Ziel: " + task.ziel)); }
    if (task.akzeptanz.length) {
      var ul = el("ul");
      task.akzeptanz.forEach(function (a) {
        ul.appendChild(el("li", null, (a.erledigt ? "✓ " : "○ ") + a.text));
      });
      det.appendChild(ul);
    }
    if (task.scope) { det.appendChild(el("div", "zaehler", "Scope: " + task.scope)); }
    task.feedback.forEach(function (f) {
      det.appendChild(el("div", "zaehler",
        f.quelle === "blocker" ? "Blocker" : "Versuch " + f.versuch + " (" + f.quelle + ")"));
      det.appendChild(el("pre", null, f.text));
    });
    karte.appendChild(det);
    return karte;
  }
  window.LOOP_UI.taskKarte = taskKarte;

  // ---------------- Backlog ----------------
  var offen = ALLE.filter(function (t) { return t.status === "open" || t.status === "in-progress"; });
  var bl = document.getElementById("backlog");
  bl.appendChild(el("h2", null, "Backlog"));
  if (offen.length === 0) {
    bl.appendChild(el("div", "leer", "Keine offenen Tasks."));
  } else {
    offen.forEach(function (t) { bl.appendChild(taskKarte(t, false)); });
  }

  // Zählwerk in der Statusleiste nachtragen
  var fertig = ALLE.filter(function (t) { return t.status === "done"; }).length;
  var esk = ALLE.filter(function (t) { return t.status === "escalated"; }).length;
  document.getElementById("status").appendChild(el("div", "zaehler",
    fertig + " verifiziert · " + offen.length + " offen · " + esk + " eskaliert"));
```

- [ ] **Schritt 2: Gegen die Demo prüfen**

```powershell
.\demo\setup-demo.ps1 -Force
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run
.\demo\verify-report.ps1 -ProjectDir .\demo-run
```

Erwartet: Exit 0. Im Browser: drei Demo-Tasks im Backlog, aufklappbar, mit Akzeptanzkriterien.

- [ ] **Schritt 3: Committen**

```bash
git add template/loop/report-template.html
git commit -m "Report-Template: Taskblock-Parser und Backlog-Ansicht"
```

---

### Task 5: Template — Posteingang, Verifiziert, Lessons, Task-Formular

**Dateien:**
- Ändern: `template/loop/report-template.html` (Skriptblock erweitern)

**Schnittstellen:**
- Konsumiert: `el()`, `parseTasks()`, `taskKarte()` aus Tasks 3 und 4; `D.roh.done`, `D.roh.eskalationen`, `D.roh.lessons`, `D.remoteUrl`
- Produziert: nichts für spätere Tasks

- [ ] **Schritt 1: Restliche Bereiche ergänzen**

Füge erneut vor dem **letzten** Vorkommen von `})();` ein — nicht vor dem ersten, das die Datenlade-Funktion schließt:

```javascript
  // ---------------- Posteingang (entfällt komplett, wenn leer) ----------------
  var eskalierte = ALLE.filter(function (t) { return t.status === "escalated"; });
  if (eskalierte.length > 0) {
    var pe = document.getElementById("posteingang");
    pe.appendChild(el("h2", null, "⚠ Dein Posteingang — " + eskalierte.length + " eskaliert"));
    eskalierte.forEach(function (t) { pe.appendChild(taskKarte(t, true)); });

    if (D.roh && D.roh.eskalationen && D.roh.eskalationen.trim() !== "") {
      var det = el("details");
      det.appendChild(el("summary", null, "Eskalationsprotokoll (escalations.md)"));
      det.appendChild(el("pre", null, D.roh.eskalationen));
      pe.appendChild(det);
    }

    // Letztes Verifier-Urteil — beim Nachvollziehen einer Eskalation der
    // erste Anlaufpunkt.
    if (D.verdict) {
      var dv = el("details");
      dv.appendChild(el("summary", null, "Letztes Verifier-Urteil"));
      dv.appendChild(el("pre", null, D.verdict));
      pe.appendChild(dv);
    }

    // Zuletzt geprüfter Diff, ggf. gekürzt (Spec §7).
    if (D.diff) {
      var dd = el("details");
      dd.appendChild(el("summary", null,
        "Zuletzt geprüfter Diff" + (D.diffGekuerzt ? " (gekürzt)" : "")));
      if (D.diffGekuerzt) {
        dd.appendChild(el("div", "zaehler",
          "Gekürzt bei 200 KB — vollständig in loop/state/current-diff.patch"));
      }
      dd.appendChild(el("pre", null, D.diff));
      pe.appendChild(dd);
    }
  }

  // ---------------- Verifiziert ----------------
  var vf = document.getElementById("verifiziert");
  vf.appendChild(el("h2", null, "Verifiziert"));
  var zeilenDone = String((D.roh && D.roh.done) || "").split(/\r?\n/)
    .map(function (z) { return z.match(/^-\s*(\S+)\s*\|\s*(.*?)\s*\|\s*([0-9a-f]+)\s*\|\s*(.*)$/); })
    .filter(Boolean);
  if (zeilenDone.length === 0) {
    vf.appendChild(el("div", "leer", "Noch nichts verifiziert."));
  } else {
    zeilenDone.forEach(function (m) {
      var k = el("div", "karte"), z = el("div", "zeile");
      z.appendChild(el("span", "kennung", m[1]));
      z.appendChild(el("span", "titel", m[2]));
      var kurz = m[3].substring(0, 8);
      if (D.remoteUrl) {
        var a = el("a", "kennung", kurz);
        a.href = D.remoteUrl + "/commit/" + m[3];
        a.rel = "noopener noreferrer";
        z.appendChild(a);
      } else {
        z.appendChild(el("span", "kennung", kurz));
      }
      z.appendChild(el("span", "zaehler", m[4]));
      k.appendChild(z);
      vf.appendChild(k);
    });
  }

  // ---------------- Task-Formular ----------------
  var fm = document.getElementById("formular");
  fm.appendChild(el("h2", null, "Neue Task formulieren"));
  var box = el("div", "karte");

  var hoechste = 0;
  ALLE.forEach(function (t) {
    var n = parseInt(String(t.id).replace(/^T-/, ""), 10);
    if (!isNaN(n) && n > hoechste) { hoechste = n; }
  });
  var naechsteId = "T-" + String(hoechste + 1).padStart(3, "0");

  function feld(beschriftung, mehrzeilig, vorbelegt) {
    var huelle = el("div");
    huelle.appendChild(el("div", "zaehler", beschriftung));
    var eingabe = document.createElement(mehrzeilig ? "textarea" : "input");
    if (mehrzeilig) { eingabe.rows = 3; }
    eingabe.value = vorbelegt || "";
    eingabe.style.cssText = "width:100%;padding:.4rem;font:inherit;background:var(--hg);"
      + "color:var(--vg);border:1px solid var(--rahmen);border-radius:.375rem;margin-bottom:.5rem";
    huelle.appendChild(eingabe);
    box.appendChild(huelle);
    return eingabe;
  }

  var eId    = feld("ID", false, naechsteId);
  var eTitel = feld("Titel", false, "");
  var eZiel  = feld("Ziel (eine testbare Aussage)", true, "");
  var eAkz   = feld("Akzeptanzkriterien — eine Zeile je Kriterium", true, "");
  var eScope = feld("Scope (welche Dateien angefasst werden dürfen)", false, "");

  var kritisch = document.createElement("input");
  kritisch.type = "checkbox";
  var lblK = el("label", "schalter");
  lblK.appendChild(kritisch);
  lblK.appendChild(el("span", null, "als kritisch markieren"));
  box.appendChild(lblK);

  var ausgabe = el("pre", null, "");
  var knopf = el("button", null, "In die Zwischenablage");
  knopf.style.cssText = "margin:.5rem .5rem .5rem 0;padding:.4rem .9rem;font:inherit;cursor:pointer;"
    + "background:var(--karte);color:var(--vg);border:1px solid var(--rahmen);border-radius:.375rem";

  function bauen() {
    var zeilen = [];
    zeilen.push("## " + (eId.value || naechsteId) + ": " + (eTitel.value || "Kurztitel")
      + " [status: open] [critical: " + (kritisch.checked ? "yes" : "no") + "]");
    zeilen.push("**Ziel:** " + (eZiel.value || ""));
    zeilen.push("**Akzeptanz:**");
    var k = (eAkz.value || "").split(/\r?\n/).filter(function (s) { return s.trim() !== ""; });
    if (k.length === 0) { k = ["prüfbares Kriterium"]; }
    k.forEach(function (s) { zeilen.push("- [ ] " + s.trim().replace(/^-\s*(\[[ xX]\]\s*)?/, "")); });
    zeilen.push("**Scope:** " + (eScope.value || ""));
    return zeilen.join("\n");
  }
  function aktualisieren() { setzeText(ausgabe, bauen()); }
  [eId, eTitel, eZiel, eAkz, eScope].forEach(function (e) { e.addEventListener("input", aktualisieren); });
  kritisch.addEventListener("change", aktualisieren);

  knopf.addEventListener("click", function () {
    var text = bauen();
    function fertig() { setzeText(knopf, "Kopiert ✓"); setTimeout(function () { setzeText(knopf, "In die Zwischenablage"); }, 1500); }
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(text).then(fertig, function () { setzeText(knopf, "Bitte von Hand kopieren"); });
    } else {
      setzeText(knopf, "Bitte von Hand kopieren");
    }
  });

  box.appendChild(knopf);
  box.appendChild(el("div", "zaehler", "Block in loop/tasks/todo.md einfügen — der Report schreibt bewusst nicht selbst."));
  box.appendChild(ausgabe);
  fm.appendChild(box);
  aktualisieren();

  // ---------------- Regeln aus Fehlern ----------------
  if (D.roh && D.roh.lessons && D.roh.lessons.trim() !== "") {
    var anzahl = D.roh.lessons.split(/\r?\n/).filter(function (z) { return /^\s*-\s+\S/.test(z); }).length;
    var ls = document.getElementById("lessons");
    ls.appendChild(el("h2", null, "Regeln aus Fehlern"));
    var dl = el("details");
    dl.appendChild(el("summary", null, anzahl + " Regel(n) aus lessons.md"));
    dl.appendChild(el("pre", null, D.roh.lessons));
    ls.appendChild(dl);
  }
```

- [ ] **Schritt 2: Vollständigen Demo-Lauf durchführen**

```powershell
.\demo\setup-demo.ps1 -Force
.\demo-run\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run
.\demo\verify-report.ps1 -ProjectDir .\demo-run
```

Erwartet: Exit 0. Im Browser: Posteingang mit T-003 ganz oben (die Demo eskaliert T-003), zwei Einträge unter „Verifiziert", Formular mit vorbelegter ID `T-004`.

- [ ] **Schritt 3: Sicherheitsprüfung — Agenten-Text wird nicht als HTML gedeutet**

```powershell
Add-Content .\demo-run\loop\tasks\todo.md "`n## T-099: Test <script>window.EINGESCHLEUST=1</script> [status: open] [critical: no]`n**Ziel:** Prüfung`n**Akzeptanz:**`n- [ ] x`n**Scope:** keiner"
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run
```

Öffne die Seite, öffne die Browser-Konsole und gib `window.EINGESCHLEUST` ein.
Erwartet: `undefined`. Der Titel muss als **Text** sichtbar sein, einschließlich der `<script>`-Zeichen.

- [ ] **Schritt 4: Committen**

```bash
git add template/loop/report-template.html
git commit -m "Report-Template: Posteingang, Verifiziert, Lessons und Task-Formular"
```

---

### Task 6: Selbstnachladen mit Abschalter

**Dateien:**
- Ändern: `template/loop/report-template.html`

**Schnittstellen:**
- Konsumiert: `el()`, `D.laufAktiv`
- Produziert: nichts für spätere Tasks

- [ ] **Schritt 1: Nachlade-Schalter ergänzen**

Füge erneut vor dem **letzten** Vorkommen von `})();` ein — nicht vor dem ersten, das die Datenlade-Funktion schließt:

```javascript
  // ---------------- Selbstnachladen (nur bei aktivem Lauf) ----------------
  var SCHLUESSEL = "agentLoopReportNachladen";
  var nachladenAn = localStorage.getItem(SCHLUESSEL) !== "aus";

  var kasten = document.createElement("input");
  kasten.type = "checkbox";
  kasten.checked = nachladenAn;
  var lbl = el("label", "schalter");
  lbl.appendChild(kasten);
  lbl.appendChild(el("span", null, "alle 3 s neu laden"));
  document.getElementById("status").appendChild(lbl);

  var uhr = null;
  function steuern() {
    if (uhr) { clearTimeout(uhr); uhr = null; }
    if (kasten.checked && D.laufAktiv) {
      uhr = setTimeout(function () { location.reload(); }, 3000);
    }
  }
  kasten.addEventListener("change", function () {
    localStorage.setItem(SCHLUESSEL, kasten.checked ? "an" : "aus");
    steuern();
  });
  if (!D.laufAktiv) {
    lbl.appendChild(el("span", "zaehler", " (kein Lauf aktiv)"));
  }
  steuern();
```

- [ ] **Schritt 2: Beide Zustände prüfen**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run
```

Erwartet ohne `-LaufAktiv`: Schalter zeigt „(kein Lauf aktiv)", die Seite lädt **nicht** neu.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\report.ps1 -ProjectDir .\demo-run -LaufAktiv -Iteration 2 -AktuelleTask "T-002" -Versuch 1
```

Erwartet: Statusleiste zeigt „Lauf aktiv" und „T-002 · Versuch 1 · Iteration 2/20"; die Seite lädt sich alle 3 Sekunden neu. Häkchen entfernen → Nachladen stoppt, Einstellung überlebt einen manuellen Reload.

- [ ] **Schritt 3: Committen**

```bash
git add template/loop/report-template.html
git commit -m "Report-Template: Selbstnachladen bei aktivem Lauf, abschaltbar"
```

---

### Task 7: Generator Bash mit Paritätsnachweis

**Dateien:**
- Erstellen: `template/loop/report.sh`
- Erstellen: `demo/verify-parity.sh`

**Schnittstellen:**
- Konsumiert: Datenvertrag Spec §4, Template aus Tasks 3–6
- Produziert: `report.sh` mit den Parametern `--project-dir <pfad>` (Pflicht), `--iteration <int>`, `--aktuelle-task <string>`, `--versuch <int>`, `--lauf-aktiv`. Diese Signatur nutzt Task 8.

- [ ] **Schritt 1: Paritätstest schreiben (schlägt zuerst fehl)**

Erstelle `demo/verify-parity.sh` (UTF-8 ohne BOM):

```bash
#!/usr/bin/env bash
# Prüft, dass report.ps1 und report.sh für dieselbe Eingabe strukturgleiches
# JSON erzeugen — insbesondere beim Escaping von Sonderzeichen und Umlauten.
set -u
PROJEKT="${1:?Aufruf: verify-parity.sh <projektverzeichnis>}"
PROJEKT="$(cd "$PROJEKT" && pwd)"
FEHLER=0

# Task mit Sonderzeichen anlegen: Anführungszeichen, Backslash, Markup, Umlaute
cat >> "$PROJEKT/loop/tasks/todo.md" <<'EOF'

## T-900: Sonderzeichen "zitiert" \ <script>x</script> Größe [status: open] [critical: no]
**Ziel:** Prüft Escaping — Tabulator	und Umlaute äöüß
**Akzeptanz:**
- [ ] Zeichen bleiben erhalten
**Scope:** keiner
EOF

json_aus() {  # $1 = erzeugte HTML-Datei → eingebettetes JSON
  # Der Datenblock enthält "<\/script>" (maskiert), die Suche nach dem echten
  # schließenden Tag bricht daher nicht vorzeitig ab.
  sed -n 's|.*<script type="application/json" id="loop-daten">\(.*\)</script>.*|\1|p' "$1" | head -1
}

bash "$PROJEKT/loop/report.sh" --project-dir "$PROJEKT"
cp "$PROJEKT/loop/report.html" "$PROJEKT/loop/report.sh.html"
powershell -NoProfile -ExecutionPolicy Bypass -File "$PROJEKT/loop/report.ps1" -ProjectDir "$PROJEKT"
cp "$PROJEKT/loop/report.html" "$PROJEKT/loop/report.ps1.html"

A=$(json_aus "$PROJEKT/loop/report.sh.html")
B=$(json_aus "$PROJEKT/loop/report.ps1.html")

pruefe() { if [ "$2" = "ja" ]; then echo "  OK      $1"; else echo "  FEHLER  $1"; FEHLER=$((FEHLER+1)); fi; }

[ -n "$A" ] && pruefe "Bash-Generator hat JSON eingebettet" ja || pruefe "Bash-Generator hat JSON eingebettet" nein
[ -n "$B" ] && pruefe "PS-Generator hat JSON eingebettet" ja   || pruefe "PS-Generator hat JSON eingebettet" nein

# Beide müssen gültiges JSON sein und im Feld roh.todo denselben Text tragen.
FELD_A=$(printf '%s' "$A" | python -c "import sys,json; print(json.load(sys.stdin)['roh']['todo'])" 2>/dev/null)
FELD_B=$(printf '%s' "$B" | python -c "import sys,json; print(json.load(sys.stdin)['roh']['todo'])" 2>/dev/null)
[ -n "$FELD_A" ] && pruefe "Bash-JSON ist parsebar" ja || pruefe "Bash-JSON ist parsebar" nein
[ -n "$FELD_B" ] && pruefe "PS-JSON ist parsebar" ja   || pruefe "PS-JSON ist parsebar" nein
[ "$FELD_A" = "$FELD_B" ] && pruefe "roh.todo identisch in beiden Generatoren" ja \
                          || pruefe "roh.todo identisch in beiden Generatoren" nein

case "$FELD_A" in *'"zitiert"'*) pruefe "Anführungszeichen erhalten" ja ;; *) pruefe "Anführungszeichen erhalten" nein ;; esac
case "$FELD_A" in *'äöüß'*)      pruefe "Umlaute erhalten" ja ;;          *) pruefe "Umlaute erhalten" nein ;; esac
case "$FELD_A" in *'<script>'*)  pruefe "Markup als Text erhalten" ja ;;  *) pruefe "Markup als Text erhalten" nein ;; esac

rm -f "$PROJEKT/loop/report.sh.html" "$PROJEKT/loop/report.ps1.html"
echo ""
if [ "$FEHLER" -eq 0 ]; then echo "ERGEBNIS: Parität bestätigt."; exit 0
else echo "ERGEBNIS: $FEHLER Prüfung(en) fehlgeschlagen."; exit 1; fi
```

- [ ] **Schritt 2: Fehlschlag bestätigen**

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File ./demo/setup-demo.ps1 -Force
bash demo/verify-parity.sh ./demo-run
```

Erwartet: Fehler, weil `report.sh` noch nicht existiert.

- [ ] **Schritt 3: Bash-Generator schreiben**

Erstelle `template/loop/report.sh` (UTF-8 ohne BOM):

```bash
#!/usr/bin/env bash
# =====================================================================
#  Agent-Loop-Report — Generator (Unix)
#  Funktionsgleich zu report.ps1. Datenvertrag: Spec §4.
# =====================================================================
set -u

PROJECT_DIR=""; ITERATION=0; AKTUELLE_TASK=""; VERSUCH=0; LAUF_AKTIV=false
while [ $# -gt 0 ]; do
  case "$1" in
    --project-dir)    PROJECT_DIR="$2"; shift 2 ;;
    --iteration)      ITERATION="$2"; shift 2 ;;
    --aktuelle-task)  AKTUELLE_TASK="$2"; shift 2 ;;
    --versuch)        VERSUCH="$2"; shift 2 ;;
    --lauf-aktiv)     LAUF_AKTIV=true; shift ;;
    *) shift ;;
  esac
done
[ -n "$PROJECT_DIR" ] || { echo "  - Report übersprungen: --project-dir fehlt."; exit 0; }

PROJECT_DIR="$(cd "$PROJECT_DIR" && pwd)"
LOOP_DIR="$PROJECT_DIR/loop"
STATE_DIR="$LOOP_DIR/state"

# --- JSON-Escaping (der kritische Paritätspunkt) ---
json_str() {
  local s="${1-}"
  s="${s//\\/\\\\}"      # Backslash zuerst
  s="${s//\"/\\\"}"      # Anführungszeichen
  s="${s//$'\r'/\\r}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\t'/\\t}"
  # verbleibende Steuerzeichen unter U+0020 entfernen
  s="$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037')"
  printf '"%s"' "$s"
}
lies() { [ -f "$1" ] && cat "$1" || printf ''; }
cfg_wert() {  # $1 = Key → Skalarwert aus loop.config.json
  grep -m1 -o "\"$1\"[[:space:]]*:[[:space:]]*[^,}]*" "$LOOP_DIR/loop.config.json" 2>/dev/null \
    | sed -E "s/\"$1\"[[:space:]]*:[[:space:]]*//; s/^\"//; s/\"?[[:space:]]*$//"
}

AGENT="$(cfg_wert agent)"
MAX_VERSUCHE="$(cfg_wert maxAttemptsPerTask)"; MAX_VERSUCHE="${MAX_VERSUCHE:-0}"
MAX_ITER="$(cfg_wert maxIterationsPerRun)";    MAX_ITER="${MAX_ITER:-0}"
VER_AN="$(cfg_wert verifierEnabled)"; VER_AN="${VER_AN:-true}"
if printf '%s' "$VER_AN" | grep -qi '^true$'; then
  VERIFIER="$(cfg_wert verifierAgent)"; [ -n "$VERIFIER" ] || VERIFIER="$AGENT"
else
  VERIFIER="deaktiviert"
fi

TASK_JETZT="$AKTUELLE_TASK"
[ -n "$TASK_JETZT" ] || TASK_JETZT="$(lies "$STATE_DIR/current-task.txt" | tr -d '\r\n')"

# --- Versuchszähler: gültiges JSON-Objekt oder {} ---
VERSUCHE_JSON="{}"
if [ -f "$STATE_DIR/attempts.json" ]; then
  V="$(tr -d '\r\n' < "$STATE_DIR/attempts.json")"
  case "$V" in \{*\}) VERSUCHE_JSON="$V" ;; esac
fi

# --- Commits ---
COMMITS="["; ERSTER=1
while IFS='|' read -r SHA TITEL; do
  [ -n "$SHA" ] || continue
  [ $ERSTER -eq 1 ] || COMMITS="$COMMITS,"
  ERSTER=0
  COMMITS="$COMMITS{\"sha\":$(json_str "$SHA"),\"titel\":$(json_str "$TITEL")}"
done <<EOF
$(git -C "$PROJECT_DIR" log --oneline -n 20 --format='%h%x7C%s' 2>/dev/null)
EOF
COMMITS="$COMMITS]"

# --- Remote-URL ---
REMOTE="$(git -C "$PROJECT_DIR" config --get remote.origin.url 2>/dev/null || printf '')"
case "$REMOTE" in
  https://github.com/*) REMOTE="${REMOTE%.git}"; REMOTE_JSON="$(json_str "$REMOTE")" ;;
  git@github.com:*)     REMOTE="https://github.com/${REMOTE#git@github.com:}"; REMOTE="${REMOTE%.git}"; REMOTE_JSON="$(json_str "$REMOTE")" ;;
  *) REMOTE_JSON="null" ;;
esac

# --- Diff mit Größengrenze (200 KB) ---
DIFF_JSON="null"; DIFF_GEKUERZT="false"
if [ -f "$STATE_DIR/current-diff.patch" ]; then
  GROESSE=$(wc -c < "$STATE_DIR/current-diff.patch")
  if [ "$GROESSE" -gt 204800 ]; then
    DIFF_JSON="$(json_str "$(head -c 204800 "$STATE_DIR/current-diff.patch")")"; DIFF_GEKUERZT="true"
  else
    DIFF_JSON="$(json_str "$(lies "$STATE_DIR/current-diff.patch")")"
  fi
fi

VERDICT="$(lies "$STATE_DIR/verdict.md")"
[ -n "$VERDICT" ] && VERDICT_JSON="$(json_str "$VERDICT")" || VERDICT_JSON="null"
[ -n "$TASK_JETZT" ] && TASK_JSON="$(json_str "$TASK_JETZT")" || TASK_JSON="null"
[ -f "$STATE_DIR/loop.enabled" ] && LOOP_AN="true" || LOOP_AN="false"

JSON="{\"erzeugt\":$(json_str "$(date '+%Y-%m-%d %H:%M')"),\
\"projekt\":$(json_str "$(basename "$PROJECT_DIR")"),\
\"loopAn\":$LOOP_AN,\"laufAktiv\":$LAUF_AKTIV,\
\"agent\":$(json_str "$AGENT"),\"verifier\":$(json_str "$VERIFIER"),\
\"maxVersuche\":${MAX_VERSUCHE:-0},\"aktuelleTask\":$TASK_JSON,\
\"aktuellerVersuch\":${VERSUCH:-0},\"iteration\":${ITERATION:-0},\
\"maxIterationen\":${MAX_ITER:-0},\"versuche\":$VERSUCHE_JSON,\
\"remoteUrl\":$REMOTE_JSON,\
\"roh\":{\"todo\":$(json_str "$(lies "$LOOP_DIR/tasks/todo.md")"),\
\"done\":$(json_str "$(lies "$LOOP_DIR/tasks/done.md")"),\
\"eskalationen\":$(json_str "$(lies "$STATE_DIR/escalations.md")"),\
\"lessons\":$(json_str "$(lies "$LOOP_DIR/tasks/lessons.md")")},\
\"commits\":$COMMITS,\"verdict\":$VERDICT_JSON,\
\"diffGekuerzt\":$DIFF_GEKUERZT,\"diff\":$DIFF_JSON}"

# SICHERHEITSKRITISCH: JEDES "<" maskieren, nicht nur "</".
# "</script>" bricht den Datenblock auf; "<!--" gefolgt von "<script" schickt
# den HTML-Tokenizer in "script data double escaped" und verschluckt den Block
# ebenso. "\u003c" ist in JSON gültig und liefert beim Parsen wieder "<".
# Der Ersatz MUSS über eine Variable laufen — bei direkt eingesetztem Backslash
# verschluckt Bash ihn und die Maskierung bleibt wirkungslos (empirisch geprüft).
ERSATZ='\u003c'
JSON="${JSON//</$ERSATZ}"

TEMPLATE="$LOOP_DIR/report-template.html"
if [ ! -f "$TEMPLATE" ]; then
  echo "  - Report übersprungen: report-template.html fehlt."
  exit 0
fi

# Platzhalter ersetzen; awk statt sed, damit Sonderzeichen im JSON unangetastet
# bleiben. "/*{{LOOP_DATA}}*/" ist exakt 17 Zeichen lang — der Rest der Zeile
# beginnt daher bei i+17.
# WICHTIG: Die Daten gehen über die Umgebung an awk, nicht über -v.
# "awk -v" wertet Escape-Sequenzen im Wert aus und macht aus \u003c ein
# schlichtes u003c — das zerstört das JSON. ENVIRON interpretiert nichts.
LOOP_DATA_JSON="$JSON" awk 'BEGIN { daten = ENVIRON["LOOP_DATA_JSON"] }
{ i = index($0, "/*{{LOOP_DATA}}*/");
  if (i > 0) { print substr($0, 1, i-1) daten substr($0, i+17) } else { print }
}' "$TEMPLATE" > "$LOOP_DIR/report.html"
```

- [ ] **Schritt 4: Paritätstest erneut ausführen**

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File ./demo/setup-demo.ps1 -Force
bash demo/verify-parity.sh ./demo-run
```

Erwartet: `ERGEBNIS: Parität bestätigt.`, Exit 0.

- [ ] **Schritt 5: Committen**

```bash
git add template/loop/report.sh demo/verify-parity.sh
git commit -m "Report-Generator (Bash) mit Paritätstest gegen die PowerShell-Fassung"
```

---

### Task 8: Runner-Integration in beiden Fassungen

**Dateien:**
- Ändern: `runners/generic/run-loop.ps1` (nach Zeile 249, in beiden Ergebniszweigen, vor Zeile 371)
- Ändern: `runners/generic/run-loop.sh` (nach Zeile 233, in beiden Ergebniszweigen, vor Zeile 330)

**Schnittstellen:**
- Konsumiert: `report.ps1` aus Task 2, `report.sh` aus Task 7
- Produziert: nichts für spätere Tasks

- [ ] **Schritt 1: Aufruf-Hilfsfunktion in `run-loop.ps1` ergänzen**

Füge direkt **vor** der Zeile `Write-Output "Agent Loop gestartet — Projekt: ..."` (Zeile 249) ein:

```powershell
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
```

- [ ] **Schritt 2: Die drei Aufrufpunkte in `run-loop.ps1` setzen**

Direkt **nach** der Zeile `Write-Output "Agent Loop gestartet — ..."`:

```powershell
Update-Report 0 "" 0 $true
```

Direkt **nach** `Write-Output "  -> ERFOLG: Gates grün, Verifier PASS — verifiziert bei $($headSha.Substring(0,8))"`:

```powershell
        Update-Report $iteration "" 0 $true
```

Direkt **nach** beiden `-> FEHLVERSUCH`-Ausgaben (Zeilen 360 und 363):

```powershell
            Update-Report $iteration $task.Id $versuch $true
```

Direkt **vor** `Write-Output " Agent Loop beendet nach $iteration Iteration(en)"`:

```powershell
Update-Report $iteration "" 0 $false
```

- [ ] **Schritt 3: Dieselben Punkte in `run-loop.sh`**

Füge vor Zeile 233 (`echo "Agent Loop gestartet — ..."`) ein:

```bash
# Report-Erzeugung: fail-open, darf den Lauf niemals beeinflussen.
update_report() {  # $1=Iteration $2=TaskId $3=Versuch $4=aktiv(true/false)
  [ -f "$LOOP_DIR/report.sh" ] || return 0
  local zusatz=""
  [ "$4" = "true" ] && zusatz="--lauf-aktiv"
  bash "$LOOP_DIR/report.sh" --project-dir "$PROJECT_DIR" \
       --iteration "${1:-0}" --aktuelle-task "${2:-}" --versuch "${3:-0}" $zusatz >/dev/null 2>&1 \
    || echo "  - Hinweis: Report konnte nicht erzeugt werden."
  return 0
}
```

Danach die vier Aufrufe analog zu Schritt 2 setzen: nach der Startmeldung `update_report 0 "" 0 true`, nach der ERFOLG-Meldung `update_report "$ITERATION" "" 0 true`, nach beiden FEHLVERSUCH-Meldungen `update_report "$ITERATION" "$TASK_ID" "$VERSUCH" true`, und vor der Abschlussmeldung `update_report "$ITERATION" "" 0 false`.

- [ ] **Schritt 4: Vollständigen Demo-Lauf in beiden Fassungen**

```powershell
.\demo\setup-demo.ps1 -Force
.\demo-run\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
.\demo\verify-report.ps1 -ProjectDir .\demo-run
```

Erwartet: Lauf endet mit Exit 0 und dem gewohnten Ergebnis (T-001 und T-002 verifiziert, T-003 eskaliert); Prüfskript bestanden; der Report zeigt T-003 im Posteingang.

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File ./demo/setup-demo.ps1 -Force
bash ./demo-run/loop/loop-on.sh
bash ./demo-run/loop/run-loop.sh --project-dir ./demo-run
powershell -NoProfile -ExecutionPolicy Bypass -File ./demo/verify-report.ps1 -ProjectDir ./demo-run
```

Erwartet: dasselbe Ergebnis.

- [ ] **Schritt 5: Fail-open unter Last nachweisen**

```powershell
.\demo\setup-demo.ps1 -Force
Remove-Item .\demo-run\loop\report-template.html
.\demo-run\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
echo "Exit: $LASTEXITCODE"
```

Erwartet: Der Lauf endet regulär mit Exit 0 und unverändertem Ergebnis; lediglich der Report fehlt.

- [ ] **Schritt 6: Committen**

```bash
git add runners/generic/run-loop.ps1 runners/generic/run-loop.sh
git commit -m "Runner erzeugen den Report an drei Punkten (fail-open)"
```

---

### Task 9: Installer und .gitignore

**Dateien:**
- Ändern: `template/gitignore-snippet.txt`
- Ändern: `install.ps1:83-94`
- Ändern: `install.sh:68-76`

**Schnittstellen:**
- Konsumiert: nichts
- Produziert: nichts

- [ ] **Schritt 1: Snippet erweitern**

`template/gitignore-snippet.txt` wird zu:

```
# Agent Loop — Laufzeitzustand ist lokal (enthält u. a. den An/Aus-Schalter)
loop/state/

# Agent Loop — erzeugte Übersichtsseite
loop/report.html
```

- [ ] **Schritt 2: Zweite Idempotenzprüfung in `install.ps1`**

Ersetze den `.gitignore`-Block (Zeilen 83–94) durch:

```powershell
if (Test-Path $gi) {
    $giInhalt = Read-Utf8 $gi
    if ($giInhalt -notmatch '(?m)^loop/state/') {
        Write-Utf8 $gi ($giInhalt.TrimEnd() + "`n`n" + $snippet)
        Write-Output "  - .gitignore: loop/state/ und loop/report.html ergänzt."
    } elseif ($giInhalt -notmatch '(?m)^loop/report\.html') {
        # Bestandsinstallation: state/ ist da, report.html fehlt noch
        Write-Utf8 $gi ($giInhalt.TrimEnd() + "`n`n# Agent Loop — erzeugte Übersichtsseite`nloop/report.html`n")
        Write-Output "  - .gitignore: loop/report.html ergänzt."
    } else {
        Write-Output "  - .gitignore: Einträge bereits vorhanden."
    }
} else {
    Write-Utf8 $gi $snippet
    Write-Output "  - .gitignore angelegt (loop/state/, loop/report.html)."
}
```

- [ ] **Schritt 3: Dieselbe Prüfung in `install.sh`**

Ersetze den Block (Zeilen 68–76) durch:

```bash
GI="$TARGET/.gitignore"
if [ -f "$GI" ] && grep -q '^loop/state/' "$GI"; then
  if grep -q '^loop/report\.html' "$GI"; then
    echo "  - .gitignore: Einträge bereits vorhanden."
  else
    printf '\n# Agent Loop — erzeugte Übersichtsseite\nloop/report.html\n' >> "$GI"
    echo "  - .gitignore: loop/report.html ergänzt."
  fi
else
  [ -f "$GI" ] && printf '\n' >> "$GI"
  cat "$QUELLE/template/gitignore-snippet.txt" >> "$GI"
  echo "  - .gitignore: loop/state/ und loop/report.html ergänzt."
fi
```

- [ ] **Schritt 4: Alle vier Zweige prüfen**

```powershell
# a) Frische Installation ohne .gitignore
Remove-Item -Recurse -Force $env:TEMP\it-a -ErrorAction SilentlyContinue
New-Item -ItemType Directory $env:TEMP\it-a | Out-Null
cd $env:TEMP\it-a; git init -q; "x" | Out-File leer.txt; git add -A
git -c user.email=t@t -c user.name=t commit -qm "erster Commit"; cd -
.\install.ps1 -Target $env:TEMP\it-a
Get-Content $env:TEMP\it-a\.gitignore
```

Erwartet: Beide Einträge vorhanden.

```powershell
# b) Bestandsinstallation: .gitignore enthält nur loop/state/
Remove-Item -Recurse -Force $env:TEMP\it-b -ErrorAction SilentlyContinue
New-Item -ItemType Directory $env:TEMP\it-b | Out-Null
cd $env:TEMP\it-b; git init -q; "loop/state/" | Out-File -Encoding utf8 .gitignore
git add -A; git -c user.email=t@t -c user.name=t commit -qm "erster Commit"; cd -
.\install.ps1 -Target $env:TEMP\it-b
Get-Content $env:TEMP\it-b\.gitignore
```

Erwartet: `loop/report.html` wurde ergänzt, `loop/state/` bleibt einfach vorhanden.

Wiederhole beide Fälle mit `install.sh` und vergleiche das Ergebnis.

- [ ] **Schritt 5: Committen**

```bash
git add template/gitignore-snippet.txt install.ps1 install.sh
git commit -m "Installer: loop/report.html in die .gitignore, idempotent auch für Bestandsinstallationen"
```

---

### Task 10: Dokumentation

**Dateien:**
- Ändern: `README.md`, `README.de.md` (Abschnitt „File Layout" / „Dateien", neuer Absatz)
- Ändern: `CHANGELOG.md`
- Ändern: `CONTRIBUTING.md`

**Schnittstellen:** keine

- [ ] **Schritt 1: Dateiliste in beiden READMEs ergänzen**

Im Baumdiagramm des Abschnitts „File Layout" bzw. „Dateien" nach der Zeile zu `stop-gate.sh` einfügen:

```
├── report.ps1 / .sh     # erzeugt die Übersichtsseite
├── report-template.html # Vorlage dafür (Darstellung)
├── report.html          # erzeugt, gitignored — per Doppelklick öffnen
```

- [ ] **Schritt 2: Erklärenden Absatz ergänzen**

In `README.de.md` nach dem Dateibaum:

```markdown
## Übersichtsseite

Der Runner erzeugt bei jedem Lauf `loop/report.html` — eine einzelne Datei, die Backlog, laufende Task, verifizierte Arbeit und Eskalationen zusammenführt. Öffne sie per Doppelklick; während ein Lauf aktiv ist, aktualisiert sie sich alle drei Sekunden von selbst (abschaltbar in der Seite).

Kein Server, kein Port, keine Abhängigkeiten: Die Daten stecken in der Datei, deshalb genügt `file://`. Ohne laufenden Lauf erzeugst du sie mit `loop\report.ps1 -ProjectDir .` bzw. `bash loop/report.sh --project-dir .`.

Die Seite ist reine Anzeige. Sie schreibt nichts — das Formular „Neue Task formulieren" erzeugt einen fertigen Markdown-Block für die Zwischenablage, den du selbst in `loop/tasks/todo.md` einfügst. Damit bleibt der Runner alleiniger Besitzer des Zustands.
```

Sinngemäße englische Fassung in `README.md`.

- [ ] **Schritt 3: CHANGELOG ergänzen**

Über `## [0.1.2]`:

```markdown
## [Unreleased]

### Added

- **Übersichtsseite `loop/report.html`** — eine einzelne, self-contained HTML-Datei mit Backlog, laufender Task, verifizierter Arbeit und Eskalationen. Der Runner erzeugt sie an drei Punkten jedes Laufs; bei aktivem Lauf lädt sie sich alle drei Sekunden selbst nach und liefert damit eine Live-Ansicht **ohne Serverprozess und ohne Port**. Enthält ein Formular, das neue Tasks im korrekten Format für die Zwischenablage erzeugt — ohne Schreibzugriff auf den Zustand, der weiterhin allein dem Runner gehört. Keine neuen Abhängigkeiten. Design: `docs/superpowers/specs/2026-08-30-agent-loop-report-design.md`.
```

- [ ] **Schritt 4: CONTRIBUTING um die Prüfskripte ergänzen**

Im Abschnitt zur Demo-als-Testsuite ergänzen:

```markdown
After a demo run, also verify the report: `.\demo\verify-report.ps1 -ProjectDir .\demo-run` (exit 0 = all checks passed). To verify that both generators emit structurally identical JSON — the critical parity point for escaping — run `bash demo/verify-parity.sh ./demo-run`.
```

- [ ] **Schritt 5: Abschließender Gesamtdurchlauf**

```powershell
.\demo\setup-demo.ps1 -Force
.\demo-run\loop\loop-on.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File .\demo-run\loop\run-loop.ps1 -ProjectDir .\demo-run
.\demo\verify-report.ps1 -ProjectDir .\demo-run
bash demo/verify-parity.sh ./demo-run
```

Erwartet: Lauf mit dem bekannten Ergebnis, beide Prüfskripte mit Exit 0.

- [ ] **Schritt 6: Committen**

```bash
git add README.md README.de.md CHANGELOG.md CONTRIBUTING.md
git commit -m "Doku: Übersichtsseite in READMEs, CHANGELOG und CONTRIBUTING"
```

---

## Abschluss-Prüfliste

Vor der Meldung „fertig" müssen alle Punkte belegt sein:

- [ ] `demo/verify-report.ps1` endet mit Exit 0 nach einem vollständigen Demo-Lauf
- [ ] `demo/verify-parity.sh` bestätigt gleiches JSON aus beiden Generatoren
- [ ] Demo-Lauf mit `run-loop.ps1` **und** mit `run-loop.sh` liefert je das erwartete Ergebnis (T-001, T-002 verifiziert, T-003 eskaliert)
- [ ] Gelöschtes `report-template.html` lässt den Lauf regulär mit Exit 0 enden
- [ ] Ein Task-Titel mit `<script>` erscheint als Text; `window.EINGESCHLEUST` bleibt `undefined`
- [ ] Der Datenblock enthält kein rohes `<` — beide Generatoren maskieren jedes `<` (Spec §7)
- [ ] `loop/report.html` beginnt nicht mit einem BOM; Umlaute sind im Browser korrekt
- [ ] Installer ergänzt `loop/report.html` in beiden Zweigen (frisch und Bestandsinstallation), in `install.ps1` wie in `install.sh`
- [ ] Posteingang fehlt vollständig, wenn nichts eskaliert ist
