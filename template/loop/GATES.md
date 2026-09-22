# Quality Gates — Definition of Done dieses Projekts

Die Gates sind der Hebel des gesamten Agent Loops: **Der Loop ist nur so gut wie diese Checks.**
Sie werden an drei Stellen ausgeführt — immer dieselben:

1. Vom **Worker-Agenten** selbst, bevor er eine Task abschließt (`loop/gates.ps1` bzw. `loop/gates.sh`)
2. Vom **Runner** nach jedem Agenten-Lauf, der die Task als `done` meldet (der Runner vertraut dem Agenten nicht)
3. Vom **Claude-Code-Stop-Hook** (falls installiert): Rote Gates blockieren das Session-Ende für bis zu 3 Nacharbeitsrunden in Folge

## Vertrag

- Exit-Code `0` = grün (alle Checks bestanden), jeder andere Wert = rot
- Diagnose auf stdout ausgeben — sie wird dem Agenten als Feedback in die Task geschrieben
- Gates müssen **zustandslos** sein: Sie prüfen den aktuellen Projektzustand, nicht einzelne Tasks
- Gates müssen auf einem frisch installierten Projekt **grün** sein (sonst blockiert alles sofort)

## Was hier eingetragen werden sollte (pro Projekt einmalig)

| Kategorie | Beispiele |
|---|---|
| Tests | `npm test`, `pytest`, `dotnet test`, `go test ./...` |
| Typprüfung | `tsc --noEmit`, `mypy` |
| Linting | `eslint .`, `ruff check` |
| Build | `npm run build`, `dotnet build` |
| Projektregeln | „keine TODO-Marker im Diff", „keine Secrets in Config-Dateien" |

Trage die Checks in `gates.ps1` **und** `gates.sh` ein (beide funktionsgleich halten,
damit der Loop auf jedem System läuft) und lösche die Platzhalterzeile — solange sie
steht, warnen Runner und Übersichtsseite vor Platzhalter-Gates.

Die Gates gehören dir: Ändert ein Worker sie, setzt der Runner das zurück und wertet
den Versuch als Fehlversuch. Eigene Änderungen zwischen zwei Läufen committen.

## Merksatz

Rutscht ein Fehlertyp durch den Loop, behebe nicht nur den Fehler —
**ergänze ein Gate oder eine Lesson (`loop/tasks/lessons.md`)**, damit die ganze
Fehlerklasse nie wieder durchkommt. So wird der Loop über Zeit besser.
