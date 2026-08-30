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
