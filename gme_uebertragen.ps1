# gme_uebertragen.ps1 – GME-Dateien auf den Tiptoi-Stift übertragen (Windows)
# Windows-Fassung von gme_uebertragen.sh. Unterschied: Vor dem Überschreiben einer
# Datei auf dem Stift werden beide Varianten verglichen und es wird nachgefragt.
[CmdletBinding()]
param(
    [Alias('k')][switch]$KeinUnmount,   # Stift nach der Übertragung NICHT auswerfen
    [Alias('p')][switch]$PruefeStift,   # nur Stift prüfen (Namen, PID-Konflikte, Sprache)
    [Alias('n')][switch]$DryRun,        # nichts ändern, nur anzeigen
    [string]$Quelle,                    # Ordner mit den neuen GME-Dateien
    [string]$Stift,                     # Laufwerk/Ordner des Stifts (sonst automatisch)
    [string]$Tttool                     # Pfad zu tttool.exe (sonst automatisch)
)

$ErrorActionPreference = 'Stop'
$SharedPids = @(53)   # dürfen mehrfach auf dem Stift vorkommen
$Projekt = 'tiptoi_translate', 'tiptoi_translate_local' | ForEach-Object { Join-Path (Split-Path $PSScriptRoot -Parent) $_ } |
    Sort-Object { -not (Test-Path -LiteralPath $_) } | Select-Object -First 1   # Nachbarordner, der vorhanden ist

# ── Werkzeuge und Ordner ────────────────────────────────────────────────────
if (-not $Tttool) {
    $Tttool = Join-Path $Projekt 'tools\tttool\tttool-1.11\tttool.exe'
    if (-not (Test-Path -LiteralPath $Tttool)) {
        $cmd = Get-Command tttool -ErrorAction SilentlyContinue
        if ($cmd) { $Tttool = $cmd.Source }
    }
}
if (-not (Test-Path -LiteralPath $Tttool)) { Write-Host "FEHLER: tttool nicht gefunden (-Tttool angeben)." -ForegroundColor Red; exit 1 }

if (-not $Quelle) {
    $Quelle = Join-Path $Projekt 'fertig_fuer_stift'
    if (-not (Test-Path -LiteralPath $Quelle)) { $Quelle = $PSScriptRoot }
}
$Quelle = (Resolve-Path -LiteralPath $Quelle).Path

# ── Hilfsfunktionen ─────────────────────────────────────────────────────────
function Invoke-Tttool([string[]]$Argumente) {
    $ErrorActionPreference = 'Continue'
    $aus = & $Tttool @Argumente 2>$null
    [pscustomobject]@{ Ok = ($LASTEXITCODE -eq 0); Zeilen = @($aus) }
}

$InfoCache = @{}
function Get-GmeInfo([string]$Pfad) {
    $f = Get-Item -LiteralPath $Pfad -Force
    $key = "$($f.FullName)|$($f.Length)|$($f.LastWriteTimeUtc.Ticks)"
    if (-not $InfoCache.ContainsKey($key)) {
        $h = @{}
        foreach ($z in (Invoke-Tttool @('info', $f.FullName)).Zeilen) {
            if ($z -match '^([^:]+):\s*(.*)$') { $h[$Matches[1]] = $Matches[2].Trim() }
        }
        $InfoCache[$key] = $h
    }
    $InfoCache[$key]
}

# PID aus dem Namen (_pid_033), sonst per tttool; $null wenn nicht lesbar
function Get-ProduktId([string]$Pfad) {
    if ((Split-Path $Pfad -Leaf) -match '_pid_(\d+)\.(gme|gmex)$') { return [int]$Matches[1] }
    $id = (Get-GmeInfo $Pfad)['Product ID']
    if ($id -match '^\d+$') { return [int]$id }
    $null
}

function Get-NameMitPid([string]$Name, [int]$Id) {
    $stamm = [IO.Path]::GetFileNameWithoutExtension($Name) -replace '_pid_\d+$', ''
    '{0}_pid_{1:000}{2}' -f $stamm, $Id, [IO.Path]::GetExtension($Name)
}

function Get-Version([string]$Name) {
    if ($Name -match '.*_v(\d+)[._]') { return [int]$Matches[1] }
    0
}

function Get-Sprache([string]$Pfad) { "$((Get-GmeInfo $Pfad)['Language'])" -replace '[^A-Za-z]', '' }

function Get-StiftDateien { @(Get-ChildItem -LiteralPath $Stift -File -Force | Where-Object { $_.Extension -in '.gme', '.gmex' } | Sort-Object Name) }

function Get-Frei {
    $lw = [IO.Path]::GetPathRoot((Resolve-Path -LiteralPath $Stift).Path)
    ([IO.DriveInfo]::new($lw)).AvailableFreeSpace
}

function Get-Merkmale([IO.FileInfo]$Datei) {
    $i = Get-GmeInfo $Datei.FullName
    $v = Get-Version $Datei.Name
    [ordered]@{
        'Dateiname'     = $Datei.Name
        'Größe'         = '{0:N1} MB' -f ($Datei.Length / 1MB)
        'Geändert'      = $Datei.LastWriteTime.ToString('dd.MM.yyyy HH:mm')
        'Version (_v)'  = $(if ($v) { "v$v" } else { '-' })
        'Produkt-ID'    = "$($i['Product ID'])"
        'Sprache'       = $(if ($i['Language']) { $i['Language'] } else { '(leer)' })
        'GME-Datum'     = "$($i['Date'])"
        'GME-Kommentar' = "$($i['Comment'])"
        'Tonspuren'     = "$($i['Audio table entries'])"
    }
}

# Vergleich Stift <-> neu; gibt $true zurück, wenn beide Dateien inhaltlich gleich sind
function Show-Vergleich([IO.FileInfo]$Alt, [IO.FileInfo]$Neu, [string]$Links = 'AUF DEM STIFT', [string]$Rechts = 'NEU') {
    $a = Get-Merkmale $Alt
    $n = Get-Merkmale $Neu
    $gleich = ($Alt.Length -eq $Neu.Length) -and
              ((Get-FileHash -LiteralPath $Alt.FullName).Hash -eq (Get-FileHash -LiteralPath $Neu.FullName).Hash)
    Write-Host ''
    Write-Host ('   {0,-14} {1,-44} {2}' -f '', $Links, $Rechts)
    foreach ($k in $a.Keys) {
        $mark = if ($a[$k] -ne $n[$k]) { '*' } else { ' ' }
        $wert = "$($a[$k])"; if ($wert.Length -gt 44) { $wert = $wert.Substring(0, 41) + '...' }
        Write-Host ('  {0}{1,-14} {2,-44} {3}' -f $mark, $k, $wert, $n[$k])
    }
    Write-Host ('   {0,-14} {1}' -f 'Inhalt', $(if ($gleich) { 'identisch' } else { 'VERSCHIEDEN' }))
    $va = Get-Version $Alt.Name; $vn = Get-Version $Neu.Name
    if ($va -and $vn -and $va -gt $vn) { Write-Host "   ACHTUNG: $Links hat die neuere Version v$va (${Rechts}: v$vn)." -ForegroundColor Yellow }
    Write-Host ''
    $gleich
}

function Confirm-Ja([string]$Frage) { (Read-Host "$Frage [j/N]") -match '^\s*(j|ja|y)\s*$' }

# Alle Dateien auf dem Stift auf das Format _pid_XXX bringen (überschreibt nie)
function Rename-Stiftdateien {
    foreach ($f in Get-StiftDateien) {
        if ($f.Name -match '_pid_\d{3}\.(gme|gmex)$') { continue }
        $id = Get-ProduktId $f.FullName
        if ($null -eq $id) { Write-Host "  WARNUNG: PID nicht lesbar, übersprungen: $($f.Name)"; continue }
        $neu = Get-NameMitPid $f.Name $id
        if (Test-Path -LiteralPath (Join-Path $Stift $neu)) { Write-Host "  WARNUNG: $neu gibt es schon, nicht umbenannt: $($f.Name)"; continue }
        if ($DryRun) { Write-Host "  [DRY RUN] Würde umbenennen: $($f.Name) → $neu"; continue }
        Rename-Item -LiteralPath $f.FullName -NewName $neu
        Write-Host "  Umbenannt: $($f.Name) → $neu"
    }
}

function Set-ConfWert([string]$Schluessel, [string]$Wert) {
    if ($DryRun) { Write-Host "[DRY RUN] Würde in pen.conf setzen: $Schluessel=$Wert"; return }
    $zeilen = @([IO.File]::ReadAllLines($PenConf) | Where-Object { $_ -notmatch "^$Schluessel=" })
    $zeilen += "$Schluessel=$Wert"
    # LF ohne BOM, damit auch das Linux-Skript die Datei lesen kann
    [IO.File]::WriteAllText($PenConf, (($zeilen -join "`n") + "`n"))
}

# ── 1. Stift finden ─────────────────────────────────────────────────────────
if (-not $Stift) {
    $vol = Get-Volume | Where-Object { $_.DriveLetter -and $_.FileSystemLabel -eq 'tiptoi' } | Select-Object -First 1
    if (-not $vol) {
        $vol = Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Removable' -and (Test-Path "$($_.DriveLetter):\.tiptoi.log") } | Select-Object -First 1
    }
    if (-not $vol) { Write-Host 'Kein Tiptoi-Gerät gefunden. Bitte Stift einschalten und verbinden.'; exit 1 }
    $Stift = "$($vol.DriveLetter):\"
}
$Stift = (Resolve-Path -LiteralPath $Stift).Path
Write-Host "Stift:  $Stift"
Write-Host "Quelle: $Quelle"
if ($DryRun) { Write-Host 'DRY RUN – es wird nichts geändert.' -ForegroundColor Yellow }

$LogFile = Join-Path $Stift '.tiptoi.log'
$LogSerial = ''; $LogLang = ''
if (Test-Path -LiteralPath $LogFile) {
    $bytes = [IO.File]::ReadAllBytes($LogFile)
    $feld = { param($ab) if ($bytes.Length -le $ab) { return '' }
        $ende = [Math]::Min($ab + 16, $bytes.Length) - 1
        # Feld endet am ersten Füllbyte (00 oder FF); Latin1, weil ASCII aus FF ein ? macht
        [Text.Encoding]::GetEncoding(28591).GetString([byte[]]$bytes[$ab..$ende]) -replace '(?s)[^\x20-\x7E].*$', '' }
    $LogSerial = & $feld 0
    $LogLang = & $feld 32
}

# ── 2. pen.conf lesen oder anlegen ──────────────────────────────────────────
$PenConf = Join-Path $Stift 'pen.conf'
$Conf = @{}
if (Test-Path -LiteralPath $PenConf) {
    foreach ($z in [IO.File]::ReadAllLines($PenConf)) {
        if ($z -match '^\s*([A-Z_]+)=(.*)$') { $Conf[$Matches[1]] = $Matches[2].Trim().Trim('"', "'") }
    }
} else {
    if ($DryRun) { Write-Host 'pen.conf fehlt – im Dry-Run wird keine angelegt.'; exit 1 }
    if (-not (Confirm-Ja 'pen.conf nicht gefunden. Jetzt anlegen?')) { Write-Host 'Abbruch.'; exit 1 }
    $Conf.PEN_ID = Read-Host 'PEN_ID (z.B. 03)'
    $e = Read-Host "PEN_SERIAL [$LogSerial]"; $Conf.PEN_SERIAL = if ($e) { $e } else { $LogSerial }
    $e = Read-Host "PEN_LANG (z.B. GERMAN, FRENCH) [$LogLang]"; $Conf.PEN_LANG = if ($e) { $e } else { $LogLang }
    $Conf.PEN_VARIANT = Read-Host 'PEN_VARIANT (z.B. CH, FR)'
    $e = Read-Host 'FORCE_LANGUAGE (true/false – erzwingt GME-Sprache = Stift-Sprache)'
    $Conf.FORCE_LANGUAGE = if ($e -match '^(true|ja|j|1)$') { 'true' } else { 'false' }
}
foreach ($k in 'PEN_ID', 'PEN_SERIAL', 'PEN_LANG', 'PEN_VARIANT') {
    if (-not $Conf[$k]) { Write-Host "FEHLER: pen.conf unvollständig ($k fehlt)" -ForegroundColor Red; exit 1 }
}
# Diese Werte landen in Ordnernamen
if ("$($Conf.PEN_ID)$($Conf.PEN_VARIANT)" -notmatch '^[A-Za-z0-9-]+$') { Write-Host 'FEHLER: PEN_ID/PEN_VARIANT: nur Buchstaben, Ziffern, Bindestrich.' -ForegroundColor Red; exit 1 }
if (-not (Test-Path -LiteralPath $PenConf)) {
    $text = ('PEN_ID', 'PEN_SERIAL', 'PEN_LANG', 'PEN_VARIANT', 'FORCE_LANGUAGE' | ForEach-Object { "$_=$($Conf[$_])" }) -join "`n"
    [IO.File]::WriteAllText($PenConf, "$text`n")
    Write-Host "pen.conf angelegt: $PenConf"
}
if ($Conf.FORCE_LANGUAGE -notin 'true', 'false') {
    $Conf.FORCE_LANGUAGE = if (Confirm-Ja 'FORCE_LANGUAGE fehlt oder ist ungültig. Aktivieren?') { 'true' } else { 'false' }
    Set-ConfWert 'FORCE_LANGUAGE' $Conf.FORCE_LANGUAGE
}
$Force = $Conf.FORCE_LANGUAGE -eq 'true'
Write-Host "pen.conf: PEN_ID=$($Conf.PEN_ID)  PEN_SERIAL=$($Conf.PEN_SERIAL)  PEN_LANG=$($Conf.PEN_LANG)  PEN_VARIANT=$($Conf.PEN_VARIANT)  FORCE_LANGUAGE=$($Conf.FORCE_LANGUAGE)"

# ── 3. .tiptoi.log prüfen ───────────────────────────────────────────────────
if (-not (Test-Path -LiteralPath $LogFile)) { Write-Host 'FEHLER: .tiptoi.log nicht gefunden.' -ForegroundColor Red; exit 1 }
if ($LogSerial -ne $Conf.PEN_SERIAL) { Write-Host "FEHLER: Seriennummer stimmt nicht (pen.conf: $($Conf.PEN_SERIAL) / Stift: $LogSerial)" -ForegroundColor Red; exit 1 }
if ($LogLang -ne $Conf.PEN_LANG) { Write-Host "FEHLER: Sprache stimmt nicht (pen.conf: $($Conf.PEN_LANG) / Stift: $LogLang)" -ForegroundColor Red; exit 1 }
Write-Host "Stift verifiziert: Seriennummer und Sprache OK.`n"

# ── -PruefeStift: kein Transfer, kein Auswerfen ─────────────────────────────
if ($PruefeStift) {
    Write-Host 'Phase 1: Dateinamen (_pid_XXX) ...'
    Rename-Stiftdateien

    Write-Host "`nPhase 2: PID-Konflikte ..."
    $gruppen = @(Get-StiftDateien |
        ForEach-Object { [pscustomobject]@{ Id = (Get-ProduktId $_.FullName); Datei = $_ } } |
        Where-Object { $null -ne $_.Id -and $_.Id -notin $SharedPids } |
        Group-Object Id | Where-Object Count -gt 1)
    if (-not $gruppen) { Write-Host '  Keine Konflikte gefunden.' }
    foreach ($g in $gruppen) {
        $dateien = @($g.Group.Datei)
        Write-Host "`n  KONFLIKT PID $($g.Name):"
        for ($i = 1; $i -lt $dateien.Count; $i++) { $null = Show-Vergleich $dateien[0] $dateien[$i] 'DATEI 1' "DATEI $($i + 1)" }
        for ($i = 0; $i -lt $dateien.Count; $i++) { Write-Host "    [$($i + 1)] $($dateien[$i].Name)" }
        Write-Host '    [0] Keine – Konflikt behalten'
        if ($DryRun) { continue }
        do { $w = Read-Host "  Löschen [1-$($dateien.Count)/0]" } until ($w -match '^\d+$' -and [int]$w -le $dateien.Count)
        if ([int]$w -gt 0) {
            Remove-Item -LiteralPath $dateien[[int]$w - 1].FullName -Force
            Write-Host "  Gelöscht: $($dateien[[int]$w - 1].Name)"
        }
    }

    if ($Force) {
        Write-Host "`nPhase 3: Sprachprüfung ..."
        if ($Conf.LANG_CHECK -ne 'ok' -or (Confirm-Ja '  Laut pen.conf schon geprüft. Trotzdem prüfen?')) {
            $fehler = 0
            foreach ($f in Get-StiftDateien) {
                if (Get-Sprache $f.FullName) { continue }
                if ($DryRun) { Write-Host "  [DRY RUN] Würde Sprache setzen: $($f.Name)"; continue }
                if ((Invoke-Tttool @('set-language', $Conf.PEN_LANG, $f.FullName)).Ok) { Write-Host "  $($f.Name): Sprache auf $($Conf.PEN_LANG) gesetzt" }
                else { Write-Host "  $($f.Name): Sprache nicht setzbar" -ForegroundColor Red; $fehler++ }
            }
            Set-ConfWert 'LANG_CHECK' $(if ($fehler) { 'pending' } else { 'ok' })
            Set-ConfWert 'LANG_ERRORS' "$fehler"
        }
    } else { Write-Host "`nPhase 3: übersprungen (FORCE_LANGUAGE=false)." }
    Write-Host "`nStift-Prüfung abgeschlossen."
    exit 0
}

# ── 4. Namen auf dem Stift ──────────────────────────────────────────────────
Write-Host 'Prüfe PID-Benennung auf Stift ...'
Rename-Stiftdateien

# ── 5. Kandidaten und Zielordner ────────────────────────────────────────────
$variante = $Conf.PEN_VARIANT.ToLower()
# ch: auch vo (Vogtländisch), by (Bayrisch), nd (Plattdeutsch)
$varianten = if ($variante -eq 'ch') { 'ch', 'vo', 'by', 'nd' } else { , $variante }
$muster = "_($($varianten -join '|'))(_|\.)"
$kandidaten = @(Get-ChildItem -LiteralPath $Quelle -File | Where-Object { $_.Extension -eq '.gme' -and $_.Name -match $muster } | Sort-Object Name)

$ziel = Get-ChildItem -LiteralPath $Quelle -Directory -Filter "uebertragen_$($Conf.PEN_ID)_*" | Select-Object -First 1
$ziel = if ($ziel) { $ziel.FullName } else { Join-Path $Quelle "uebertragen_$($Conf.PEN_ID)_$($Conf.PEN_VARIANT)" }

Write-Host "`n$($kandidaten.Count) Datei(en) für Variante $($Conf.PEN_VARIANT) gefunden."

$uebertragen = @(); $warnungen = @()
foreach ($datei in $kandidaten) {
    Write-Host "`n── $($datei.Name)"
    try {
        # Sprache
        if ($Force) {
            $sprache = Get-Sprache $datei.FullName
            if (-not $sprache) {
                if ($DryRun) { Write-Host "   [DRY RUN] Würde Sprache $($Conf.PEN_LANG) setzen." }
                elseif (-not (Invoke-Tttool @('set-language', $Conf.PEN_LANG, $datei.FullName)).Ok) {
                    $warnungen += "$($datei.Name): Sprache fehlt und konnte nicht gesetzt werden"; continue
                } else { Write-Host "   Sprache gesetzt auf: $($Conf.PEN_LANG)"; $datei.Refresh() }
            } elseif (-not $sprache.StartsWith($Conf.PEN_LANG, 'OrdinalIgnoreCase')) {   # hinter der Sprache stehen oft Restbytes (GERMANQ)
                Write-Host "   ÜBERSPRUNGEN: Sprache $sprache passt nicht zum Stift ($($Conf.PEN_LANG))" -ForegroundColor Red
                $warnungen += "$($datei.Name): falsche Sprache ($sprache)"; continue
            }
        }

        $id = Get-ProduktId $datei.FullName
        if ($null -eq $id) { $warnungen += "$($datei.Name): PID nicht lesbar"; continue }
        $name = Get-NameMitPid $datei.Name $id
        $dest = Join-Path $Stift $name
        Write-Host "   PID: $id"

        # Was würde ersetzt? Gleiche PID oder gleicher Name
        $alte = @(Get-StiftDateien | Where-Object {
            $_.Name -eq $name -or ($id -notin $SharedPids -and (Get-ProduktId $_.FullName) -eq $id) })

        $gleich = $false
        if ($alte) {
            $quelleNeu = Get-Item -LiteralPath $datei.FullName
            $ergebnis = @(foreach ($a in $alte) { Show-Vergleich $a $quelleNeu })
            $gleich = $alte.Count -eq 1 -and $ergebnis[0]
            if ($gleich) { Write-Host '   Schon identisch auf dem Stift, nichts zu kopieren.' }
            elseif ($DryRun) { Write-Host '   [DRY RUN] Würde hier nachfragen.'; continue }
            elseif (-not (Confirm-Ja "   Auf dem Stift ersetzen ($($alte.Name -join ', '))?")) {
                Write-Host '   Übersprungen, Stift bleibt wie er ist.'
                $warnungen += "$($datei.Name): nicht ersetzt (deine Wahl)"; continue
            }
        }

        if ($DryRun) { if (-not $gleich) { Write-Host "   [DRY RUN] Würde übertragen: $name" }; continue }

        if (-not $gleich) {
            $frei = Get-Frei
            $belegtAlt = ($alte | Measure-Object Length -Sum).Sum
            if ($frei + $belegtAlt -lt $datei.Length) { $warnungen += "$($datei.Name): zu wenig Platz auf dem Stift"; continue }
            $temp = "$dest.neu"
            # Reicht der Platz, bleibt die alte Datei bis zur geprüften Kopie erhalten
            if ($frei -lt $datei.Length) { $alte | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }; $alte = @() }
            Copy-Item -LiteralPath $datei.FullName -Destination $temp -Force
            if ((Get-FileHash -LiteralPath $temp).Hash -ne (Get-FileHash -LiteralPath $datei.FullName).Hash) {
                Remove-Item -LiteralPath $temp -Force
                $warnungen += "$($datei.Name): Kopie fehlerhaft"; continue
            }
            foreach ($a in $alte) { Remove-Item -LiteralPath $a.FullName -Force; Write-Host "   Ersetzt: $($a.Name)" }
            Move-Item -LiteralPath $temp -Destination $dest
            Write-Host "   Übertragen auf Stift als $name"
            $uebertragen += $name
        }

        # Erledigte Quelldatei wegräumen – auch hier nichts ungefragt überschreiben
        $null = New-Item -ItemType Directory -Force $ziel
        $ablage = Join-Path $ziel $name
        if (Test-Path -LiteralPath $ablage) {
            $gleichePC = (Get-FileHash -LiteralPath $ablage).Hash -eq (Get-FileHash -LiteralPath $datei.FullName).Hash
            if (-not $gleichePC) {
                $null = Show-Vergleich (Get-Item -LiteralPath $ablage) (Get-Item -LiteralPath $datei.FullName) 'ABGELEGT AM PC' 'NEU'
                if (-not (Confirm-Ja '   Abgelegte Datei auf dem PC überschreiben?')) { continue }
            }
        }
        Move-Item -LiteralPath $datei.FullName -Destination $ablage -Force
        Write-Host "   Verschoben nach: $(Split-Path $ziel -Leaf)\"
    } catch {
        Write-Host "   FEHLER: $($_.Exception.Message)" -ForegroundColor Red
        $warnungen += "$($datei.Name): $($_.Exception.Message)"
    }
}

Write-Host "`n════════════════════════════════════════════════════════"
Write-Host "Übertragen: $($uebertragen.Count) Datei(en)"
$uebertragen | ForEach-Object { Write-Host "  OK  $_" }
if ($warnungen) { Write-Host "`nWarnungen:"; $warnungen | ForEach-Object { Write-Host "  !!  $_" } }

# ── Auswerfen ───────────────────────────────────────────────────────────────
Write-Host ''
if ($KeinUnmount -or $DryRun -or $Stift -ne [IO.Path]::GetPathRoot($Stift)) {
    Write-Host 'Stift bleibt eingehängt.'
} else {
    $lw = $Stift.TrimEnd('\')
    (New-Object -ComObject Shell.Application).Namespace(17).ParseName($lw).InvokeVerb('Eject')
    Start-Sleep -Seconds 3
    if (Test-Path "$lw\") { Write-Host 'HINWEIS: Bitte den Stift von Hand sicher entfernen.' }
    else { Write-Host "Stift sicher ausgeworfen ($lw)." }
}
