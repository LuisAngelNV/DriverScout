#Requires -Version 5.1
<#
.SYNOPSIS
    DriverScout - Analizador de drivers para Windows (modo consola).

.DESCRIPTION
    Fase 1: identifica el equipo, sus drivers, dispositivos con problemas,
    runtimes (VC++ / .NET) y consulta Windows Update para ver drivers pendientes.
    NO descarga ni instala nada.

.EXAMPLE
    .\DriverScout.ps1                       # Menú interactivo
    .\DriverScout.ps1 -Completo             # Análisis completo sin menú
    .\DriverScout.ps1 -Completo -WindowsUpdate -HP -Exportar
#>
[CmdletBinding()]
param(
    [switch]$Completo,
    [switch]$WindowsUpdate,
    [switch]$HP,
    [string]$Accion,      # usado al reabrir como admin para continuar donde se quedó
    [switch]$Exportar,
    [string]$Carpeta
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
Import-Module (Join-Path $PSScriptRoot 'DriverScout.Core.psm1') -Force -DisableNameChecking
Import-Module (Join-Path $PSScriptRoot 'DriverScout.Update.psm1') -Force -DisableNameChecking
$script:SelfPath = $PSCommandPath
$script:Root = Split-Path $PSScriptRoot -Parent

if (-not $Carpeta) { $Carpeta = Join-Path $PSScriptRoot '..\reportes' }
$script:Cache = @{}

# --------------------------------------------------------------------------- utilidades
function Get-Cached([string]$Key, [scriptblock]$Script) {
    if (-not $script:Cache.ContainsKey($Key)) { $script:Cache[$Key] = @(& $Script) }
    return $script:Cache[$Key]
}

function Write-Title([string]$Text) {
    Write-Host ''
    Write-Host ('=' * 78) -ForegroundColor DarkCyan
    Write-Host "  $Text" -ForegroundColor Cyan
    Write-Host ('=' * 78) -ForegroundColor DarkCyan
}

function Write-KV([string]$Key, $Value, [string]$Color = 'White') {
    Write-Host ('  {0,-22}' -f $Key) -NoNewline -ForegroundColor Gray
    Write-Host $Value -ForegroundColor $Color
}

function Limit([string]$s, [int]$n) {
    if (-not $s) { return '' }
    if ($s.Length -le $n) { return $s }
    return $s.Substring(0, $n - 1) + '…'
}

function Get-StateColor([string]$Estado) {
    switch ($Estado) {
        'Reciente' { 'Green' }
        'Revisar'  { 'Yellow' }
        'Antiguo'  { 'Red' }
        'Generico' { 'DarkGray' }
        default    { 'Gray' }
    }
}

function Write-DriverTable($rows) {
    Write-Host ('  {0,-44} {1,-14} {2,-16} {3,-10} {4,5}  {5}' -f 'Dispositivo', 'Clase', 'Version', 'Fecha', 'Años', 'Estado') -ForegroundColor DarkCyan
    Write-Host ('  ' + ('-' * 100)) -ForegroundColor DarkGray
    foreach ($r in $rows) {
        $line = '  {0,-44} {1,-14} {2,-16} {3,-10} {4,5}  {5}' -f (Limit $r.Dispositivo 44), (Limit $r.Clase 14), (Limit $r.Version 16), $r.Fecha, $r.Edad, $r.Estado
        Write-Host $line -ForegroundColor (Get-StateColor $r.Estado)
    }
}

# --------------------------------------------------------------------------- secciones
function Show-Resumen {
    $i = Get-Cached 'equipo' { Get-DSSystemInfo }
    $i = $i[0]
    Write-Title 'RESUMEN DEL EQUIPO'
    Write-KV 'Fabricante' $i.Fabricante
    Write-KV 'Modelo' $i.Modelo 'Cyan'
    Write-KV 'Número de serie' $i.NumeroSerie
    Write-KV 'SKU / Product No.' $i.SKU
    Write-KV 'ID de plataforma' $i.PlataformaId
    $biosColor = if ($i.BIOSEdad -ge 1.5) { 'Yellow' } else { 'Green' }
    Write-KV 'BIOS' ("{0}  ({1}, hace {2} años)" -f $i.BIOSVersion, $i.BIOSFecha, $i.BIOSEdad) $biosColor
    Write-KV 'Sistema' ("{0} {1} (build {2}) {3}" -f $i.SistemaOp, $i.VersionSO, $i.BuildSO, $i.Arquitectura)
    Write-KV 'CPU' $i.CPU
    Write-KV 'RAM' ("{0} GB" -f $i.RAM_GB)
    Write-KV 'GPU' $i.GPU
    Write-KV 'Ejecutando como admin' $(if ($i.EsAdmin) { 'Sí' } else { 'No (no es necesario para analizar)' })

    if ($i.EsHP) {
        Write-Host ''
        Write-Host '  Equipo HP detectado.' -ForegroundColor Cyan
        if ($i.HerramientasHP.Count -gt 0) {
            Write-KV 'Herramientas HP' ($i.HerramientasHP -join ', ')
        } else {
            Write-KV 'Herramientas HP' 'Ninguna instalada (HP Image Assistant se usará en la Fase 2)' 'Yellow'
        }
        if ($i.BIOSEdad -ge 1.5) {
            Write-Host '  > El BIOS tiene más de año y medio: conviene revisar en support.hp.com' -ForegroundColor Yellow
        }
    }
}

function Show-Red {
    $red = Get-Cached 'red' { Get-DSNetworkAdapters }
    Write-Title 'ADAPTADORES DE RED (físicos)'
    if ($red.Count -eq 0) { Write-Host '  No se detectaron adaptadores físicos. ¡Puede faltar el driver de red!' -ForegroundColor Red; return }
    foreach ($a in $red) {
        $color = if ($a.Estado -eq 'Up') { 'Green' } else { 'Gray' }
        Write-Host ("  [{0}] {1}" -f $a.Estado, $a.Nombre) -ForegroundColor $color
        Write-KV '   Hardware' $a.Descripcion
        Write-KV '   Driver' ("{0}  ({1}, hace {2} años) - {3}" -f $a.Version, $a.Fecha, $a.Edad, $a.Proveedor)
        if ($a.Estado -eq 'Up') { Write-KV '   Velocidad' $a.Velocidad }
    }
    Write-Host ''
    Write-Host '  Tip: guarda estos drivers para tu "kit de rescate" (Fase 2).' -ForegroundColor DarkGray
}

function Show-Problemas {
    $p = Get-Cached 'problemas' { Get-DSProblemDevices }
    Write-Title 'DISPOSITIVOS CON PROBLEMAS / SIN DRIVER'
    if ($p.Count -eq 0) { Write-Host '  Ninguno. Todos los dispositivos tienen driver y funcionan.' -ForegroundColor Green; return }
    foreach ($d in $p) {
        $color = if ($d.Codigo -eq 28) { 'Red' } elseif ($d.Codigo -eq 22 -or $d.Codigo -eq 45) { 'DarkGray' } else { 'Yellow' }
        Write-Host ("  [Código {0}] {1}" -f $d.Codigo, $d.Dispositivo) -ForegroundColor $color
        Write-KV '   Problema' $d.Problema $color
        if ($d.FabricanteHW) { Write-KV '   Fabricante (HW)' $d.FabricanteHW }
        Write-KV '   Hardware ID' $d.HardwareId 'DarkGray'
    }
    Write-Host ''
    Write-Host '  Tip: el Hardware ID se puede buscar en catalog.update.microsoft.com' -ForegroundColor DarkGray
}

function Show-DriversRevisar {
    $d = Get-Cached 'drivers' { Get-DSDrivers }
    Write-Title 'DRIVERS A REVISAR (por antigüedad)'
    $resumen = $d | Group-Object Estado | Sort-Object Name
    foreach ($g in $resumen) { Write-Host ("  {0,-10} {1,4}" -f $g.Name, $g.Count) -ForegroundColor (Get-StateColor $g.Name) }
    Write-Host '  (Reciente < 2 años · Revisar 2-4 años · Antiguo > 4 años · Generico = driver base de Windows)' -ForegroundColor DarkGray
    Write-Host ''
    $rows = $d | Where-Object { $_.Estado -in 'Antiguo', 'Revisar' } | Sort-Object Edad -Descending
    if (-not $rows) { Write-Host '  Nada que revisar. ¡Todo reciente!' -ForegroundColor Green; return }
    Write-DriverTable $rows
    Write-Host ''
    Write-Host '  Nota: "antiguo" no siempre significa que haya versión nueva; la opción 7' -ForegroundColor DarkGray
    Write-Host '  (Windows Update) y la Fase 2 (HP) confirman si realmente hay actualización.' -ForegroundColor DarkGray
}

function Show-DriversTodos {
    $d = Get-Cached 'drivers' { Get-DSDrivers }
    Write-Title ("INVENTARIO COMPLETO DE DRIVERS ({0})" -f $d.Count)
    foreach ($g in ($d | Group-Object Clase | Sort-Object Name)) {
        Write-Host ''
        Write-Host ("  ▸ {0} ({1})" -f $(if ($g.Name) { $g.Name } else { 'SIN CLASE' }), $g.Count) -ForegroundColor Cyan
        Write-DriverTable ($g.Group | Sort-Object Dispositivo)
    }
}

function Show-Runtimes {
    $r = Get-Cached 'runtimes' { Get-DSRuntimes }
    Write-Title 'RUNTIMES (Visual C++ / .NET)'
    foreach ($x in $r) {
        $color = if ($x.Estado -eq 'FALTANTE') { 'Red' } else { 'Green' }
        Write-Host ('  {0,-15} {1,-62} {2}' -f $x.Tipo, (Limit $x.Nombre 62), $x.Version) -ForegroundColor $color
    }
}

function Update-WUCache {
    if ($script:Cache.ContainsKey('wu')) { return $true }
    if (-not (Test-DSInternet)) { Write-Host '  Sin conexión a internet.' -ForegroundColor Red; return $false }
    Write-Host '  Consultando Windows Update... (puede tardar 1-3 minutos)' -ForegroundColor Yellow
    $drivers = Get-Cached 'drivers' { Get-DSDrivers }
    try {
        $script:Cache['wu'] = @(Find-DSWindowsUpdateDrivers -DriversInstalados $drivers)
        return $true
    } catch {
        Write-Host "  Error consultando Windows Update: $($_.Exception.Message)" -ForegroundColor Red
        return $false
    }
}

function Show-WindowsUpdate {
    Write-Title 'WINDOWS UPDATE - DRIVERS DISPONIBLES'
    if (-not (Update-WUCache)) { return }
    $wu = $script:Cache['wu']
    if ($wu.Count -eq 0) { Write-Host '  Windows Update no tiene drivers pendientes para este equipo.' -ForegroundColor Green; return }
    Write-Host ("  {0} driver(s) disponible(s):" -f $wu.Count) -ForegroundColor Yellow
    foreach ($u in $wu) {
        Write-Host ''
        Write-Host ("  • {0}" -f $u.Titulo) -ForegroundColor Yellow
        Write-KV '   Disponible' ("{0}  ({1} MB)" -f $u.FechaDisponible, $u.TamanoMB)
        if ($u.VersionInstalada) { Write-KV '   Instalado' ("{0}  ({1})" -f $u.VersionInstalada, $u.FechaInstalada) }
        Write-KV '   Hardware ID' $u.HardwareId 'DarkGray'
    }
}

function Invoke-Export {
    Write-Title 'EXPORTAR REPORTE'
    $an = [pscustomobject]@{
        Herramienta   = 'DriverScout'
        Version       = '0.2.0'
        FechaAnalisis = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Equipo        = (Get-Cached 'equipo' { Get-DSSystemInfo })[0]
        Red           = Get-Cached 'red' { Get-DSNetworkAdapters }
        Problemas     = Get-Cached 'problemas' { Get-DSProblemDevices }
        Drivers       = Get-Cached 'drivers' { Get-DSDrivers }
        Runtimes      = Get-Cached 'runtimes' { Get-DSRuntimes }
        WindowsUpdate = $script:Cache['wu']
        HP            = $script:Cache['hpcmp']
        HPBios        = $script:Cache['hpbios']
    }
    $files = Export-DSReport -Analisis $an -Carpeta $Carpeta
    foreach ($f in $files) { Write-Host "  ✔ $($f.FullName)" -ForegroundColor Green }
}

# =========================================================================== FASE 2
function Expand-Selection([string]$Text) {
    $sel = New-Object System.Collections.Generic.List[string]
    foreach ($part in ($Text -split '[,;\s]+' | Where-Object { $_ })) {
        if ($part -match '^(\d+)-(\d+)$') {
            foreach ($n in ([int]$Matches[1])..([int]$Matches[2])) { $sel.Add([string]$n) }
        } else { $sel.Add($part.ToUpper()) }
    }
    $sel | Select-Object -Unique
}

function Read-Selection {
    <# Muestra una lista numerada y devuelve los elementos elegidos #>
    param([object[]]$Items, [scriptblock]$Label, [string]$Prompt = '   Elige')
    for ($i = 0; $i -lt $Items.Count; $i++) {
        Write-Host ('   [{0}] ' -f ($i + 1)) -NoNewline -ForegroundColor Cyan
        Write-Host (& $Label $Items[$i])
    }
    Write-Host ''
    $r = Read-Host "$Prompt (ej: 1,3  ·  T = todos  ·  Enter = cancelar)"
    if (-not $r) { Write-Host '  Cancelado: no elegiste ninguna opción.' -ForegroundColor DarkGray; return @() }
    if ($r.Trim().ToUpper() -eq 'T') { return $Items }
    $out = @(foreach ($s in (Expand-Selection $r)) {
        $n = 0
        if ([int]::TryParse($s, [ref]$n) -and $n -ge 1 -and $n -le $Items.Count) { $Items[$n - 1] }
    })
    if ($out.Count -eq 0) { Write-Host "  '$r' no corresponde a ninguna opción de la lista." -ForegroundColor Red }
    $out
}

function Confirm-Action([string]$Pregunta) {
    $r = Read-Host "   $Pregunta (S/N)"
    return ($r -match '^[SsYy]')
}

function Request-Admin([string]$Opcion) {
    if (Test-DSAdmin) { return $true }
    Write-Host '  Esta opción necesita permisos de Administrador.' -ForegroundColor Yellow
    Write-Host "  Se abrirá una ventana NUEVA como administrador que continuará directo con la opción [$Opcion];" -ForegroundColor Yellow
    Write-Host '  esta ventana se cerrará.' -ForegroundColor Yellow
    if (Confirm-Action '¿Continuar?') {
        $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script:SelfPath`"")
        if ($Opcion) { $args += @('-Accion', $Opcion) }
        try { Start-Process powershell.exe -Verb RunAs -ArgumentList $args -ErrorAction Stop }
        catch { Write-Host '  No se concedieron permisos de administrador.' -ForegroundColor Red; return $false }
        exit
    }
    return $false
}

function Get-HPState {
    <# Descarga (o reutiliza) el catálogo HP y calcula la comparación #>
    $eq = (Get-Cached 'equipo' { Get-DSSystemInfo })[0]
    if (-not $eq.EsHP) { Write-Host '  Este equipo no es HP. (Soporte para otras marcas: próximamente)' -ForegroundColor Yellow; return $false }
    if (-not $script:Cache.ContainsKey('hpcat')) {
        if (-not (Test-DSInternet)) { Write-Host '  Sin conexión a internet.' -ForegroundColor Red; return $false }
        Write-Host "  Descargando catálogo oficial de HP para la plataforma $($eq.PlataformaId)..." -ForegroundColor Yellow
        $script:Cache['hpcat']  = Get-DSHPCatalog -PlataformaId $eq.PlataformaId
        $script:Cache['hpcmp']  = @(Compare-DSHPDrivers -Catalogo $script:Cache['hpcat'])
        $script:Cache['hpbios'] = Get-DSHPBiosStatus -Catalogo $script:Cache['hpcat']
        $script:Cache['hpupd']  = @(Get-DSHPUpdates -Catalogo $script:Cache['hpcat'] -Comparacion $script:Cache['hpcmp'] -Bios $script:Cache['hpbios'])
    }
    return $true
}

function Get-HPStateColor([string]$e) {
    switch ($e) { 'Actualizar' { 'Yellow' } 'AlDia' { 'Green' } 'MasNuevo' { 'Cyan' } default { 'Gray' } }
}

function Format-SoftPaq($u) {
    '{0,-9} {1}  v{2}  ({3}, {4} MB) [{5}]' -f $u.SoftPaq.Id, $u.SoftPaq.Nombre, $u.SoftPaq.Version, $u.SoftPaq.Fecha, $u.SoftPaq.TamanoMB, $u.Motivo
}

function Show-HP {
    Write-Title 'COMPARAR CON CATÁLOGO OFICIAL HP'
    if (-not (Get-HPState)) { return }
    $cat = $script:Cache['hpcat']; $cmp = $script:Cache['hpcmp']; $bios = $script:Cache['hpbios']; $upd = $script:Cache['hpupd']

    Write-KV 'Catálogo' ("Plataforma {0} · Windows {1}" -f $cat.PlataformaId, $cat.SO)
    Write-KV 'Modelos' $cat.Modelos 'DarkGray'
    Write-KV 'BIOS' ("instalada {0}  ·  HP publica {1} ({2})" -f $bios.Instalada, $bios.Disponible, $bios.FechaHP) (Get-HPStateColor $bios.Estado)
    Write-Host ''
    Write-Host ('  {0,-50} {1,-17} {2,-17} {3}' -f 'Dispositivo', 'Instalada', 'HP', 'Estado') -ForegroundColor DarkCyan
    Write-Host ('  ' + ('-' * 100)) -ForegroundColor DarkGray
    foreach ($c in ($cmp | Sort-Object @{ e = { if ($_.Estado -eq 'Actualizar') { 0 } else { 1 } } }, Dispositivo)) {
        Write-Host ('  {0,-50} {1,-17} {2,-17} {3}' -f (Limit $c.Dispositivo 50), (Limit $c.VersionInstalada 17), (Limit $c.VersionHP 17), $c.Estado) -ForegroundColor (Get-HPStateColor $c.Estado)
    }
    Write-Host ''
    if ($upd.Count -eq 0) { Write-Host '  ✔ Todo al día según HP.' -ForegroundColor Green; return }
    Write-Host ("  Actualizaciones recomendadas por HP: {0}" -f $upd.Count) -ForegroundColor Yellow
    foreach ($u in $upd) {
        Write-Host ('   • ' + (Format-SoftPaq $u)) -ForegroundColor Yellow
        foreach ($d in $u.Dispositivos) { Write-Host "       - $d" -ForegroundColor DarkGray }
    }
    Write-Host ''
    Write-Host '  Usa [D] para descargarlas o [I] para instalarlas.' -ForegroundColor DarkGray
}

function Invoke-HPDownload {
    Write-Title 'DESCARGAR ACTUALIZACIONES HP (verificadas)'
    if (-not (Get-HPState)) { return }
    $upd = $script:Cache['hpupd']
    if ($upd.Count -eq 0) { Write-Host '  ✔ No hay nada que descargar, todo al día.' -ForegroundColor Green; return }
    $sel = Read-Selection -Items $upd -Label { param($u) Format-SoftPaq $u } -Prompt '   ¿Cuáles descargo?'
    $dest = Join-Path $script:Root ("descargas\HP\{0}" -f $script:Cache['hpcat'].PlataformaId)
    foreach ($u in $sel) {
        Write-Host ("  ↓ {0} - {1} ({2} MB)..." -f $u.SoftPaq.Id, $u.SoftPaq.Nombre, $u.SoftPaq.TamanoMB) -ForegroundColor Cyan
        try {
            $t = Save-DSSoftPaq -SoftPaq $u.SoftPaq -Carpeta $dest
            Write-Host ("    ✔ SHA256 correcto · firma válida de '{0}'" -f $t.Firmante) -ForegroundColor Green
            Write-Host ("      {0}" -f $t.Archivo) -ForegroundColor DarkGray
        } catch { Write-Host "    ✖ $($_.Exception.Message)" -ForegroundColor Red }
    }
    if ($sel.Count -gt 0) { Write-Host "`n  Las notas de cada paquete (.html) quedaron junto al instalador." -ForegroundColor DarkGray }
}

function Invoke-HPInstall {
    Write-Title 'INSTALAR ACTUALIZACIONES HP'
    if (-not (Request-Admin 'I')) { return }
    if (-not (Get-HPState)) { return }
    $upd = @($script:Cache['hpupd'])
    $bios = $upd | Where-Object { $_.Motivo -eq 'BIOS' }
    $upd = @($upd | Where-Object { $_.Motivo -ne 'BIOS' })
    if ($bios) {
        Write-Host '  ⚠ Hay actualización de BIOS. Por seguridad NO se instala automáticamente:' -ForegroundColor Yellow
        Write-Host '    descárgala con [D], conecta el cargador y ejecútala manualmente' -ForegroundColor Yellow
        Write-Host '    (o instala la "HP Firmware Driver Update" desde Windows Update con [W]).' -ForegroundColor Yellow
        Write-Host ''
    }
    if ($upd.Count -eq 0) { Write-Host '  ✔ No hay drivers HP pendientes.' -ForegroundColor Green; return }
    $sel = Read-Selection -Items $upd -Label { param($u) Format-SoftPaq $u } -Prompt '   ¿Cuáles instalo?'
    if ($sel.Count -eq 0) { return }
    if (-not (Confirm-Action ("Se instalarán {0} paquete(s). ¿Continuar?" -f $sel.Count))) { return }

    Write-Host '  Creando punto de restauración...' -ForegroundColor DarkGray
    if (New-DSRestorePoint) { Write-Host '    ✔ Punto de restauración creado' -ForegroundColor Green }
    else { Write-Host '    (No se pudo crear: puede estar desactivado o ya se creó uno hoy)' -ForegroundColor DarkGray }

    $dest = Join-Path $script:Root ("descargas\HP\{0}" -f $script:Cache['hpcat'].PlataformaId)
    $reiniciar = $false
    foreach ($u in $sel) {
        Write-Host ("  ⚙ {0} - {1}..." -f $u.SoftPaq.Id, $u.SoftPaq.Nombre) -ForegroundColor Cyan
        try {
            $r = Install-DSSoftPaq -SoftPaq $u.SoftPaq -Carpeta $dest
            $color = if ($r.Codigo -in 0, 3010, 1641) { 'Green' } else { 'Yellow' }
            Write-Host "    → $($r.Resultado)" -ForegroundColor $color
            if ($r.Codigo -in 3010, 1641) { $reiniciar = $true }
        } catch { Write-Host "    ✖ $($_.Exception.Message)" -ForegroundColor Red }
    }
    $script:Cache.Remove('hpcat'); $script:Cache.Remove('drivers')   # forzar nueva comparación
    Write-Host ''
    if ($reiniciar) { Write-Host '  ⚠ Reinicia el equipo para terminar la instalación.' -ForegroundColor Yellow }
    else { Write-Host '  Recomendado: reinicia el equipo y vuelve a ejecutar [H] para confirmar.' -ForegroundColor DarkGray }
}

function Invoke-WUInstall {
    Write-Title 'INSTALAR DRIVERS DE WINDOWS UPDATE'
    if (-not (Request-Admin 'W')) { return }
    if (-not (Update-WUCache)) { return }
    $wu = @($script:Cache['wu'])
    if ($wu.Count -eq 0) { Write-Host '  ✔ Windows Update no tiene drivers pendientes.' -ForegroundColor Green; return }
    $sel = Read-Selection -Items $wu -Label { param($u) '{0}  ({1}, {2} MB)' -f $u.Titulo, $u.FechaDisponible, $u.TamanoMB } -Prompt '   ¿Cuáles instalo?'
    if ($sel.Count -eq 0) { return }
    if (-not (Confirm-Action ("Se descargarán e instalarán {0} driver(s). ¿Continuar?" -f $sel.Count))) { return }
    if (New-DSRestorePoint) { Write-Host '  ✔ Punto de restauración creado' -ForegroundColor Green }
    Write-Host '  Descargando e instalando desde Windows Update...' -ForegroundColor Yellow
    try {
        $res = Install-DSWindowsUpdateDrivers -UpdateIds @($sel | ForEach-Object { $_.UpdateId })
        foreach ($r in $res) {
            $color = if ($r.Resultado -like 'Instalado*') { 'Green' } else { 'Red' }
            Write-Host ("    {0} → {1}" -f $r.Titulo, $r.Resultado) -ForegroundColor $color
        }
        if ($res | Where-Object Reiniciar) { Write-Host '  ⚠ Reinicia el equipo para terminar.' -ForegroundColor Yellow }
    } catch { Write-Host "  ✖ $($_.Exception.Message)" -ForegroundColor Red }
    $script:Cache.Remove('wu')
}

function Show-VCRedist {
    Write-Title 'VISUAL C++ REDISTRIBUTABLE - ÚLTIMA VERSIÓN OFICIAL'
    if (-not (Test-DSInternet)) { Write-Host '  Sin conexión a internet.' -ForegroundColor Red; return }
    Write-Host '  Descargando los instaladores oficiales de Microsoft para comparar (~45 MB)...' -ForegroundColor Yellow
    $st = @(Get-DSVCRedistStatus -Carpeta (Join-Path $script:Root 'descargas\Microsoft'))
    foreach ($s in $st) {
        $color = switch ($s.Estado) { 'AlDia' { 'Green' } 'Actualizar' { 'Yellow' } default { 'Red' } }
        Write-Host ('  {0}  instalada {1,-16} última {2,-16} {3}' -f $s.Arquitectura, $s.Instalada, $s.Ultima, $s.Estado) -ForegroundColor $color
    }
    Write-Host '  ✔ Instaladores verificados (firma de Microsoft Corporation)' -ForegroundColor DarkGray
    $pend = @($st | Where-Object { $_.Estado -ne 'AlDia' })
    if ($pend.Count -eq 0) { return }
    if (-not (Confirm-Action '¿Instalar/actualizar ahora?')) { return }
    if (-not (Request-Admin 'V')) { return }
    foreach ($p in $pend) { Write-Host ("    {0}: {1}" -f $p.Arquitectura, (Install-DSVCRedist -Archivo $p.Archivo)) -ForegroundColor Green }
    $script:Cache.Remove('runtimes')
}

function Invoke-RescueKit {
    Write-Title 'KIT DE RESCATE (drivers para reinstalar sin internet)'
    if (-not (Request-Admin 'K')) { return }

    $usbs = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=2')
    $opciones = @($usbs | ForEach-Object { [pscustomobject]@{ Ruta = $_.DeviceID + '\'; Texto = '{0}\  {1}  ({2:N1} GB libres) - USB' -f $_.DeviceID, $_.VolumeName, ($_.FreeSpace / 1GB) } })
    $local = Join-Path $script:Root 'kit_rescate'
    $opciones += [pscustomobject]@{ Ruta = $local; Texto = "$local  (carpeta local, cópiala luego a una USB)" }
    Write-Host '  ¿Dónde guardo el kit?' -ForegroundColor Cyan
    $dest = Read-Selection -Items $opciones -Label { param($o) $o.Texto } -Prompt '   Destino'
    if ($dest.Count -eq 0) { return }
    $dest = $dest[0].Ruta

    Write-Host ''
    Write-Host '  ¿Qué drivers incluyo?' -ForegroundColor Cyan
    $alc = Read-Selection -Items @(
        [pscustomobject]@{ V = 'Red'; T = 'Solo red: Ethernet, Wi-Fi y Bluetooth (lo mínimo para tener internet)' },
        [pscustomobject]@{ V = 'Terceros'; T = 'Todos los drivers de fabricantes (red, chipset, audio, video, etc.)' }
    ) -Label { param($o) $o.T } -Prompt '   Alcance'
    if ($alc.Count -eq 0) { return }
    $tool = Confirm-Action '¿Copiar también DriverScout al kit?'

    Write-Host '  Exportando drivers...' -ForegroundColor Yellow
    $k = New-DSRescueKit -Destino $dest -Alcance $alc[0].V -IncluirHerramienta:$tool
    foreach ($d in $k.Drivers) {
        $color = if ($d.Exportado) { 'Green' } else { 'Red' }
        Write-Host ('    {0} {1}  v{2}' -f $(if ($d.Exportado) { '✔' } else { '✖' }), $d.Dispositivo, $d.Version) -ForegroundColor $color
    }
    Write-Host ''
    Write-Host "  Kit creado en: $($k.Carpeta)" -ForegroundColor Green
    Write-Host '  Para usarlo: clic derecho en INSTALAR_DRIVERS.cmd > Ejecutar como administrador.' -ForegroundColor DarkGray
}

function Invoke-CacheCleanup {
    Write-Title 'LIMPIEZA DE CACHÉ DE DRIVERS Y TEMPORALES'
    Write-Host '  Analizando Windows DriverStore y carpetas temporales...' -ForegroundColor Yellow
    $cache = @(Get-DSDriverStoreCache)
    $temps = @(Get-DSTempInstallerCache)

    $obs = @($cache | Where-Object { $_.Estado -eq 'Obsoleto' })
    $sinUso = @($cache | Where-Object { $_.Estado -eq 'SinUso' })
    $mbObs = [math]::Round((($obs | Measure-Object TamanoMB -Sum).Sum), 1)
    $mbSin = [math]::Round((($sinUso | Measure-Object TamanoMB -Sum).Sum), 1)

    Write-Host ("  • Versiones obsoletas (reemplazadas por una más nueva): {0} paquete(s) (~{1} MB)" -f $obs.Count, $mbObs) -ForegroundColor Yellow
    Write-Host ("  • Drivers sin dispositivo activo ahora:                 {0} paquete(s) (~{1} MB)" -f $sinUso.Count, $mbSin) -ForegroundColor DarkGray
    foreach ($t in $temps) {
        Write-Host ("  • {0}: {1} archivo(s) ({2} MB)" -f $t.Nombre, $t.Archivos, $t.TamanoMB) -ForegroundColor Cyan
    }
    Write-Host ''

    if ($obs.Count -gt 0) {
        Write-Host '  Paquetes obsoletos seguros de eliminar:' -ForegroundColor Yellow
        $sel = Read-Selection -Items $obs -Label { param($o) '{0,-10} {1,-24} v{2} -> activa v{3} (~{4} MB)' -f $o.InfPublicado, (Limit $o.NombreOriginal 24), $o.Version, $o.VersionActiva, $o.TamanoMB } -Prompt '   ¿Cuáles elimino?'
        if ($sel.Count -gt 0) {
            if (Request-Admin 'L') {
                if (Confirm-Action ("Se eliminarán {0} paquete(s) obsoletos del DriverStore. ¿Continuar?" -f $sel.Count)) {
                    $res = Remove-DSDriverStorePackages -InfNames @($sel | ForEach-Object { $_.InfPublicado })
                    foreach ($r in $res) {
                        Write-Host ("    {0} {1}: {2}" -f $(if ($r.Exito) { '✔' } else { '✖' }), $r.Inf, $r.Resultado) -ForegroundColor $(if ($r.Exito) { 'Green' } else { 'Red' })
                    }
                }
            }
        }
    } else {
        Write-Host '  ✔ No hay versiones obsoletas acumuladas en el DriverStore.' -ForegroundColor Green
    }

    if ($temps.Count -gt 0) {
        Write-Host ''
        Write-Host '  Carpetas temporales de instaladores:' -ForegroundColor Cyan
        $selT = Read-Selection -Items $temps -Label { param($t) '{0} ({1} MB)' -f $t.Nombre, $t.TamanoMB } -Prompt '   ¿Cuáles limpio?'
        if ($selT.Count -gt 0) {
            if (($selT | Where-Object { $_.Id -ne 'Descargas' }) -and -not (Request-Admin 'L')) { return }
            if (Confirm-Action ("Se vaciarán {0} carpeta(s) temporales. ¿Continuar?" -f $selT.Count)) {
                $resT = Clear-DSTempInstallerCache -Ids @($selT | ForEach-Object { $_.Id })
                foreach ($r in $resT) {
                    Write-Host ("    {0} {1}: {2}" -f $(if ($r.Exito) { '✔' } else { '✖' }), $r.Id, $r.Resultado) -ForegroundColor $(if ($r.Exito) { 'Green' } else { 'Red' })
                }
            }
        }
    }
}

function Show-HardwareHealth {
    Write-Title 'SALUD DEL HARDWARE (SSD, BATERÍA, TEMPERATURAS, RAM)'
    $h = Get-DSHardwareHealth
    if ($h.RequiereAdminSensores) {
        Write-Host '  Tip: ejecuta como Administrador para ver desgaste % del SSD, temperatura y horas de uso.' -ForegroundColor Yellow
        Write-Host ''
    }
    if ($h.Alertas.Count -gt 0) {
        Write-Host '  ALERTAS DETECTADAS:' -ForegroundColor Red
        foreach ($a in $h.Alertas) {
            $col = if ($a.Nivel -eq 'Critico') { 'Red' } else { 'Yellow' }
            Write-Host ("   ⚠ [{0}] {1}" -f $a.Area, $a.Mensaje) -ForegroundColor $col
        }
        Write-Host ''
    } else {
        Write-Host '  ✔ Sin alertas críticas en el hardware monitoreado.' -ForegroundColor Green
        Write-Host ''
    }
    Write-Host '  DISCOS FÍSICOS:' -ForegroundColor Cyan
    foreach ($d in $h.Discos) {
        $vidaTxt = if ($null -ne $d.VidaUtilPct) { "$($d.VidaUtilPct)%" } else { 'n/d (admin)' }
        $tempTxt = if ($null -ne $d.TempC) { "$($d.TempC) °C" } else { 'n/d' }
        $hrsTxt  = if ($null -ne $d.HorasUso) { "$($d.HorasUso) h" } else { 'n/d' }
        Write-Host ("   • {0} ({1}, {2} GB) · Salud: {3} · Vida útil: {4} · Temp: {5} · Horas: {6}" -f $d.Modelo, $d.Tipo, $d.TamanoGB, $d.Salud, $vidaTxt, $tempTxt, $hrsTxt)
    }
    Write-Host ''
    Write-Host '  VOLÚMENES:' -ForegroundColor Cyan
    foreach ($v in $h.Volumenes) {
        Write-Host ("   • {0}  {1} GB libres de {2} GB ({3}% libre)" -f $v.Unidad, $v.LibreGB, $v.TotalGB, $v.LibrePct)
    }
    if ($h.Bateria) {
        Write-Host ''
        $b = $h.Bateria
        $sal = if ($null -ne $b.SaludPct) { "$($b.SaludPct)%" } else { 'n/d' }
        $cyc = if ($null -ne $b.Ciclos) { $b.Ciclos } else { 'n/d' }
        Write-Host ("  BATERÍA: {0}% ({1}) · Salud: {2} · Ciclos: {3}" -f $b.CargaPct, $b.Estado, $sal, $cyc) -ForegroundColor Cyan
    }
    Write-Host ("  RAM: {0}% en uso de {1} GB · Tiempo encendido: {2} días" -f $h.RamUsoPct, $h.RamTotalGB, $h.UptimeDias) -ForegroundColor Cyan
}

# --------------------------------------------------------------------------- menú
$acciones = [ordered]@{
    '1' = @{ G = 1; Texto = 'Resumen del equipo';                              Accion = { Show-Resumen } }
    '2' = @{ G = 1; Texto = 'Adaptadores de red';                              Accion = { Show-Red } }
    '3' = @{ G = 1; Texto = 'Dispositivos con problemas / sin driver';         Accion = { Show-Problemas } }
    '4' = @{ G = 1; Texto = 'Drivers a revisar (antiguos)';                    Accion = { Show-DriversRevisar } }
    '5' = @{ G = 1; Texto = 'Inventario completo de drivers';                  Accion = { Show-DriversTodos } }
    '6' = @{ G = 1; Texto = 'Runtimes (Visual C++ / .NET)';                    Accion = { Show-Runtimes } }
    '7' = @{ G = 1; Texto = 'Buscar drivers en Windows Update';                Accion = { Show-WindowsUpdate } }
    '8' = @{ G = 1; Texto = 'Exportar reporte (JSON + CSV)';                   Accion = { Invoke-Export } }
    '9' = @{ G = 1; Texto = 'Salud del hardware (SSD, batería, temp, RAM)';    Accion = { Show-HardwareHealth } }
    'H' = @{ G = 2; Texto = 'Comparar con catálogo oficial HP (drivers + BIOS)'; Accion = { Show-HP } }
    'D' = @{ G = 2; Texto = 'Descargar actualizaciones HP (verificadas)';      Accion = { Invoke-HPDownload } }
    'I' = @{ G = 2; Texto = 'Instalar actualizaciones HP              (admin)'; Accion = { Invoke-HPInstall } }
    'W' = @{ G = 2; Texto = 'Instalar drivers de Windows Update       (admin)'; Accion = { Invoke-WUInstall } }
    'V' = @{ G = 2; Texto = 'Visual C++: comparar con la última versión';      Accion = { Show-VCRedist } }
    'K' = @{ G = 2; Texto = 'Crear kit de rescate para USB            (admin)'; Accion = { Invoke-RescueKit } }
    'L' = @{ G = 2; Texto = 'Limpiar caché de drivers y temporales    (admin)'; Accion = { Invoke-CacheCleanup } }
}

function Show-Menu {
    Clear-Host
    Write-Host ''
    Write-Host '   ____       _                 ____                  _   ' -ForegroundColor Cyan
    Write-Host '  |  _ \ _ __(_)_   _____ _ __ / ___|  ___ ___  _   _| |_ ' -ForegroundColor Cyan
    Write-Host '  | | | | ''__| \ \ / / _ \ ''__|\___ \ / __/ _ \| | | | __|' -ForegroundColor Cyan
    Write-Host '  | |_| | |  | |\ V /  __/ |    ___) | (_| (_) | |_| | |_ ' -ForegroundColor Cyan
    Write-Host '  |____/|_|  |_| \_/ \___|_|   |____/ \___\___/ \__,_|\__|' -ForegroundColor Cyan
    $adm = if (Test-DSAdmin) { 'Administrador' } else { 'Usuario' }
    Write-Host ("                    v0.2 · Análisis y actualización · {0}" -f $adm) -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '   ANÁLISIS' -ForegroundColor DarkCyan
    foreach ($k in $acciones.Keys) { if ($acciones[$k].G -eq 1) { Write-Host ("   [{0}] {1}" -f $k, $acciones[$k].Texto) } }
    Write-Host ''
    Write-Host '   ACTUALIZAR' -ForegroundColor DarkCyan
    foreach ($k in $acciones.Keys) { if ($acciones[$k].G -eq 2) { Write-Host ("   [{0}] {1}" -f $k, $acciones[$k].Texto) } }
    Write-Host ''
    Write-Host '   [A] Análisis completo (1-4, 6, 7, H) + exportar' -ForegroundColor Yellow
    Write-Host '   [R] Refrescar datos       [0] Salir' -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '   Puedes elegir varias: 1,3,H  ó  1-4' -ForegroundColor DarkGray
}

# --------------------------------------------------------------------------- modo directo
if ($Completo) {
    foreach ($k in '1', '2', '3', '4', '6') { & $acciones[$k].Accion }
    if ($WindowsUpdate) { Show-WindowsUpdate }
    if ($HP) { Show-HP }
    if ($Exportar) { Invoke-Export }
    return
}

# --------------------------------------------------------------------------- modo interactivo
$logDir = Join-Path $script:Root 'logs'
if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
try { Start-Transcript -Path (Join-Path $logDir ("DriverScout_{0}.log" -f (Get-Date -Format 'yyyyMMdd_HHmmss'))) | Out-Null } catch {}

$pendiente = $Accion
while ($true) {
    if ($pendiente) {
        $opcion = $pendiente; $pendiente = $null   # viene de reabrir como admin
    } else {
        Show-Menu
        $opcion = Read-Host '   Opción'
    }
    $sel = @(Expand-Selection $opcion)
    if ($sel -contains '0') { break }
    if ($sel -contains 'R') { $script:Cache = @{}; Write-Host '   Datos borrados, se volverán a leer.' -ForegroundColor Green; Start-Sleep -Milliseconds 700; continue }
    if ($sel -contains 'A') { $sel = @('1', '2', '3', '4', '6', '7', 'H', '8') }

    foreach ($k in $sel) {
        if ($acciones.Contains($k)) {
            try { & $acciones[$k].Accion }
            catch { Write-Host "  Error en la opción ${k}: $($_.Exception.Message)" -ForegroundColor Red }
        } else {
            Write-Host "  Opción '$k' no válida." -ForegroundColor Red
        }
    }
    Write-Host ''
    [void](Read-Host '   Presiona Enter para volver al menú')
}
try { Stop-Transcript | Out-Null } catch {}
