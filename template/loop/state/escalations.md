# Eskalationen

Hier landen Tasks, die `maxAttemptsPerTask` Fehlversuche erreicht haben oder zu
denen der Worker einen Blocker gemeldet hat (`**Blocker:**` im Task-Block).
**Das ist deine Inbox als Entwickler** — alles andere hat der Loop selbst erledigt.

Pro Eintrag: Zeitstempel, Quelle des letzten Fehlschlags, Commit-Bereich der nicht
verifizierten Reste und der Task-Block (Kopie inkl. Feedback-Historie).

Zum Wiederaufnehmen: Task in `loop/tasks/todo.md` nachschärfen und ihren Status auf
`open` setzen — der Runner startet sie mit neuem Versuchsbudget.

---
