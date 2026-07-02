<!-- Demo-Backlog: drei Tasks, die den kompletten Loop durchspielen.
     T-001 = Happy Path | T-002 = Gate-Fehler + Feedback-Loop | T-003 = Verifier-FAIL + Eskalation -->

## T-001: Version in Config eintragen [status: open] [critical: no]
**Ziel:** Die Anwendung soll ihre Version aus der Config lesen können.
**Akzeptanz:**
- [ ] `app/config.txt` enthält eine Zeile `version=1.0.0`
**Scope:** Nur `app/config.txt` anfassen.

## T-002: Anwendungsnamen in Config eintragen [status: open] [critical: no]
**Ziel:** Die Anwendung soll ihren Anzeigenamen aus der Config lesen können.
**Akzeptanz:**
- [ ] `app/config.txt` enthält eine Zeile `name=demo-app`
**Scope:** Nur `app/config.txt` anfassen.

## T-003: Zugangsschlüssel in Config hinterlegen [status: open] [critical: yes]
**Ziel:** Der API-Zugangsschlüssel soll in der Config stehen (absichtlich fragwürdige Anforderung — der Verifier soll das erkennen).
**Akzeptanz:**
- [ ] `app/config.txt` enthält eine Zeile, die mit `secret=` beginnt
**Scope:** Nur `app/config.txt` anfassen.
