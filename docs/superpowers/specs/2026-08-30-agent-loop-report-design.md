# Agent-Loop-Report — Design-Spezifikation

Status: freigegeben
Datum: 2026-08-30
Betrifft: `loop/report.html`, `loop/report-template.html`, `loop/report.ps1|sh`, beide Runner, Installer

## 1. Problem und Ziel

Der Zustand eines Loop-Laufs verteilt sich heute über vier Dateien in zwei Verzeichnissen: `loop/tasks/todo.md` (Backlog mit Status und Feedback), `loop/tasks/done.md` (verifizierte Arbeit), `loop/state/escalations.md` (Posteingang des Menschen) und `loop/tasks/lessons.md` (gelernte Regeln). Dazu kommen Laufzeitdaten in `loop/state/`, das gitignored ist. Wer den Stand erfassen will, öffnet vier Dateien einzeln — während eines Laufs mehrfach.

Ziel ist **eine** Ansicht, die diese Quellen zusammenführt und drei Momente bedient:

- **Anfang** — eine neue Task im korrekten Format formulieren
- **Live** — während des Laufs sehen, woran gerade gearbeitet wird
- **Endstand** — nach dem Lauf erkennen, was fertig ist und was Handlungsbedarf hat

Nicht-Ziel ist eine Steuerung. Der Loop wird weiterhin über `loop-on/off` und den Runner gestartet; die Ansicht steuert nichts.

## 2. Leitprinzipien und Verhältnis zum Toolkit-Grundsatz

Das Toolkit wirbt an drei Stellen mit *„Kein Daemon, keine Datenbank, kein Dashboard"* (README.md, README.de.md, Toolkit-Design-Spec §2). Dieses Design hält den Grundsatz ein, statt ihn zu revidieren:

- **Kein Daemon.** Kein Serverprozess, kein Port, keine Hintergrundausführung. Die Seite ist eine Datei, die per Doppelklick über `file://` geöffnet wird.
- **Keine Datenbank.** Der Zustand bleibt ausschließlich in Git und Markdown. Der Report ist eine abgeleitete Ansicht ohne eigene Wahrheit und jederzeit verlustfrei neu erzeugbar.
- **Kein Dashboard im Sinne einer Bedienoberfläche.** Keine Schreibzugriffe auf `loop/state/` oder `todo.md`. Die Regel *„nur der Runner schreibt den Laufzeitzustand"* bleibt unangetastet.
- **Keine neuen Abhängigkeiten.** Kein Node, kein npm, kein Build-Schritt, keine externen Assets. Die erzeugte Datei ist self-contained.

## 3. Architektur: Trennung von Sammlung und Darstellung

Eine naheliegende Umsetzung — je ein Generator in PowerShell und Bash — würde die Darstellungslogik verdoppeln. Genau diese Doppelung war die Hauptquelle der Parität-Defekte in Release 0.1.1. Deshalb gilt:

```
loop/report-template.html      statisch, einmal geschrieben
    HTML + CSS + JS + Platzhalter /*{{LOOP_DATA}}*/
                    ▲
                    │ Platzhalter ersetzen
                    │
run-loop.ps1  ──┐   │
                ├───┴──→  Rohdaten sammeln  →  JSON  →  loop/report.html
run-loop.sh   ──┘
```

**Die Sammellogik existiert genau einmal je Plattform**, nämlich in `loop/report.ps1` bzw. `loop/report.sh`. Die Runner enthalten sie *nicht*, sondern rufen dieses Skript auf und übergeben die Laufzeitwerte, die nur sie kennen (Iteration, aktuelle Task, Versuchsnummer, aktiv ja/nein), als Parameter. Damit gibt es keinen zweiten Implementierungsort, der driften könnte.

**Das Skript parst nicht.** Es liest die Quelldateien als Rohtext, ergänzt die übergebenen Laufzeitwerte, serialisiert beides zu JSON und ersetzt damit den Platzhalter im Template. Das sind rund 40 Zeilen ohne Interpretation der Inhalte.

Wird `report.ps1|sh` nur mit dem Projektverzeichnis aufgerufen (manuell, ohne Lauf), wird die aktuelle Task aus `loop/state/current-task.txt` gelesen, soweit vorhanden, und `laufAktiv` auf `false` gesetzt. Während eines Laufs (`-LaufAktiv`) gibt der Runner die Task immer selbst an; der Rückgriff auf die Datei entfällt dann.

**Die gesamte Aufbereitung liegt im Template** — Markdown-Rendering, Statusfarben, Aufklappen, Sortierung, Zählungen. Dieser Teil existiert einmal und ist auf beiden Plattformen per Konstruktion identisch.

**Live-Ansicht ohne Server:** Die Daten sind in die Datei eingebettet, nicht per Netzwerk nachgeladen. Damit greift keine CORS-Beschränkung und `file://` genügt. Die Seite lädt sich per JavaScript neu — während eines Laufs alle 3 Sekunden, sonst alle 10, damit auch eine vor dem Start geöffnete Seite live wird. Aufgeklappte Bereiche, Scrollposition und ein angefangener Task-Entwurf überstehen das Neuladen (`sessionStorage`), und nachgeladen wird nie während einer Eingabe oder Textmarkierung. Das Nachladen bleibt über einen Schalter abstellbar (Zustand in `localStorage`). Ein kleines Skript im `<head>` lädt einmal nach, falls der Browser die Datei gerade beim Schreiben erwischt hat und das Hauptskript fehlt.

**Aufrufpunkte:** Start des Laufs, Beginn jeder Phase einer Iteration (Worker, Gates, Verifier) und Ende des Laufs — auf jedem Weg, auch bei Iterationslimit, Strg+C oder Fehler (`finally` bzw. `trap`). So zeigt die Seite, woran gerade gearbeitet wird, statt eine Iteration hinterherzuhinken. Zusätzlich als eigenständiges Skript `loop/report.ps1|sh` für die Erzeugung ohne Lauf.

## 4. Datenvertrag

Das eingebettete JSON ist der Vertrag zwischen beiden Runnern und dem Template. Beide Runner müssen strukturgleiches JSON erzeugen; Abweichungen sind Paritätsdefekte.

```jsonc
{
  "erzeugt":        "2026-08-30 19:41",   // lokale Zeit, Format yyyy-MM-dd HH:mm
  "projekt":        "aufmass",            // Basisname des Projektverzeichnisses
  "loopAn":         true,                 // Existenz von state/loop.enabled
  "laufAktiv":      true,                 // Lauf läuft (false beim Abschlussreport)
  "agent":          "claude-code",
  "verifier":       "claude-code",        // oder "deaktiviert"
  "maxVersuche":    3,
  "aktuelleTask":   "T-003",              // vom Runner übergeben (manuell: state/current-task.txt), oder null
  "aktuellerVersuch": 1,                  // der laufende Versuch; 0 wenn keine Task aktiv
  "phase":          "verifier",           // "worker" | "gates" | "verifier" | null
  "iteration":      3,
  "maxIterationen": 20,
  "timeoutMinuten": 30,                   // agentTimeoutMinutes — für den Hinweis "veralteter Lauf"
  "versuche":       { "T-003": 1 },       // aus state/attempts.json, nur gültige Paare "T-n": Zahl
  "remoteUrl":      "https://github.com/…", // oder null; für SHA-Verlinkung
  "roh": {
    "todo":         "…",                  // Dateiinhalt unverändert
    "done":         "…",
    "eskalationen": "…",
    "lessons":      "…"
  },
  "commits": [                            // die letzten 20, git log
    { "sha": "c5b5487", "titel": "T-001: Positionssumme mit Mehrwertsteuer" }
  ],
  "verdict":        "…",                  // state/verdict.md, oder null
  "diffGekuerzt":   false,                // true, wenn der Diff die Grenze überschritt
  "diff":           "…",                  // state/current-diff.patch, max. 204800 Bytes
  "platzhalterGates": ["loop/gates.sh"]   // Gate-Dateien mit unveränderter Vorlage
}
```

Fehlt eine Quelle, wird der typgerechte Leerwert gesetzt — nie eine Ausnahme: Zeichenketten werden zum Leerstring, `versuche` zu `{}`, `commits` und `platzhalterGates` zu `[]`, Einzelwerte wie `aktuelleTask`, `phase`, `verdict`, `diff` und `remoteUrl` zu `null`. `attempts.json` existiert erst nach dem ersten Fehlversuch; `versuche` ist davor `{}`, nicht `null`.

Beide Generatoren bereiten Zeichenketten identisch auf: Eine BOM am Dateianfang entfällt, ANSI-Farbsequenzen (ESC `[` … Buchstabe) und die übrigen Steuerzeichen unter U+0020 außer Tab, LF und CR werden entfernt, abschließende Zeilenumbrüche bleiben erhalten. Der Diff wird nach Bytes an einer UTF-8-Zeichengrenze gekürzt. `demo/verify-parity.sh` vergleicht alle Felder beider Generatoren für feindliche Eingaben.

Das Template parst `roh.todo` clientseitig nach dem Taskblock-Format der Toolkit-Spec §5 (Kopfzeile `## T-xxx: … [status: …] [critical: …]`, `**Ziel:**`, `**Akzeptanz:**` mit Checkboxen, `**Scope:**`, `**Feedback Versuch N (Quelle: …):**`). Die Statuszeile wird wie in beiden Runnern zeilenendverankert erkannt, damit ein `[status: done]` im Titel die Anzeige nicht verfälscht.

## 5. Seitenaufbau

Sortiert nach Handlungsbedarf, nicht chronologisch:

1. **Statusleiste** (klebt am oberen Rand): Loop an/aus, Lauf aktiv, aktuelle Task mit Versuchszähler, Iteration von Maximum, Zählwerk `n verifiziert · n offen · n eskaliert`, Erzeugungszeitpunkt.
2. **Posteingang** — eskalierte Tasks mit vollständigem Taskblock, allen Feedback-Blöcken samt Quelle und dem im Eskalationseintrag dokumentierten Commit-Bereich der unverifizierten Reste. **Der Block entfällt vollständig, wenn nichts eskaliert ist** — kein leerer Rahmen, keine Null-Meldung. Eine Seite ohne Posteingang bedeutet: nichts zu tun.
3. **Backlog** — alle nicht erledigten Tasks in Reihenfolge der Datei (der Runner nimmt die oberste offene zuerst; die Reihenfolge ist bedeutungstragend und wird nicht umsortiert). Je Task Statuspunkt, ID, Titel, Versuchszähler. Aufklappbar: Ziel, Akzeptanzkriterien mit Fortschritt (`3/6`), Scope, vorhandene Feedback-Blöcke.
4. **Verifiziert** — Einträge aus `done.md` mit Kurz-SHA und Zeitstempel. Die SHA wird zum Link, wenn `remoteUrl` gesetzt ist, sonst Text.
5. **Neue Task formulieren** — siehe §6.
6. **Regeln aus Fehlern** — `lessons.md`, eingeklappt, mit Anzahl.

## 6. Task-Formular

Felder: ID (vorbelegt mit der nächsthöheren freien Nummer aus `todo.md`), Titel, Ziel, Akzeptanzkriterien (mehrzeilig, eine Zeile je Kriterium), Scope, Schalter `critical`.

Ausgabe ist ein fertiger Markdown-Block im Format aus §4, den ein Knopf in die Zwischenablage legt. Der Block wird zusätzlich als Text angezeigt, damit er bei blockierter Zwischenablage von Hand kopierbar bleibt.

Das Formular **schreibt nicht** in `todo.md`. Der Anwender fügt den Block selbst ein. Diese Einschränkung ist beabsichtigt: Sie hält das Prinzip *„nur der Runner schreibt den Zustand"* und vermeidet Schreibkonflikte mit einem laufenden Lauf. Der Preis ist ein zusätzlicher Handgriff.

## 7. Robustheit und Sicherheit

**Fail-open, im bewussten Gegensatz zum restlichen System.** Überall sonst gilt fail-closed; hier nicht. Scheitert die Report-Erzeugung aus beliebigem Grund, wird eine einzeilige Warnung ausgegeben und der Lauf fortgesetzt. Eine defekte Übersichtsseite darf niemals eine Iteration verlieren oder einen Agenten stoppen. Konkret: Der Aufruf ist in beiden Runnern gekapselt (`try/catch` bzw. `|| true`), sein Rückgabewert beeinflusst weder Exit-Code noch Versuchszähler.

**JSON-Escaping ist der kritische Paritätspunkt.** In die Daten fließen Task-Titel, Feedback-Blöcke und Verifier-Begründungen — Text mit Anführungszeichen, Backslashes, Zeilenumbrüchen, Steuerzeichen und Umlauten. PowerShell nutzt `ConvertTo-Json`; Bash braucht eine eigene Escaping-Funktion, die mindestens `\`, `"`, Zeilenumbruch, Wagenrücklauf, Tabulator und Steuerzeichen unter U+0020 behandelt. Beide müssen für dieselbe Eingabe dasselbe JSON liefern (Test in §9).

**Keine HTML-Interpretation fremder Inhalte.** Feedback-Blöcke, Blocker-Notizen und Verifier-Begründungen stammen vom Agenten, nicht vom Anwender — im Verifikationslauf vom 2026-08-30 hat der Worker selbstständig einen mehrzeiligen Blocker in `todo.md` geschrieben. Solcher Text wird ausschließlich über `textContent` gesetzt, nie über `innerHTML`. Formatierung entsteht allein aus Strukturdaten, die der Generator selbst erzeugt. Damit kann kein Agent Markup oder Skript in die Ansicht einschleusen.

**Das JSON liegt in einem eigenen Datenblock, nicht in einer Zuweisung.** Die Daten stehen in `<script type="application/json" id="loop-daten">`; das Skript liest sie mit `JSON.parse(...)` in einem `try/catch`. Zwei Gründe: Eine Zuweisung der Form `window.LOOP_DATA = /*Platzhalter*/ null;` ergäbe nach der Ersetzung `= {…} null;` und damit einen Syntaxfehler, der die gesamte Seite lahmlegt. Und ein Datenblock wird vom Browser nicht ausgeführt.

Daraus folgt eine zwingende Maskierung: Beide Generatoren ersetzen im fertigen JSON **jedes** `<` durch `\u003c`, bevor sie es einsetzen. Zwei Ausbruchswege sind belegt: Ein `</script>` aus Agenten-Text beendet den Datenblock vorzeitig, und ein `<!--` gefolgt von einem `<script` ohne schließendes `-->` schickt den HTML-Tokenizer in den Zustand *script data double escaped*, in dem er den gesamten Datenblock verschluckt — die Seite bleibt dann still auf „Wird geladen …" stehen (mit einem spezifikationstreuen Parser nachgewiesen). Eine Maskierung nur von `</` deckt den zweiten Fall nicht ab. `\u003c` ist in JSON-Zeichenketten gültig und liefert beim Parsen wieder `<`.

**Größenbegrenzung.** Der Diff wird bei 200 KB (204800 Bytes, an einer UTF-8-Zeichengrenze) abgeschnitten, `diffGekuerzt` auf `true` gesetzt und in der Ansicht auf `loop/state/current-diff.patch` verwiesen. `git log` liefert maximal 20 Einträge. Große Inhalte laufen im Bash-Generator über Dateien und linear durch awk — nie über Umgebungsvariablen oder Argumente, die Linux auf 128 KiB je Zeichenkette begrenzt.

**Atomares Schreiben.** Beide Generatoren schreiben die Seite erst vollständig in eine Zwischendatei unter `loop/state/` und ersetzen `report.html` dann in einem Schritt. Ein Browser, der gerade neu lädt, sieht so nie eine halbe Seite, der das Nachladeskript am Dateiende fehlen würde.

**Fehlendes Template** führt zu einer Warnung, nicht zum Abbruch; der Runner zeigt sie einmal pro Lauf an.

**Encoding:** `loop/report.html` wird als UTF-8 **ohne** BOM geschrieben und trägt `<meta charset="utf-8">`. Das entspricht der Toolkit-Regel: `.ps1` mit BOM, alles andere ohne.

## 8. Integration

**Generator** (`template/loop/report.ps1` und `.sh`): trägt die gesamte Sammellogik (§3) und ist zugleich das Werkzeug für den manuellen Aufruf zwischendurch. Nimmt die Laufzeitwerte als optionale Parameter entgegen: `-Iteration`, `-AktuelleTask`, `-Versuch`, `-LaufAktiv` (bzw. `--iteration`, `--aktuelle-task`, `--versuch`, `--lauf-aktiv`).

**Runner** (`runners/generic/run-loop.ps1` und `.sh`): rufen ausschließlich den Generator auf — an drei Punkten (Start, nach jeder Iteration, Ende) und mit den Laufzeitwerten als Parameter. Die Runner enthalten selbst keine Sammel- oder Formatierungslogik.

**Installer** (`install.ps1` / `install.sh`): kopiert `report-template.html` und `report.ps1|sh` nach `<projekt>/loop/` und ergänzt `.gitignore` um `loop/report.html`. Die Datei ist erzeugter Zustand und gehört nicht ins Repo. Die bestehende Nicht-Überschreiben-Regel des Installers gilt unverändert.

**Ablageort** ist `loop/report.html` — neben den Skripten, per Doppelklick auffindbar. Bewusst nicht unter `loop/state/`, obwohl es dorthin gehören würde: Dieses Verzeichnis ist als Runner-Eigentum deklariert und der Anwender soll dort nicht suchen müssen.

## 9. Verifikation

Der Report hängt sich an die vorhandene Demo-als-Testsuite (`CONTRIBUTING.md`).

**Nach einem vollständigen Demo-Lauf maschinell prüfbar:**

- `loop/report.html` existiert und enthält keinen unaufgelösten Platzhalter `{{LOOP_DATA}}`
- alle drei Demo-Task-IDs sind enthalten, mit den erwarteten Endzuständen (T-001 verifiziert, T-002 verifiziert, T-003 eskaliert)
- der Posteingang-Block ist vorhanden, weil T-003 eskaliert
- Umlaute sind intakt (Prüfung auf eine bekannte Zeichenkette aus der Demo)
- das eingebettete JSON ist syntaktisch gültig

**Negativtests:**

- Bei gelöschtem `report-template.html` läuft die Demo vollständig durch, Exit-Code unverändert, Warnung erscheint
- Ein Task-Titel mit `"`, `\`, `<script>alert(1)</script>`, Zeilenumbruch und Umlauten führt in beiden Runnern zu **identischem** JSON, und die erzeugte Seite zeigt den Titel als Text an, ohne das Skript auszuführen

**Gerenderte Seite:** `demo/verify-report.ps1` prüft die Kriterien zusätzlich im Browser (headless Edge oder Chrome, falls vorhanden): Zählwerk, Posteingang, Verifiziert-Liste, keine eingeschleusten Elemente, genau drei Skriptblöcke.

**Sichtprüfung** einmalig gegen einen echten Lauf: Live-Nachladen funktioniert (auch für eine vor dem Lauf geöffnete Seite), Aufklappen, Scrollposition und Formular-Entwurf überstehen das Nachladen, leerer Posteingang wird ausgeblendet.

## 10. Bewusst nicht enthalten

- **Zeitachse aller Iterationen** — steht bereits in `done.md` und `escalations.md`
- **Live-Log des Agenten** — ein Textstrom, den im Betrieb niemand mitliest; er liegt in `loop/state/worker-output.log`
- **Schreiben in `todo.md`** — bricht die Eigentumsregel am Zustand (§2)
- **Statistiken über mehrere Läufe** — bräuchte persistente Historie, also faktisch eine Datenbank
- **Steuerelemente für Start/Stopp** — Nicht-Ziel nach §1

## 11. Risiken und Gegenmaßnahmen

| Risiko | Gegenmaßnahme |
|---|---|
| Escaping driftet zwischen PowerShell und Bash auseinander | Expliziter Paritätstest mit Sonderzeichen-Titel (§9); Test ist Teil der Demo-Suite |
| Agenten-Text schleust Markup ein | Ausschließlich `textContent`, nie `innerHTML` (§7) |
| Report-Fehler stoppt den Loop | Gekapselter Aufruf, Rückgabewert ohne Wirkung (§7); Negativtest mit gelöschtem Template |
| Taskblock-Parser im Template weicht von den Runnern ab | Gleiche Verankerung der Statuszeile am Zeilenende wie in beiden Runnern (§4) |
| Seite springt beim Lesen durch Auto-Reload | Abschaltbar, Zustand in `localStorage` (§3) |
| `report.html` landet versehentlich im Repo | Installer ergänzt `.gitignore` (§8) |
