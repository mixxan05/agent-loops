<!-- =====================================================================
  Agent Loop — Backlog

  FORMAT (strikt, wird maschinell geparst):

  ## T-001: Kurztitel [status: open] [critical: no]
  **Ziel:** Was erreicht werden soll — eine klare, testbare Aussage.
  **Akzeptanz:**
  - [ ] prüfbares Kriterium 1
  - [ ] prüfbares Kriterium 2
  **Scope:** Welche Dateien/Verzeichnisse angefasst werden dürfen.

  REGELN:
  - Statuswerte: open | in-progress | done | escalated
  - Der Loop arbeitet Tasks von oben nach unten ab (oberste offene zuerst).
  - IDs fortlaufend (T-001, T-002, …), niemals wiederverwenden.
  - Nur der Runner pflegt Versuchszähler und Eskalationen — nie von Hand
    in loop/state/ schreiben.
  - Feedback-Blöcke (**Feedback Versuch N …**) fügt der Runner ein; beim
    nächsten Versuch liest der Worker sie automatisch.
  - Je präziser Ziel/Akzeptanz/Scope, desto besser das Ergebnis. Ambiguität
    ist die häufigste Ursache für schlechten Agenten-Output.
===================================================================== -->

## T-000: Beispieltask — Format-Referenz [status: done] [critical: no]
**Ziel:** Dieses Beispiel zeigt das Pflichtformat. Es wird nie ausgeführt (status: done).
**Akzeptanz:**
- [x] Kopfzeile enthält ID, Titel, status und critical in exakt dieser Form
- [x] Ziel, Akzeptanz und Scope sind ausgefüllt
**Scope:** keiner — reines Formatbeispiel, kann gelöscht werden
