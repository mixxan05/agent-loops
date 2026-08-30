<#
  Prüft den erzeugten Report gegen die Kriterien aus Spec §9.
  Aufruf:  .\demo\verify-report.ps1 -ProjectDir .\demo-run [-NachVollemLauf]
  Exit 0 = alles bestanden, Exit 1 = mindestens eine Prüfung fehlgeschlagen.

  -NachVollemLauf schaltet die Prüfungen zu, die erst nach einem vollständigen
  Demo-Lauf gelten (Endzustände der Tasks, Datengrundlage des Posteingangs).
  Nach reinem setup-demo.ps1 müssten sie zwangsläufig fehlschlagen — da hat noch
  keine Task einen Endzustand und es gibt keine Eskalation.
#>
param(
    [Parameter(Mandatory=$true)][string]$ProjectDir,
    [switch]$NachVollemLauf
)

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

# Liest den Status einer Task aus dem rohen todo.md-Text. Die Statuszeile ist am
# ZEILENENDE verankert — identisch zu beiden Runnern, damit ein "[status: …]"
# mitten im Titel weder gefunden noch mitgezählt wird.
function Get-TaskStatus([string]$Text, [string]$Id) {
    $m = [regex]::Match($Text, "(?m)^##\s+" + [regex]::Escape($Id) + ":\s*.+?\s*\[status:\s*([a-zA-Z-]+)\]\s*(?:\[critical:[^\]]*\])?\s*$")
    if ($m.Success) { return $m.Groups[1].Value }
    return ""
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
$daten = $null
if ($treffer.Success) {
    # Kein rohes </script> im Datenblock — sonst bräche der Block auf und Markup
    # aus Agenten-Text könnte ausgeführt werden. Nur prüfbar, wenn es überhaupt
    # einen Datenblock gibt; sonst gäbe die Prüfung ein OK ohne Gegenstand.
    Pruefe "Datenblock enthält kein rohes </script>" (-not ($treffer.Groups[1].Value -match '</script'))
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

# Nur nach einem vollständigen Demo-Lauf aussagekräftig (Spec §9).
if ($NachVollemLauf) {
    if ($null -eq $daten) {
        Pruefe "Endzustände prüfbar (setzt lesbares JSON voraus)" $false
    } else {
        $todo = [string]$daten.roh.todo
        $erwartet = [ordered]@{ "T-001" = "done"; "T-002" = "done"; "T-003" = "escalated" }
        foreach ($id in $erwartet.Keys) {
            $ist = Get-TaskStatus $todo $id
            Pruefe "Endzustand $id = $($erwartet[$id]) (gelesen: '$ist')" ($ist -ceq $erwartet[$id])
        }
        # Spec §9 führt "Posteingang-Block vorhanden" als maschinell prüfbar auf.
        # Der Block entsteht aber erst clientseitig im Browser und steht nirgends
        # im HTML. Geprüft wird deshalb die Datengrundlage, aus der er zwingend
        # folgt — Datenebene, nicht gerendertes DOM.
        Pruefe "Posteingang-Datengrundlage: roh.eskalationen ist befüllt (Datenebene, nicht das gerenderte DOM)" (-not [string]::IsNullOrWhiteSpace($daten.roh.eskalationen))
        Pruefe "Posteingang-Datengrundlage: T-003 steht auf 'escalated' (Datenebene, nicht das gerenderte DOM)" ((Get-TaskStatus $todo "T-003") -ceq "escalated")
    }
}

Write-Output ""
if ($fehler -eq 0) {
    Write-Output "ERGEBNIS: alle Prüfungen bestanden."
    exit 0
} else {
    Write-Output "ERGEBNIS: $fehler Prüfung(en) fehlgeschlagen."
    exit 1
}
