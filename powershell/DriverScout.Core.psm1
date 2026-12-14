#Requires -Version 5.1
<#
    DriverScout.Core - Fase 1 (Análisis)
    Funciones que recopilan información del equipo y devuelven objetos.
    No muestran nada en pantalla: la presentación la hace DriverScout.ps1
    (y en el futuro la app C# podrá consumir el JSON exportado).
#>

$script:DSVersion = '0.1.0'

# Clases de dispositivo que solo meten ruido en el inventario
$script:ClasesRuido = @('VOLUME', 'VOLUMESNAPSHOT', 'LEGACYDRIVER', 'PRINTQUEUE')

# IDs de fabricante (PCI VEN_ / USB VID_) más comunes
$script:Vendors = @{
    '8086' = 'Intel';            '8087' = 'Intel (BT)';      '1022' = 'AMD'
    '1002' = 'AMD (Radeon)';     '10DE' = 'NVIDIA';          '10EC' = 'Realtek'
    '0BDA' = 'Realtek (USB)';    '14E4' = 'Broadcom';        '0A5C' = 'Broadcom (USB)'
    '168C' = 'Qualcomm Atheros'; '17CB' = 'Qualcomm';        '0CF3' = 'Qualcomm Atheros (USB)'
    '14C3' = 'MediaTek';         '0E8D' = 'MediaTek (USB)';  '1B21' = 'ASMedia'
    '1217' = 'O2 Micro';         '144D' = 'Samsung';         '15B7' = 'WD / SanDisk'
    '1C5C' = 'SK hynix';         '1344' = 'Micron';          '1987' = 'Phison'
    '103C' = 'HP';               '03F0' = 'HP (USB)';        '04F2' = 'Chicony (cámara)'
    '06CB' = 'Synaptics';        '138A' = 'Synaptics/Validity (huella)'; '27C6' = 'Goodix (huella)'
    '13D3' = 'AzureWave';        '0489' = 'Foxconn';         '045E' = 'Microsoft'
    '046D' = 'Logitech';         '1D6B' = 'Linux Foundation (hub)'
}

$script:AcpiVendors = @{
    'INT' = 'Intel'; 'INTC' = 'Intel'; 'AMDI' = 'AMD'; 'AMD' = 'AMD'; 'HPQ' = 'HP'
    'MSFT' = 'Microsoft'; 'SYNA' = 'Synaptics'; 'SYN' = 'Synaptics'; 'ELAN' = 'ELAN'
    'PNP' = 'Estándar PnP'; 'ACPI' = 'ACPI'; 'NVDA' = 'NVIDIA'; 'QCOM' = 'Qualcomm'
}

# Códigos de error del Administrador de dispositivos
$script:ErrorCodes = @{
    1  = 'No está configurado correctamente'
    3  = 'Driver dañado o sin memoria'
    10 = 'El dispositivo no puede iniciar'
    12 = 'Sin recursos suficientes'
    14 = 'Requiere reiniciar'
    18 = 'Reinstalar el driver'
    19 = 'Configuración del registro dañada'
    21 = 'Windows está quitando el dispositivo'
    22 = 'Dispositivo deshabilitado'
    24 = 'No presente / no funciona'
    28 = 'SIN DRIVER INSTALADO'
    31 = 'El driver no se pudo cargar'
    37 = 'El driver devolvió un error'
    39 = 'Driver dañado o faltante'
    43 = 'Windows lo detuvo (reportó problemas)'
    45 = 'No conectado actualmente'
    48 = 'Driver bloqueado por incompatibilidad'
    52 = 'Firma digital no verificada'
}

function ConvertTo-DSDate {
    param($Value)
    if (-not $Value) { return $null }
    try { return ([datetime]$Value).ToString('yyyy-MM-dd') } catch { return $null }
}

function Get-DSAge {
    param($Value)
    if (-not $Value) { return $null }
    try { return [math]::Round(((Get-Date) - [datetime]$Value).TotalDays / 365.25, 1) } catch { return $null }
}

function Get-DSVendorFromId {
    <# Devuelve el fabricante a partir de un Hardware ID (PCI\VEN_xxxx, USB\VID_xxxx, ACPI\XXXX) #>
    param([string]$Id)
    if (-not $Id) { return $null }
    if ($Id -match '(?:VEN|VID)_([0-9A-Fa-f]{4})') {
        $v = $Matches[1].ToUpper()
        if ($script:Vendors.ContainsKey($v)) { return $script:Vendors[$v] }
        return "Desconocido ($v)"
    }
    if ($Id -match '^ACPI\\([A-Z]+)') {
        $p = $Matches[1]
        foreach ($k in ($script:AcpiVendors.Keys | Sort-Object Length -Descending)) {
            if ($p.StartsWith($k)) { return $script:AcpiVendors[$k] }
        }
    }
    return $null
}

function Test-DSAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-DSInternet {
    try { [void][System.Net.Dns]::GetHostAddresses('www.microsoft.com'); return $true } catch { return $false }
}

# ---------------------------------------------------------------------------
# 1. Información del equipo
# ---------------------------------------------------------------------------
function Get-DSSystemInfo {
    $cs   = Get-CimInstance Win32_ComputerSystem
    $bios = Get-CimInstance Win32_BIOS
    $bb   = Get-CimInstance Win32_BaseBoard
    $os   = Get-CimInstance Win32_OperatingSystem
    $cpu  = Get-CimInstance Win32_Processor | Select-Object -First 1
    $gpu  = Get-CimInstance Win32_VideoController
    $nt   = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue

    $esHP = $cs.Manufacturer -match '^(HP|Hewlett)'
    $hpTools = @()
    if ($esHP) {
        $apps = Get-DSInstalledApps
        $hpTools = @($apps | Where-Object { $_.DisplayName -match 'HP (Support Assistant|Image Assistant|Smart Health|Notifications|System Event Utility|Hotkey)' } |
                     Select-Object -ExpandProperty DisplayName -Unique)
    }

    [pscustomobject]@{
        Fabricante     = $cs.Manufacturer
        Modelo         = $cs.Model
        NumeroSerie    = $bios.SerialNumber
        SKU            = $cs.SystemSKUNumber      # En HP = Product Number (ej. 3C5L4LA#ABM)
        PlataformaId   = $bb.Product              # En HP = ID de plataforma (lo usa HP Image Assistant)
        BIOSVersion    = $bios.SMBIOSBIOSVersion
        BIOSFecha      = ConvertTo-DSDate $bios.ReleaseDate
        BIOSEdad       = Get-DSAge $bios.ReleaseDate
        SistemaOp      = $os.Caption
        VersionSO      = $nt.DisplayVersion
        BuildSO        = '{0}.{1}' -f $os.BuildNumber, $nt.UBR
        Arquitectura   = $os.OSArchitecture
        CPU            = ($cpu.Name -replace '\s+', ' ').Trim()
        RAM_GB         = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        GPU            = (@($gpu | ForEach-Object { $_.Name }) -join '; ')
        EsHP           = [bool]$esHP
        HerramientasHP = $hpTools
        EsAdmin        = Test-DSAdmin
    }
}

# ---------------------------------------------------------------------------
# 2. Adaptadores de red (lo primero que falta tras reinstalar Windows)
# ---------------------------------------------------------------------------
function Get-DSNetworkAdapters {
    $adapters = Get-NetAdapter -Physical -ErrorAction SilentlyContinue
    foreach ($a in $adapters) {
        [pscustomobject]@{
            Nombre      = $a.Name
            Descripcion = $a.InterfaceDescription
            Tipo        = $a.MediaType
            Estado      = [string]$a.Status
            Velocidad   = $a.LinkSpeed
            Version     = $a.DriverVersion
            Fecha       = ConvertTo-DSDate $a.DriverDate
            Edad        = Get-DSAge $a.DriverDate
            Proveedor   = $a.DriverProvider
            MAC         = $a.MacAddress
        }
    }
}

# ---------------------------------------------------------------------------
# 3. Dispositivos con problemas (sin driver, deshabilitados, con error)
# ---------------------------------------------------------------------------
function Get-DSProblemDevices {
    $devs = Get-CimInstance Win32_PnPEntity | Where-Object { $_.ConfigManagerErrorCode -and $_.ConfigManagerErrorCode -ne 0 }
    foreach ($d in $devs) {
        $hwid = if ($d.HardwareID) { @($d.HardwareID)[0] } else { $d.DeviceID }
        $code = [int]$d.ConfigManagerErrorCode
        [pscustomobject]@{
            Dispositivo    = if ($d.Name) { $d.Name } else { '(Dispositivo desconocido)' }
            Clase          = $d.PNPClass
            Codigo         = $code
            Problema       = if ($script:ErrorCodes.ContainsKey($code)) { $script:ErrorCodes[$code] } else { "Código $code" }
            FabricanteHW   = Get-DSVendorFromId $hwid
            HardwareId     = $hwid
            DeviceId       = $d.DeviceID
        }
    }
}

# ---------------------------------------------------------------------------
# 4. Inventario de drivers instalados con clasificación por antigüedad
# ---------------------------------------------------------------------------
function Get-DSDrivers {
    param(
        [double]$AniosRevisar = 2,
        [double]$AniosAntiguo = 4,
        [switch]$IncluirRuido
    )

    $raw = Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceName -and $_.DriverVersion }
    if (-not $IncluirRuido) {
        $raw = $raw | Where-Object { $script:ClasesRuido -notcontains ([string]$_.DeviceClass).ToUpper() }
    }

    $grupos = $raw | Group-Object -Property DeviceName, DriverVersion, InfName
    foreach ($g in $grupos) {
        $d     = $g.Group[0]
        $fecha = $d.DriverDate
        $edad  = Get-DSAge $fecha
        $prov  = [string]$d.DriverProviderName

        # Los drivers de Microsoft vienen con Windows (inbox) y se actualizan junto con el sistema
        # (muchos fechados 21/06/2006): no son "viejos", son genéricos del SO
        $generico = ($prov -eq 'Microsoft')

        $estado = if ($generico)              { 'Generico' }
                  elseif ($null -eq $edad)    { 'SinFecha' }
                  elseif ($edad -ge $AniosAntiguo) { 'Antiguo' }
                  elseif ($edad -ge $AniosRevisar) { 'Revisar' }
                  else                        { 'Reciente' }

        [pscustomobject]@{
            Dispositivo = $d.DeviceName
            Clase       = $d.DeviceClass
            Fabricante  = $d.Manufacturer
            Proveedor   = $prov
            Version     = $d.DriverVersion
            Fecha       = ConvertTo-DSDate $fecha
            Edad        = $edad
            Estado      = $estado
            Firmado     = [bool]$d.IsSigned
            Inf         = $d.InfName
            HardwareId  = $d.HardWareID
            Instancias  = $g.Count
        }
    }
}

# ---------------------------------------------------------------------------
# 5. Runtimes: Visual C++ Redistributables y .NET
# ---------------------------------------------------------------------------
function Get-DSInstalledApps {
    $paths = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty $paths -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName }
}

function Get-DSNetFrameworkVersion {
    $rel = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release
    if (-not $rel) { return $null }
    $map = @( @(533320, '4.8.1'), @(528040, '4.8'), @(461808, '4.7.2'), @(461308, '4.7.1'), @(460798, '4.7'), @(394802, '4.6.2') )
    foreach ($p in $map) { if ($rel -ge $p[0]) { return $p[1] } }
    return "4.x (release $rel)"
}

function Get-DSRuntimes {
    $apps = Get-DSInstalledApps
    $out  = New-Object System.Collections.Generic.List[object]

    $vc = $apps | Where-Object { $_.DisplayName -match 'Microsoft Visual C\+\+ .*Redistributable' } |
          Sort-Object DisplayName -Unique
    foreach ($a in $vc) {
        $arch = if ($a.DisplayName -match 'x64') { 'x64' } elseif ($a.DisplayName -match 'x86') { 'x86' } elseif ($a.DisplayName -match 'ARM64') { 'ARM64' } else { '?' }
        $out.Add([pscustomobject]@{ Tipo = 'Visual C++'; Nombre = $a.DisplayName; Version = $a.DisplayVersion; Arquitectura = $arch; Estado = 'Instalado' })
    }

    # El paquete moderno (2015-2022 / v14) es el que piden casi todos los programas y juegos
    foreach ($arch in 'x64', 'x86') {
        $tiene = $vc | Where-Object { $_.DisplayName -match '(2015|2017|2019|2022|v14)' -and $_.DisplayName -match $arch }
        if (-not $tiene) {
            $out.Add([pscustomobject]@{ Tipo = 'Visual C++'; Nombre = "Visual C++ 2015-2022 Redistributable ($arch)"; Version = '-'; Arquitectura = $arch; Estado = 'FALTANTE' })
        }
    }

    $nf = Get-DSNetFrameworkVersion
    $out.Add([pscustomobject]@{ Tipo = '.NET Framework'; Nombre = '.NET Framework'; Version = $(if ($nf) { $nf } else { '-' }); Arquitectura = '-'; Estado = $(if ($nf) { 'Instalado' } else { 'FALTANTE' }) })

    $net = $apps | Where-Object { $_.DisplayName -match '^Microsoft (\.NET|Windows Desktop Runtime|ASP\.NET Core)' -and $_.DisplayName -notmatch 'Targeting|Templates|Manifest|Host FX|Toolset|AppHost|Host -|IIS Express|Framework [\d\.]+ SDK' } |
           Sort-Object DisplayName -Unique
    foreach ($a in $net) {
        $arch = if ($a.DisplayName -match 'x64') { 'x64' } elseif ($a.DisplayName -match 'x86') { 'x86' } else { '-' }
        $out.Add([pscustomobject]@{ Tipo = '.NET'; Nombre = $a.DisplayName; Version = $a.DisplayVersion; Arquitectura = $arch; Estado = 'Instalado' })
    }

    $out
}

# ---------------------------------------------------------------------------
# 6. Windows Update: drivers disponibles que aún no están instalados
#    (solo BUSCA; no descarga ni instala nada)
# ---------------------------------------------------------------------------
function Find-DSWindowsUpdateDrivers {
    param([object[]]$DriversInstalados)

    $session  = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'DriverScout'
    $searcher = $session.CreateUpdateSearcher()
    $result   = $searcher.Search("IsInstalled=0 and Type='Driver' and IsHidden=0")

    foreach ($u in $result.Updates) {
        $hw = [string]$u.DriverHardwareID
        $inst = $null
        if ($DriversInstalados -and $hw) {
            $inst = $DriversInstalados | Where-Object { $_.HardwareId -and $_.HardwareId -ieq $hw } | Select-Object -First 1
        }
        [pscustomobject]@{
            Titulo           = $u.Title
            Fabricante       = $u.DriverManufacturer
            Clase            = $u.DriverClass
            FechaDisponible  = ConvertTo-DSDate $u.DriverVerDate
            VersionInstalada = if ($inst) { $inst.Version } else { $null }
            FechaInstalada   = if ($inst) { $inst.Fecha } else { $null }
            HardwareId       = $hw
            TamanoMB         = [math]::Round($u.MaxDownloadSize / 1MB, 1)
            UpdateId         = $u.Identity.UpdateID
        }
    }
}

# ---------------------------------------------------------------------------
# Análisis completo + exportación (JSON para la futura app C#, CSV para Excel)
# ---------------------------------------------------------------------------
function Invoke-DSFullAnalysis {
    param([switch]$IncluirWindowsUpdate)

    $drivers = @(Get-DSDrivers)
    $wu = $null
    $wuError = $null
    if ($IncluirWindowsUpdate) {
        try { $wu = @(Find-DSWindowsUpdateDrivers -DriversInstalados $drivers) } catch { $wuError = $_.Exception.Message }
    }

    [pscustomobject]@{
        Herramienta        = 'DriverScout'
        Version            = $script:DSVersion
        FechaAnalisis      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Equipo             = Get-DSSystemInfo
        Red                = @(Get-DSNetworkAdapters)
        Problemas          = @(Get-DSProblemDevices)
        Drivers            = $drivers
        Runtimes           = @(Get-DSRuntimes)
        WindowsUpdate      = $wu
        WindowsUpdateError = $wuError
    }
}

function Export-DSReport {
    param(
        [Parameter(Mandatory)] $Analisis,
        [string]$Carpeta = (Join-Path $PSScriptRoot '..\reportes')
    )
    if (-not (Test-Path $Carpeta)) { New-Item -ItemType Directory -Path $Carpeta -Force | Out-Null }
    $Carpeta = (Resolve-Path $Carpeta).Path

    $equipo = ($Analisis.Equipo.Modelo -replace '[^\w\-]+', '_').Trim('_')
    $stamp  = Get-Date -Format 'yyyyMMdd_HHmmss'
    $base   = Join-Path $Carpeta "DriverScout_${equipo}_$stamp"

    $Analisis | ConvertTo-Json -Depth 6 | Out-File "$base.json" -Encoding UTF8
    $Analisis.Drivers | Export-Csv "$base.drivers.csv" -NoTypeInformation -Encoding UTF8 -Delimiter ','
    if ($Analisis.Problemas.Count -gt 0) {
        $Analisis.Problemas | Export-Csv "$base.problemas.csv" -NoTypeInformation -Encoding UTF8
    }
    Get-Item "$base*"
}

# ---------------------------------------------------------------------------
# 7. Salud del hardware (SSD/discos, batería, temperaturas, ventiladores, RAM)
# ---------------------------------------------------------------------------
function Get-DSHardwareHealth {
    $esAdmin = Test-DSAdmin
    $alertas = New-Object System.Collections.Generic.List[object]

    # --- Discos físicos + SMART (Get-StorageReliabilityCounter requiere Admin para Wear/Temp/Horas)
    $discos = New-Object System.Collections.Generic.List[object]
    foreach ($d in (Get-PhysicalDisk -ErrorAction SilentlyContinue)) {
        $rel = $null
        try { $rel = $d | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}

        $wear = if ($rel -and $null -ne $rel.Wear -and [int]$rel.Wear -ge 0) { [int]$rel.Wear } else { $null }
        $vida = if ($null -ne $wear) { [math]::Max(0, 100 - $wear) } else { $null }
        $temp = if ($rel -and $null -ne $rel.Temperature -and [int]$rel.Temperature -gt 0) { [int]$rel.Temperature } else { $null }
        $horas = if ($rel -and $null -ne $rel.PowerOnHours -and [int64]$rel.PowerOnHours -gt 0) { [int64]$rel.PowerOnHours } else { $null }
        $errores = 0L
        if ($rel) {
            if ($rel.ReadErrorsTotal)  { $errores += [int64]$rel.ReadErrorsTotal }
            if ($rel.WriteErrorsTotal) { $errores += [int64]$rel.WriteErrorsTotal }
        }

        $salud = [string]$d.HealthStatus
        if ($salud -ne 'Healthy') {
            $alertas.Add([pscustomobject]@{ Nivel = 'Critico'; Area = 'Disco'; Mensaje = "El disco '$($d.FriendlyName)' reporta estado '$salud'. Haz respaldo cuanto antes." })
        }
        if ($null -ne $vida -and $vida -le 20) {
            $alertas.Add([pscustomobject]@{ Nivel = 'Critico'; Area = 'SSD'; Mensaje = "El SSD '$($d.FriendlyName)' tiene solo $vida% de vida útil restante." })
        } elseif ($null -ne $vida -and $vida -le 40) {
            $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'SSD'; Mensaje = "El SSD '$($d.FriendlyName)' tiene $vida% de vida útil restante (desgaste moderado)." })
        }
        if ($null -ne $temp -and $temp -ge 65) {
            $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'Temperatura'; Mensaje = "El disco '$($d.FriendlyName)' está caliente ($temp °C). Revisa el flujo de aire." })
        }
        if ($errores -gt 0) {
            $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'Disco'; Mensaje = "El disco '$($d.FriendlyName)' registra $errores error(es) de lectura/escritura." })
        }

        $discos.Add([pscustomobject]@{
            Modelo      = $d.FriendlyName
            Tipo        = [string]$d.MediaType
            Bus         = [string]$d.BusType
            TamanoGB    = [math]::Round($d.Size / 1GB, 0)
            Salud       = $salud
            VidaUtilPct = $vida
            TempC       = $temp
            HorasUso    = $horas
            Errores     = $errores
        })
    }

    # --- Espacio libre en volúmenes locales (C:\, D:\, ...)
    $volumenes = New-Object System.Collections.Generic.List[object]
    foreach ($v in (Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue)) {
        if (-not $v.Size -or $v.Size -le 0) { continue }
        $totGB  = [math]::Round($v.Size / 1GB, 1)
        $libGB  = [math]::Round($v.FreeSpace / 1GB, 1)
        $libPct = [math]::Round(($v.FreeSpace / $v.Size) * 100, 1)
        if ($libPct -lt 10) {
            $alertas.Add([pscustomobject]@{ Nivel = 'Critico'; Area = 'Espacio'; Mensaje = "La unidad $($v.DeviceID) tiene muy poco espacio libre ($libGB GB · $libPct%)." })
        } elseif ($libPct -lt 15) {
            $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'Espacio'; Mensaje = "La unidad $($v.DeviceID) tiene poco espacio libre ($libGB GB · $libPct%)." })
        }
        $volumenes.Add([pscustomobject]@{
            Unidad   = $v.DeviceID
            Etiqueta = $v.VolumeName
            TotalGB  = $totGB
            LibreGB  = $libGB
            LibrePct = $libPct
        })
    }

    # --- Batería (solo laptops)
    $bateria = $null
    $wb = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wb) {
        $bStatic = Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData -ErrorAction SilentlyContinue | Select-Object -First 1
        $bFull   = Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue | Select-Object -First 1
        $bCyc    = Get-CimInstance -Namespace root\wmi -ClassName BatteryCycleCount -ErrorAction SilentlyContinue | Select-Object -First 1
        $dis = if ($bStatic -and $bStatic.DesignedCapacity -gt 0) { [int]$bStatic.DesignedCapacity } else { $null }
        $ful = if ($bFull -and $bFull.FullChargedCapacity -gt 0)  { [int]$bFull.FullChargedCapacity } else { $null }
        $cyc = if ($bCyc -and $bCyc.CycleCount -gt 0)            { [int]$bCyc.CycleCount } else { $null }
        $salPct = if ($dis -and $ful) { [math]::Min(100, [math]::Round(($ful / $dis) * 100, 1)) } else { $null }

        if ($null -ne $salPct -and $salPct -lt 70) {
            $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'Batería'; Mensaje = "La batería conserva $salPct% de su capacidad original (desgaste notable)." })
        }
        $bateria = [pscustomobject]@{
            Presente         = $true
            CargaPct         = [int]$wb.EstimatedChargeRemaining
            Estado           = switch ([int]$wb.BatteryStatus) { 1 { 'Descargando' } 2 { 'Conectada (AC)' } 6 { 'Cargando' } 7 { 'Cargando (alta)' } default { 'Activa' } }
            SaludPct         = $salPct
            Ciclos           = $cyc
            CapacidadDiseno  = $dis
            CapacidadActual  = $ful
        }
    }

    # --- Temperaturas ACPI y ventiladores
    $temps = New-Object System.Collections.Generic.List[object]
    foreach ($tz in (Get-CimInstance -Namespace root\wmi -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction SilentlyContinue)) {
        if ($tz.CurrentTemperature -gt 2000) {
            $c = [math]::Round(($tz.CurrentTemperature / 10.0) - 273.15, 1)
            if ($c -gt 0 -and $c -lt 130) {
                $temps.Add([pscustomobject]@{ Sensor = ($tz.InstanceName -replace '^ACPI\\', ''); TempC = $c })
                if ($c -ge 85) {
                    $alertas.Add([pscustomobject]@{ Nivel = 'Critico'; Area = 'Temperatura'; Mensaje = "Sensor térmico alto ($c °C). Revisa ventiladores, polvo o pasta térmica." })
                } elseif ($c -ge 75) {
                    $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'Temperatura'; Mensaje = "Temperatura elevada ($c °C) en zona térmica." })
                }
            }
        }
    }

    $fans = @(Get-CimInstance Win32_Fan -ErrorAction SilentlyContinue | ForEach-Object {
        [pscustomobject]@{ Nombre = $_.Name; Estado = $_.Status; VelocidadRPM = $_.DesiredSpeed }
    })

    # --- Memoria RAM y tiempo encendido
    $os = Get-CimInstance Win32_OperatingSystem
    $ramTotGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
    $ramLibGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
    $ramUsoPct = [math]::Round((($ramTotGB - $ramLibGB) / [math]::Max(0.1, $ramTotGB)) * 100, 1)
    if ($ramUsoPct -ge 90) {
        $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'RAM'; Mensaje = "Uso de memoria RAM muy alto ($ramUsoPct%)." })
    }

    $modulos = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction SilentlyContinue | ForEach-Object {
        [pscustomobject]@{
            Slot       = $_.DeviceLocator
            CapacidadGB = [math]::Round($_.Capacity / 1GB, 0)
            VelocidadMHz = $_.ConfiguredClockSpeed
            Fabricante = ($_.Manufacturer -as [string]).Trim()
        }
    })

    $uptimeDias = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)
    if ($uptimeDias -ge 14) {
        $alertas.Add([pscustomobject]@{ Nivel = 'Aviso'; Area = 'Sistema'; Mensaje = "El equipo lleva $uptimeDias días sin reiniciarse (conviene reiniciar para aplicar actualizaciones)." })
    }

    [pscustomobject]@{
        EsAdmin               = $esAdmin
        RequiereAdminSensores = (-not $esAdmin)
        Discos                = $discos.ToArray()
        Volumenes             = $volumenes.ToArray()
        Bateria               = $bateria
        Temperaturas          = $temps.ToArray()
        Ventiladores          = $fans
        RamTotalGB            = $ramTotGB
        RamUsoPct             = $ramUsoPct
        ModulosRam            = $modulos
        UptimeDias            = $uptimeDias
        Alertas               = $alertas.ToArray()
    }
}

Export-ModuleMember -Function Get-DSSystemInfo, Get-DSNetworkAdapters, Get-DSProblemDevices, Get-DSDrivers,
    Get-DSRuntimes, Find-DSWindowsUpdateDrivers, Invoke-DSFullAnalysis, Export-DSReport,
    Get-DSVendorFromId, Test-DSAdmin, Test-DSInternet, Get-DSHardwareHealth
