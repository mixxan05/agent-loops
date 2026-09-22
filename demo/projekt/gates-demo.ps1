# Demo-Gates: reine Datei-Checks, keine Runtime nötig.
# Regel 1: app/config.txt muss existieren.
# Regel 2: Kein Config-Key darf mit einem Großbuchstaben beginnen.
$cfgDatei = Join-Path (Join-Path $PSScriptRoot "..") "app\config.txt"
if (-not [System.IO.File]::Exists($cfgDatei)) {
    Write-Output "GATE ROT: app/config.txt fehlt."
    exit 1
}
$zeilen = [System.IO.File]::ReadAllLines($cfgDatei)
foreach ($z in $zeilen) {
    if ($z -cmatch '^[A-ZÄÖÜ][^=]*=') {
        Write-Output "GATE ROT: Config-Key beginnt mit Großbuchstaben: '$z' — Konvention dieses Projekts: Keys werden kleingeschrieben."
        exit 1
    }
}
Write-Output "Gates grün: app/config.txt vorhanden, alle Keys kleingeschrieben."
exit 0
