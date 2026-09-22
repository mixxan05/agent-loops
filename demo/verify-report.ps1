<#
  Prüft den erzeugten Report gegen die Kriterien aus Spec §9.
  Aufruf:  .\demo\verify-report.ps1 -ProjectDir .\demo-run [-NachVollemLauf]
  Exit 0 = alles bestanden, Exit 1 = mindestens eine Prüfung fehlgeschlagen.

  -NachVollemLauf schaltet die Prüfungen zu, die erst nach einem vollständigen
  Demo-Lauf gelten (Endzustände der Tasks, Posteingang). Nach reinem
  setup-demo.ps1 müssten sie zwangsläufig fehlschlagen — da hat noch keine Task
  einen Endzustand und es gibt keine Eskalation.

  Geprüft wird auf zwei Ebenen: die eingebetteten Daten (immer) und die im
  Browser gerenderte Seite (headless Edge oder Chrome, falls vorhanden — Edge
  liegt jedem Windows 10/11 bei). Fehlt jeder Browser, wird die zweite Ebene
  übersprungen und das im Ergebnis ausdrücklich genannt.
#>
param(
    [Parameter(Mandatory=$true)][string]$ProjectDir,
    [switch]$NachVollemLauf
)

$ErrorActionPreference = "Stop"
$fehler = 0
$uebersprungen = 0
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

function Find-Browser {
    $kandidaten = @(
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
        "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
    )
    foreach ($k in $kandidaten) { if ($k -and (Test-Path $k)) { return $k } }
    return $null
}

# Rendert die Seite headless und liefert das DOM nach Ausführung des Skripts.
# Eigenes, temporäres Profil: kollidiert nicht mit einem offenen Browser des
# Nutzers und hinterlässt nichts.
function Get-GerendertesDom([string]$Browser, [string]$Datei) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("agent-loop-dom-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory $tmp | Out-Null
    try {
        $aus = Join-Path $tmp "dom.html"
        $url = ([Uri](Resolve-Path $Datei).Path).AbsoluteUri
        Start-Process -FilePath $Browser -Wait -WindowStyle Hidden `
            -RedirectStandardOutput $aus -RedirectStandardError (Join-Path $tmp "fehler.txt") `
            -ArgumentList @("--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
                            "--user-data-dir=`"$(Join-Path $tmp 'profil')`"", "--dump-dom", "`"$url`"")
        if (-not (Test-Path $aus)) { return "" }
        return [IO.File]::ReadAllText($aus, [Text.UTF8Encoding]::new($false))
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Absolut auflösen: [IO.File] löst relative Pfade gegen das Startverzeichnis des
# Prozesses auf, nicht gegen die PowerShell-Location — nach einem "cd" in einer
# offenen Sitzung zeigten sie sonst ins Leere.
$ProjectDir = (Resolve-Path $ProjectDir).Path
$reportPfad = Join-Path $ProjectDir "loop\report.html"
Write-Output "Prüfe Report: $reportPfad"

Pruefe "Datei existiert" (Test-Path $reportPfad)
if (-not (Test-Path $reportPfad)) {
    Write-Output ""
    Write-Output "ERGEBNIS: $fehler Prüfung(en) fehlgeschlagen."
    exit 1
}

$inhalt = [System.IO.File]::ReadAllText($reportPfad, [System.Text.UTF8Encoding]::new($false))

Write-Output ""
Write-Output "Datenebene"
Pruefe "Platzhalter wurde ersetzt" (-not $inhalt.Contains("{{LOOP_DATA}}"))
Pruefe "Charset-Deklaration vorhanden" ($inhalt -match '<meta\s+charset="utf-8">')
# ReadAllBytes statt "Get-Content -Encoding Byte" — das gibt es in PowerShell 7 nicht mehr.
Pruefe "Kein BOM am Dateianfang" ((([System.IO.File]::ReadAllBytes($reportPfad) | Select-Object -First 3) -join ',') -ne '239,187,191')

# Eingebettetes JSON extrahieren und auf Gültigkeit prüfen
$treffer = [regex]::Match($inhalt, '<script type="application/json" id="loop-daten">(.*?)</script>', 'Singleline')
Pruefe "JSON ist eingebettet" $treffer.Success
$daten = $null
if ($treffer.Success) {
    # Kein rohes "<" im Datenblock — jedes muss als < maskiert sein, sonst
    # können "</script>" oder "<!--" den Block aufbrechen (Spec §7).
    Pruefe "Datenblock enthält kein rohes '<'" (-not $treffer.Groups[1].Value.Contains("<"))
    try { $daten = $treffer.Groups[1].Value | ConvertFrom-Json } catch { }
    Pruefe "JSON ist syntaktisch gültig" ($null -ne $daten)
    if ($null -ne $daten) {
        foreach ($feld in @("erzeugt","projekt","loopAn","laufAktiv","agent","verifier","maxVersuche",
                            "aktuelleTask","aktuellerVersuch","phase","iteration","maxIterationen",
                            "timeoutMinuten","versuche","remoteUrl","roh","commits","verdict",
                            "diffGekuerzt","diff","platzhalterGates")) {
            Pruefe "Pflichtfeld '$feld' vorhanden" ($null -ne $daten.PSObject.Properties[$feld])
        }
        Pruefe "roh.todo ist befüllt" (-not [string]::IsNullOrWhiteSpace($daten.roh.todo))
        # Eine falsch dekodierte Quelle zeigt sich als Ersatzzeichen U+FFFD.
        Pruefe "Keine Ersatzzeichen (U+FFFD) in den Daten" (-not $treffer.Groups[1].Value.Contains([string][char]0xFFFD))
    }
}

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
        Pruefe "Eskalationsprotokoll ist befüllt" (-not [string]::IsNullOrWhiteSpace($daten.roh.eskalationen))
        # Spec §9: Umlaute anhand einer bekannten Zeichenkette aus der Demo prüfen
        # (das Template selbst enthält "ü" — eine Suche danach bewiese nichts).
        Pruefe "Umlaute intakt (Demo-Titel 'Zugangsschlüssel' in roh.todo)" (([string]$daten.roh.todo).Contains("Zugangsschlüssel"))
        Pruefe "Lauf ist als beendet markiert (laufAktiv = false)" ($daten.laufAktiv -eq $false)
        Pruefe "Keine Task mehr als laufend markiert (aktuelleTask = null)" ($null -eq $daten.aktuelleTask)
    }
}

# ---------------------------------------------------------------- Browser
Write-Output ""
$browser = Find-Browser
if ($null -eq $browser) {
    Write-Output "Gerenderte Seite: ÜBERSPRUNGEN — weder Edge noch Chrome gefunden."
    $uebersprungen++
} else {
    Write-Output "Gerenderte Seite ($([IO.Path]::GetFileName($browser)) headless)"
    $dom = Get-GerendertesDom $browser $reportPfad
    Pruefe "Browser hat die Seite gerendert" ($dom.Length -gt 0)
    # Inhaltsprüfungen nur im gerenderten Seitenkörper: Das DOM enthält auch den
    # Quelltext der Skripte, und der nennt Texte wie "Lauf aktiv" wörtlich.
    $ende = $dom.IndexOf('<script type="application/json"')
    $anfang = $dom.IndexOf('<body')
    $sichtbar = if ($ende -gt $anfang -and $anfang -ge 0) { $dom.Substring($anfang, $ende - $anfang) } else { "" }
    Pruefe "Seitenkörper vor den Skriptblöcken gefunden" ($sichtbar.Length -gt 0)
    $zaehler = [regex]::Match($sichtbar, '(\d+) verifiziert · (\d+) offen · (\d+) eskaliert')
    Pruefe "Hauptskript lief (Zählwerk in der Statusleiste)" $zaehler.Success
    Pruefe "Tab-Titel trägt den Projektnamen" ($dom -match ('<title>[^<]*' + [regex]::Escape((Split-Path (Resolve-Path $ProjectDir).Path -Leaf)) + '[^<]*</title>'))
    # Agenten-Text darf nie als Markup ankommen: Die Seite erzeugt selbst weder
    # Bilder noch Frames, und genau drei Skriptblöcke (Notnagel, Daten, Hauptskript).
    Pruefe "Keine eingeschleusten Elemente (img/iframe/object/embed)" (-not ($dom -match '<(img|iframe|object|embed)\b'))
    Pruefe "Genau drei Skriptblöcke" ([regex]::Matches($dom, '<script\b').Count -eq 3)
    if ($NachVollemLauf -and $zaehler.Success) {
        Pruefe "Zählwerk nach Demo-Lauf: 2 verifiziert · 0 offen · 1 eskaliert (gelesen: '$($zaehler.Value)')" ($zaehler.Value -eq "2 verifiziert · 0 offen · 1 eskaliert")
        Pruefe "Posteingang-Block vorhanden und nennt 1 Eskalation" ($sichtbar -match '<div id="posteingang"><h2>⚠ Dein Posteingang — 1 eskaliert</h2>')
        Pruefe "Umlaute auch gerendert intakt ('Zugangsschlüssel' im Posteingang)" ($sichtbar.Contains("Zugangsschlüssel"))
        Pruefe "Eskalationskarte nennt den Commit-Bereich der unverifizierten Reste" ($sichtbar -match 'unverifizierte Commits <span class="kennung">[0-9a-f]{7,8}\.\.[0-9a-f]{7,8}</span>')
        $verifiziert = [regex]::Match($sichtbar, '<div id="verifiziert">(.*?)<div id="formular">', 'Singleline').Groups[1].Value
        Pruefe "Verifiziert-Bereich listet T-001 und T-002" ($verifiziert.Contains("T-001") -and $verifiziert.Contains("T-002"))
        Pruefe "Kein Lauf mehr als aktiv angezeigt" (-not ($sichtbar -match 'Lauf aktiv'))
    }
}

Write-Output ""
$zusatz = if ($uebersprungen -gt 0) { " ($uebersprungen Bereich übersprungen: kein Browser)" } else { "" }
if ($fehler -eq 0) {
    Write-Output "ERGEBNIS: alle Prüfungen bestanden.$zusatz"
    exit 0
} else {
    Write-Output "ERGEBNIS: $fehler Prüfung(en) fehlgeschlagen.$zusatz"
    exit 1
}
