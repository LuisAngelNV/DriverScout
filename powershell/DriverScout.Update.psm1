#Requires -Version 5.1
<#
    DriverScout.Update - Fase 2 (Comparar, descargar, instalar)

    Fuentes oficiales usadas:
      * HP     : catálogo de referencia de HP Image Assistant  (hpia.hpcloud.hp.com)
                 y SoftPaqs desde ftp.hp.com (HTTPS)
      * Windows: Windows Update Agent (API COM oficial de Microsoft)
      * VC++   : aka.ms/vc14 (redirige a download.visualstudio.microsoft.com)

    Todo archivo descargado se valida con:
      * SHA256 publicado en el catálogo (HP)
      * Firma digital Authenticode válida y del fabricante esperado
    Si la validación falla, el archivo se elimina.
#>

$script:Root = Split-Path $PSScriptRoot -Parent
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

# ---------------------------------------------------------------------------
# Utilidades
# ---------------------------------------------------------------------------
function Assert-DSAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $ok = (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $ok) { throw 'Esta acción requiere ejecutar DriverScout como Administrador.' }
}

function Compare-DSVersion {
    <# -1 si A < B, 0 si iguales, 1 si A > B #>
    param([string]$A, [string]$B)
    $norm = {
        param($v)
        $parts = @(([string]$v -replace '[^\d\.]', '').Split('.') | Where-Object { $_ -ne '' } | Select-Object -First 4)
        while ($parts.Count -lt 2) { $parts += '0' }
        try { [version](($parts | ForEach-Object { [int64]$_ % [int]::MaxValue }) -join '.') } catch { $null }
    }
    $va = & $norm $A; $vb = & $norm $B
    if ($va -and $vb) { return $va.CompareTo($vb) }
    return [string]::Compare($A, $B, $true)
}

function Invoke-DSDownload {
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Destino)
    $dir = Split-Path $Destino -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $tmp = "$Destino.part"
    if (Test-Path $tmp) { Remove-Item $tmp -Force }
    try {
        Start-BitsTransfer -Source $Url -Destination $tmp -DisplayName 'DriverScout' -Description (Split-Path $Url -Leaf) -ErrorAction Stop
    } catch {
        $old = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
        try { Invoke-WebRequest -Uri $Url -OutFile $tmp -UseBasicParsing -ErrorAction Stop }
        finally { $ProgressPreference = $old }
    }
    Move-Item $tmp $Destino -Force
    Get-Item $Destino
}

function Test-DSFileTrust {
    <# Verifica hash SHA256 o MD5 (si se conoce) y firma digital del fabricante #>
    param([Parameter(Mandatory)][string]$Archivo, [string]$Sha256, [string]$Md5, [string]$FirmantePatron)
    $hashOk = $null
    if ($Sha256) { $hashOk = ((Get-FileHash $Archivo -Algorithm SHA256).Hash -ieq $Sha256) }
    elseif ($Md5) { $hashOk = ((Get-FileHash $Archivo -Algorithm MD5).Hash -ieq $Md5) }
    $sig = Get-AuthenticodeSignature -FilePath $Archivo
    $firmante = if ($sig.SignerCertificate) { ($sig.SignerCertificate.Subject -replace '^.*?CN=("?)([^,"]+)\1.*$', '$2') } else { $null }
    $firmaOk = ($sig.Status -eq 'Valid') -and ((-not $FirmantePatron) -or ($firmante -match $FirmantePatron))
    [pscustomobject]@{
        Archivo     = $Archivo
        HashOk      = $hashOk
        FirmaOk     = $firmaOk
        EstadoFirma = [string]$sig.Status
        Firmante    = $firmante
        Confiable   = $firmaOk -and ($hashOk -ne $false)
    }
}

function New-DSRestorePoint {
    try { Checkpoint-Computer -Description 'DriverScout - antes de actualizar' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; return $true }
    catch { return $false }
}

# ---------------------------------------------------------------------------
# HP: catálogo de referencia (el mismo que usa HP Image Assistant)
# ---------------------------------------------------------------------------
function Get-DSOSTag {
    $nt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $major = if ([int]$nt.CurrentBuildNumber -ge 22000) { '11.0' } else { '10.0' }
    $dv = if ($nt.DisplayVersion) { $nt.DisplayVersion } else { $nt.ReleaseId }
    [pscustomobject]@{ Major = $major; Release = ([string]$dv).ToLower() }
}

function Get-DSHPCatalog {
    param(
        [Parameter(Mandatory)][string]$PlataformaId,
        [int]$CacheHoras = 12
    )
    $os = Get-DSOSTag
    $known = if ($os.Major -eq '11.0') { '25h2', '24h2', '23h2', '22h2', '21h2' } else { '22h2', '21h2', '21h1', '2009' }
    $releases = @($os.Release) + @($known | Where-Object { $_ -ne $os.Release })

    $cacheDir = Join-Path $script:Root 'cache\hp'
    if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }

    foreach ($rel in $releases) {
        $name = '{0}_64_{1}.{2}' -f $PlataformaId, $os.Major, $rel
        $cab  = Join-Path $cacheDir "$name.cab"
        $xmlP = Join-Path $cacheDir "$name.xml"
        $url  = "https://hpia.hpcloud.hp.com/ref/$PlataformaId/$name.cab"

        $fresh = (Test-Path $xmlP) -and ((Get-Item $xmlP).LastWriteTime -gt (Get-Date).AddHours(-$CacheHoras))
        if (-not $fresh) {
            try { Invoke-DSDownload -Url $url -Destino $cab | Out-Null } catch { continue }
            $sig = Get-AuthenticodeSignature $cab
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'HP Inc') {
                Remove-Item $cab -Force; throw "El catálogo HP descargado no tiene una firma válida de HP ($($sig.Status))."
            }
            & expand.exe $cab $xmlP | Out-Null
            if (-not (Test-Path $xmlP)) { continue }
        }

        $xml = New-Object System.Xml.XmlDocument
        $xml.Load($xmlP)
        $r = $xml.ImagePal

        $sol = @{}
        foreach ($u in $r.Solutions.UpdateInfo) {
            $sol[$u.Id] = [pscustomobject]@{
                Id            = $u.Id
                Nombre        = $u.Name
                Categoria     = $u.Category
                Version       = $u.Version
                Fabricante    = $u.Vendor
                Tipo          = $u.ReleaseType
                Fecha         = $u.DateReleased
                Url           = 'https://' + ($u.Url -replace '^(https?|ftp)://', '')
                NotasUrl      = 'https://' + ($u.ReleaseNotesUrl -replace '^(https?|ftp)://', '')
                SHA256        = $u.SHA256
                TamanoMB      = [math]::Round([double]$u.Size / 1MB, 1)
                SilentInstall = $u.SilentInstall
                Descripcion   = $u.Description
            }
        }

        $devs = foreach ($d in $r.Devices.Device) {
            [pscustomobject]@{
                DeviceId = ([string]$d.DeviceId).ToUpper()
                Nombre   = $d.FriendlyName
                Version  = $d.DriverVersion
                SoftPaqs = @($d.Solutions.UpdateInfo | ForEach-Object { $_.IdRef })
            }
        }

        return [pscustomobject]@{
            PlataformaId = $PlataformaId
            Modelos      = $r.SystemInfo.System.ProductName
            SO           = "$($os.Major) $rel"
            Url          = $url
            BIOSVersion  = $r.SystemInfo.System.BiosVersion2
            BIOSFecha    = $r.SystemInfo.System.BiosDate
            Soluciones   = $sol
            Dispositivos = @($devs)
        }
    }
    throw "HP no publica catálogo para la plataforma $PlataformaId con Windows $($os.Major)."
}

function Compare-DSHPDrivers {
    <# Compara cada dispositivo instalado con la versión que HP publica para él #>
    param([Parameter(Mandatory)]$Catalogo)

    $porHw = @{}
    foreach ($d in $Catalogo.Dispositivos) {
        if (-not $porHw.ContainsKey($d.DeviceId)) { $porHw[$d.DeviceId] = New-Object System.Collections.Generic.List[object] }
        $porHw[$d.DeviceId].Add($d)
    }

    $drv = @{}
    Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.DeviceID } | ForEach-Object { $drv[$_.DeviceID.ToUpper()] = $_ }

    foreach ($e in (Get-CimInstance Win32_PnPEntity)) {
        if (-not $e.HardwareID -or -not $e.DeviceID) { continue }
        $s = $drv[$e.DeviceID.ToUpper()]
        if (-not $s -or -not $s.DriverVersion) { continue }

        foreach ($hw in $e.HardwareID) {        # del ID más específico al más general
            $k = ([string]$hw).ToUpper()
            if (-not $porHw.ContainsKey($k)) { continue }
            $cands = $porHw[$k]
            $exacto = $cands | Where-Object { (Compare-DSVersion $s.DriverVersion $_.Version) -eq 0 } | Select-Object -First 1
            if ($exacto) {
                $best = $exacto; $estado = 'AlDia'
            } else {
                $best = $cands[0]
                foreach ($c in $cands) { if ((Compare-DSVersion $c.Version $best.Version) -gt 0) { $best = $c } }
                $cmp = Compare-DSVersion $s.DriverVersion $best.Version
                $estado = if ($cmp -lt 0) { 'Actualizar' } elseif ($cmp -eq 0) { 'AlDia' } else { 'MasNuevo' }
            }
            $spId = $best.SoftPaqs | Where-Object { $Catalogo.Soluciones.ContainsKey($_) } | Select-Object -First 1
            $sp = if ($spId) { $Catalogo.Soluciones[$spId] } else { $null }
            [pscustomobject]@{
                Dispositivo      = $e.Name
                Clase            = $e.PNPClass
                VersionInstalada = $s.DriverVersion
                VersionHP        = $best.Version
                Estado           = $estado
                SoftPaq          = $spId
                Paquete          = if ($sp) { $sp.Nombre } else { $null }
                Categoria        = if ($sp) { $sp.Categoria } else { $null }
                FechaPaquete     = if ($sp) { $sp.Fecha } else { $null }
                HardwareId       = $k
            }
            break
        }
    }
}

function Get-DSHPBiosStatus {
    param([Parameter(Mandatory)]$Catalogo)
    $inst = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    $num  = { param($s) if ($s -match 'Ver\.?\s*([\d\.]+)') { $Matches[1] } else { $s } }
    $vi = & $num $inst; $vc = & $num $Catalogo.BIOSVersion
    $cmp = Compare-DSVersion $vi $vc
    $sp = $Catalogo.Soluciones.Values | Where-Object { $_.Categoria -match '^BIOS' } | Select-Object -First 1
    [pscustomobject]@{
        Instalada  = $inst
        Disponible = $Catalogo.BIOSVersion
        FechaHP    = $Catalogo.BIOSFecha
        Estado     = if ($cmp -lt 0) { 'Actualizar' } elseif ($cmp -eq 0) { 'AlDia' } else { 'MasNuevo' }
        SoftPaq    = $sp
    }
}

function Get-DSHPUpdates {
    <# Lista de SoftPaqs recomendados (agrupa varios dispositivos por paquete) #>
    param([Parameter(Mandatory)]$Catalogo, $Comparacion, $Bios)
    if (-not $Comparacion) { $Comparacion = @(Compare-DSHPDrivers -Catalogo $Catalogo) }
    if (-not $Bios) { $Bios = Get-DSHPBiosStatus -Catalogo $Catalogo }

    $out = New-Object System.Collections.Generic.List[object]
    foreach ($g in ($Comparacion | Where-Object { $_.Estado -eq 'Actualizar' -and $_.SoftPaq } | Group-Object SoftPaq)) {
        $sp = $Catalogo.Soluciones[$g.Name]
        $out.Add([pscustomobject]@{
            SoftPaq      = $sp
            Motivo       = 'Driver'
            Dispositivos = @($g.Group | ForEach-Object { '{0} ({1} -> {2})' -f $_.Dispositivo, $_.VersionInstalada, $_.VersionHP } | Select-Object -Unique)
        })
    }
    if ($Bios.Estado -eq 'Actualizar' -and $Bios.SoftPaq) {
        $out.Add([pscustomobject]@{
            SoftPaq      = $Bios.SoftPaq
            Motivo       = 'BIOS'
            Dispositivos = @("BIOS ($($Bios.Instalada) -> $($Bios.Disponible))")
        })
    }
    $out
}

function Save-DSSoftPaq {
    <# Descarga un SoftPaq, sus notas, y valida SHA256 + firma de HP #>
    param([Parameter(Mandatory)]$SoftPaq, [string]$Carpeta = (Join-Path $script:Root 'descargas\HP'))
    $exe = Join-Path $Carpeta "$($SoftPaq.Id).exe"
    if (Test-Path $exe) {
        $t = Test-DSFileTrust -Archivo $exe -Sha256 $SoftPaq.SHA256 -FirmantePatron 'HP Inc|Hewlett'
        if ($t.Confiable) { return $t }
        Remove-Item $exe -Force
    }
    Invoke-DSDownload -Url $SoftPaq.Url -Destino $exe | Out-Null
    try { Invoke-DSDownload -Url $SoftPaq.NotasUrl -Destino (Join-Path $Carpeta "$($SoftPaq.Id).html") | Out-Null } catch {}
    $t = Test-DSFileTrust -Archivo $exe -Sha256 $SoftPaq.SHA256 -FirmantePatron 'HP Inc|Hewlett'
    if (-not $t.Confiable) {
        Remove-Item $exe -Force
        throw "Validación fallida para $($SoftPaq.Id) (hash: $($t.HashOk), firma: $($t.EstadoFirma) $($t.Firmante)). Archivo eliminado."
    }
    $t
}

function Install-DSSoftPaq {
    <# Instala un SoftPaq en modo silencioso. Los BIOS se excluyen a propósito. #>
    param([Parameter(Mandatory)]$SoftPaq, [string]$Carpeta = (Join-Path $script:Root 'descargas\HP'))
    Assert-DSAdmin
    if ($SoftPaq.Categoria -match 'BIOS|Firmware') {
        throw "$($SoftPaq.Id) es BIOS/firmware: por seguridad se instala manualmente (conectado a corriente, BitLocker suspendido)."
    }
    $t = Save-DSSoftPaq -SoftPaq $SoftPaq -Carpeta $Carpeta
    $p = Start-Process -FilePath $t.Archivo -ArgumentList '-s' -Wait -PassThru
    [pscustomobject]@{
        SoftPaq   = $SoftPaq.Id
        Nombre    = $SoftPaq.Nombre
        Codigo    = $p.ExitCode
        Resultado = switch ($p.ExitCode) { 0 { 'Instalado' } 3010 { 'Instalado (requiere reiniciar)' } 1641 { 'Instalado (reiniciando)' } default { "Revisar (código $($p.ExitCode))" } }
    }
}

# ---------------------------------------------------------------------------
# Windows Update: descargar e instalar drivers seleccionados
# ---------------------------------------------------------------------------
function Install-DSWindowsUpdateDrivers {
    param([Parameter(Mandatory)][string[]]$UpdateIds)
    Assert-DSAdmin
    $session  = New-Object -ComObject Microsoft.Update.Session
    $session.ClientApplicationID = 'DriverScout'
    $res = $session.CreateUpdateSearcher().Search("IsInstalled=0 and Type='Driver' and IsHidden=0")

    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $res.Updates) {
        if ($UpdateIds -contains $u.Identity.UpdateID) {
            if (-not $u.EulaAccepted) { $u.AcceptEula() }
            [void]$coll.Add($u)
        }
    }
    if ($coll.Count -eq 0) { throw 'Las actualizaciones seleccionadas ya no están disponibles.' }

    $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
    $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
    $r = $inst.Install()

    $codes = @{ 0 = 'No iniciado'; 1 = 'En progreso'; 2 = 'Instalado'; 3 = 'Instalado con errores'; 4 = 'Falló'; 5 = 'Cancelado' }
    for ($i = 0; $i -lt $coll.Count; $i++) {
        $ur = $r.GetUpdateResult($i)
        [pscustomobject]@{
            Titulo    = $coll.Item($i).Title
            Resultado = $codes[[int]$ur.ResultCode]
            Reiniciar = [bool]$ur.RebootRequired
        }
    }
}

# ---------------------------------------------------------------------------
# Visual C++ Redistributable: comparar con la última versión oficial
# ---------------------------------------------------------------------------
function Get-DSVCRedistStatus {
    param([string]$Carpeta = (Join-Path $script:Root 'descargas\Microsoft'))
    $apps = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                             'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
            Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -match 'Visual C\+\+ (v14|2015|2017|2019|2022).*Redistributable' }

    foreach ($arch in 'x64', 'x86') {
        $inst = $apps | Where-Object { $_.DisplayName -match $arch } |
                Sort-Object { [version]($_.DisplayVersion -replace '[^\d\.]', '') } -Descending | Select-Object -First 1
        $file = Join-Path $Carpeta "vc_redist.$arch.exe"
        Invoke-DSDownload -Url "https://aka.ms/vc14/vc_redist.$arch.exe" -Destino $file | Out-Null
        $t = Test-DSFileTrust -Archivo $file -FirmantePatron '^Microsoft Corporation$'
        if (-not $t.Confiable) { Remove-Item $file -Force; throw "vc_redist.$arch.exe no tiene firma válida de Microsoft." }
        $ultima = (Get-Item $file).VersionInfo.ProductVersion
        $vi = if ($inst) { $inst.DisplayVersion } else { $null }
        [pscustomobject]@{
            Arquitectura = $arch
            Instalada    = if ($vi) { $vi } else { '-' }
            Ultima       = $ultima
            Estado       = if (-not $vi) { 'FALTANTE' } elseif ((Compare-DSVersion $vi $ultima) -lt 0) { 'Actualizar' } else { 'AlDia' }
            Archivo      = $file
        }
    }
}

function Install-DSVCRedist {
    param([Parameter(Mandatory)][string]$Archivo)
    Assert-DSAdmin
    $p = Start-Process -FilePath $Archivo -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
    switch ($p.ExitCode) { 0 { 'Instalado' } 3010 { 'Instalado (requiere reiniciar)' } 1638 { 'Ya hay una versión igual o más nueva' } default { "Código $($p.ExitCode)" } }
}

# ---------------------------------------------------------------------------
# Kit de rescate: exporta drivers instalados para reinstalar SIN internet
# ---------------------------------------------------------------------------
function New-DSRescueKit {
    param(
        [Parameter(Mandatory)][string]$Destino,
        [ValidateSet('Red', 'Terceros')][string]$Alcance = 'Red',
        [switch]$IncluirHerramienta
    )
    Assert-DSAdmin
    $cs = Get-CimInstance Win32_ComputerSystem
    $modelo = ($cs.Model -replace '[^\w\-]+', '_').Trim('_')
    $kit = Join-Path $Destino ("DriverScout_Kit_{0}_{1}" -f $modelo, (Get-Date -Format 'yyyyMMdd'))
    $drvDir = Join-Path $kit 'drivers'
    New-Item -ItemType Directory -Path $drvDir -Force | Out-Null

    # Solo drivers de terceros (oemNN.inf); los de Microsoft ya vienen con Windows
    $lista = Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.InfName -like 'oem*.inf' -and $_.DeviceName }
    if ($Alcance -eq 'Red') { $lista = $lista | Where-Object { @('NET', 'BLUETOOTH') -contains ([string]$_.DeviceClass).ToUpper() } }
    $lista = $lista | Sort-Object InfName -Unique

    $res = foreach ($d in $lista) {
        $carp = ('{0}_{1}' -f $d.DeviceClass, $d.DeviceName) -replace '[^\w\-\.]+', '_'
        if ($carp.Length -gt 60) { $carp = $carp.Substring(0, 60) }
        $out = Join-Path $drvDir $carp
        New-Item -ItemType Directory -Path $out -Force | Out-Null
        & pnputil.exe /export-driver $d.InfName $out | Out-Null
        [pscustomobject]@{
            Dispositivo = $d.DeviceName; Clase = $d.DeviceClass; Version = $d.DriverVersion
            Proveedor = $d.DriverProviderName; Inf = $d.InfName; Carpeta = $carp
            Exportado = ($LASTEXITCODE -eq 0)
        }
    }

    $cmd = @(
        '@echo off'
        'REM Kit de rescate generado por DriverScout'
        'net session >nul 2>&1'
        'if errorlevel 1 ( echo Ejecuta este archivo como Administrador [clic derecho - Ejecutar como administrador]. & pause & exit /b 1 )'
        'echo Instalando drivers del kit...'
        'pnputil /add-driver "%~dp0drivers\*.inf" /subdirs /install'
        'echo.'
        'echo Listo. Si algun dispositivo sigue sin funcionar, reinicia el equipo.'
        'pause'
    )
    Set-Content -Path (Join-Path $kit 'INSTALAR_DRIVERS.cmd') -Value $cmd -Encoding ASCII

    $leeme = @(
        'KIT DE RESCATE - DriverScout'
        '============================'
        "Equipo : $($cs.Manufacturer) $($cs.Model)"
        "Fecha  : $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
        "Alcance: $Alcance"
        ''
        'USO (tras reinstalar Windows, sin internet):'
        '  1. Conecta esta USB.'
        '  2. Clic derecho en INSTALAR_DRIVERS.cmd > Ejecutar como administrador.'
        ''
        'DRIVERS INCLUIDOS:'
    ) + ($res | ForEach-Object { '  [{0}] {1}  v{2}' -f $(if ($_.Exportado) { 'OK' } else { 'ERROR' }), $_.Dispositivo, $_.Version })
    Set-Content -Path (Join-Path $kit 'LEEME.txt') -Value $leeme -Encoding UTF8
    $res | Export-Csv (Join-Path $kit 'drivers.csv') -NoTypeInformation -Encoding UTF8

    if ($IncluirHerramienta) {
        $tool = Join-Path $kit 'DriverScout'
        New-Item -ItemType Directory -Path $tool -Force | Out-Null
        Copy-Item (Join-Path $script:Root 'powershell') $tool -Recurse -Force
        Copy-Item (Join-Path $script:Root 'DriverScout.cmd') $tool -Force
    }

    [pscustomobject]@{ Carpeta = $kit; Drivers = @($res) }
}

# ---------------------------------------------------------------------------
# Limpieza de caché: DriverStore (versiones viejas/sin uso) + temporales
# ---------------------------------------------------------------------------
function Get-DSDriverStoreCache {
    <#
        Lista los paquetes oemNN.inf guardados en Windows DriverStore que NO están
        en uso por ningún dispositivo activo:
          - Obsoleto: existe una versión más nueva del mismo .inf actualmente en uso
                      (sobrante de una actualización -> seguro de eliminar)
          - SinUso  : ningún dispositivo conectado lo usa ahora (puede ser un periférico
                      desconectado -> opcional, desmarcado por defecto)
    #>
    $activos = @{}
    Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.InfName -like 'oem*.inf' } | ForEach-Object {
        $activos[$_.InfName.ToLower()] = $_
    }

    $lines = & pnputil.exe /enum-drivers 2>$null
    $items = New-Object System.Collections.Generic.List[object]
    $cur = $null
    $fieldIdx = 0

    foreach ($raw in $lines) {
        $line = [string]$raw
        if ($line -notmatch '^\s*[^:]+:\s*(.+)$') {
            if ($cur -and $cur.InfPublicado) { $items.Add([pscustomobject]$cur); $cur = $null }
            continue
        }
        $val = $Matches[1].Trim()
        if ($val -match '^oem\d+\.inf$') {
            if ($cur -and $cur.InfPublicado) { $items.Add([pscustomobject]$cur) }
            $cur = [ordered]@{ InfPublicado = $val.ToLower(); NombreOriginal = ''; Proveedor = ''; Clase = ''; Fecha = ''; Version = '' }
            $fieldIdx = 1
            continue
        }
        if (-not $cur) { continue }
        $fieldIdx++
        switch ($fieldIdx) {
            2 { $cur.NombreOriginal = $val.ToLower() }
            3 { $cur.Proveedor = $val }
            4 { $cur.Clase = $val }
            default {
                if (-not $cur.Version -and $val -match '^(\d{2}/\d{2}/\d{4})\s+([\d\.]+)') {
                    $cur.Fecha = $Matches[1]
                    $cur.Version = $Matches[2]
                }
            }
        }
    }
    if ($cur -and $cur.InfPublicado) { $items.Add([pscustomobject]$cur) }

    # Mapear qué NombreOriginal tiene ya una versión activa en uso
    $activosPorOrig = @{}
    foreach ($it in $items) {
        if ($activos.ContainsKey($it.InfPublicado)) {
            $orig = $it.NombreOriginal
            if (-not $activosPorOrig.ContainsKey($orig) -or (Compare-DSVersion $it.Version $activosPorOrig[$orig]) -gt 0) {
                $activosPorOrig[$orig] = $it.Version
            }
        }
    }

    # Estimar tamaño en DriverStore\FileRepository por prefijo de .inf
    $repo = Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository'
    $sizeByOrig = @{}
    if (Test-Path $repo) {
        $byInf = @{}
        foreach ($dir in (Get-ChildItem $repo -Directory -ErrorAction SilentlyContinue)) {
            if ($dir.Name -match '^([^_]+\.inf)_') {
                $k = $Matches[1].ToLower()
                if (-not $byInf.ContainsKey($k)) { $byInf[$k] = New-Object System.Collections.Generic.List[string] }
                $byInf[$k].Add($dir.FullName)
            }
        }
        foreach ($k in $byInf.Keys) {
            if ($items | Where-Object { $_.NombreOriginal -eq $k -and -not $activos.ContainsKey($_.InfPublicado) } | Select-Object -First 1) {
                $bytes = 0L
                foreach ($p in $byInf[$k]) {
                    $m = Get-ChildItem $p -File -Recurse -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
                    if ($m.Sum) { $bytes += [int64]$m.Sum }
                }
                $sizeByOrig[$k] = [math]::Round(($bytes / [math]::Max(1, $byInf[$k].Count)) / 1MB, 2)
            }
        }
    }

    foreach ($it in $items) {
        if ($activos.ContainsKey($it.InfPublicado)) { continue }
        $vActiva = $activosPorOrig[$it.NombreOriginal]
        $estado = if ($vActiva) { 'Obsoleto' } else { 'SinUso' }
        [pscustomobject]@{
            InfPublicado   = $it.InfPublicado
            NombreOriginal = $it.NombreOriginal
            Proveedor      = $it.Proveedor
            Clase          = $it.Clase
            Version        = $it.Version
            Fecha          = $it.Fecha
            VersionActiva  = if ($vActiva) { $vActiva } else { '-' }
            Estado         = $estado
            TamanoMB       = if ($sizeByOrig.ContainsKey($it.NombreOriginal)) { $sizeByOrig[$it.NombreOriginal] } else { 0.0 }
        }
    }
}

function Remove-DSDriverStorePackages {
    <# Elimina paquetes oemNN.inf usando pnputil SIN /force (Windows impide borrar drivers en uso) #>
    param([Parameter(Mandatory)][string[]]$InfNames)
    Assert-DSAdmin
    foreach ($inf in $InfNames) {
        if ($inf -notmatch '^oem\d+\.inf$') {
            [pscustomobject]@{ Inf = $inf; Exito = $false; Resultado = 'Nombre INF no válido (solo se permiten oemNN.inf)' }
            continue
        }
        $out = & pnputil.exe /delete-driver $inf 2>&1
        $ok = ($LASTEXITCODE -eq 0)
        $msg = if ($ok) { 'Eliminado del DriverStore' } else { ($out | Where-Object { $_ } | Select-Object -Last 1) -as [string] }
        [pscustomobject]@{ Inf = $inf; Exito = $ok; Resultado = $msg }
    }
}

function Get-DSTempCacheTargets {
    @(
        [pscustomobject]@{ Id = 'SWSetup';     Admin = $true;  Nombre = 'Instaladores extraídos de HP (C:\SWSetup)';             Ruta = 'C:\SWSetup' },
        [pscustomobject]@{ Id = 'AMD';         Admin = $true;  Nombre = 'Instaladores extraídos de AMD (C:\AMD)';                Ruta = 'C:\AMD' },
        [pscustomobject]@{ Id = 'NVIDIA';      Admin = $true;  Nombre = 'Instaladores extraídos de NVIDIA (C:\NVIDIA)';          Ruta = 'C:\NVIDIA' },
        [pscustomobject]@{ Id = 'DellDrivers'; Admin = $true;  Nombre = 'Instaladores extraídos de Dell (C:\Dell\Drivers)';      Ruta = 'C:\Dell\Drivers' },
        [pscustomobject]@{ Id = 'LenovoDrv';   Admin = $true;  Nombre = 'Instaladores extraídos Lenovo/Genéricos (C:\DRIVERS)';  Ruta = 'C:\DRIVERS' },
        [pscustomobject]@{ Id = 'IntelDrv';    Admin = $true;  Nombre = 'Instaladores extraídos de Intel (C:\Intel\Drivers)';    Ruta = 'C:\Intel\Drivers' },
        [pscustomobject]@{ Id = 'Descargas';   Admin = $false; Nombre = 'Descargas de DriverScout (instaladores ya usados)';     Ruta = (Join-Path $script:Root 'descargas') }
    )
}

function Get-DSTempInstallerCache {
    <# Detecta carpetas temporales de instaladores de fabricantes y descargas de DriverScout #>
    foreach ($t in (Get-DSTempCacheTargets)) {
        if (-not (Test-Path $t.Ruta)) { continue }
        $files = @(Get-ChildItem $t.Ruta -File -Recurse -ErrorAction SilentlyContinue)
        if ($files.Count -eq 0) { continue }
        $mb = [math]::Round((($files | Measure-Object -Property Length -Sum).Sum) / 1MB, 1)
        [pscustomobject]@{
            Id       = $t.Id
            Nombre   = $t.Nombre
            Ruta     = $t.Ruta
            Archivos = $files.Count
            TamanoMB = $mb
        }
    }
}

function Clear-DSTempInstallerCache {
    param([Parameter(Mandatory)][string[]]$Ids)
    $map = @{}
    foreach ($t in (Get-DSTempCacheTargets)) { $map[$t.Id] = $t }

    foreach ($id in $Ids) {
        if (-not $map.ContainsKey($id)) { continue }
        $t = $map[$id]
        $ruta = $t.Ruta
        if (-not (Test-Path $ruta)) {
            [pscustomobject]@{ Id = $id; Exito = $true; Resultado = 'Ya estaba limpio' }
            continue
        }
        if ($t.Admin) { Assert-DSAdmin }
        try {
            Get-ChildItem $ruta -Force -ErrorAction Stop | Remove-Item -Recurse -Force -ErrorAction Stop
            [pscustomobject]@{ Id = $id; Exito = $true; Resultado = "Limpiado ($ruta)" }
        } catch {
            [pscustomobject]@{ Id = $id; Exito = $false; Resultado = $_.Exception.Message }
        }
    }
}

# ---------------------------------------------------------------------------
# Dell: catálogo oficial Dell Command | Update (downloads.dell.com/catalog/CatalogPC.cab)
# ---------------------------------------------------------------------------
function Get-DSDellUpdates {
    param(
        [string]$SystemId,
        [string]$Modelo,
        [int]$CacheHoras = 24
    )
    if (-not $SystemId -and -not $Modelo) {
        $cs = Get-CimInstance Win32_ComputerSystem
        $SystemId = [string]$cs.SystemSKUNumber
        $Modelo   = [string]$cs.Model
    }
    $sysIdNorm = ([string]$SystemId).Trim().ToUpper()
    $modNorm   = ([string]$Modelo).Trim()

    $cacheDir = Join-Path $script:Root 'cache\dell'
    if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }
    $cab  = Join-Path $cacheDir 'CatalogPC.cab'
    $xmlP = Join-Path $cacheDir 'CatalogPC.xml'
    $url  = 'https://downloads.dell.com/catalog/CatalogPC.cab'

    $fresh = (Test-Path $xmlP) -and ((Get-Item $xmlP).LastWriteTime -gt (Get-Date).AddHours(-$CacheHoras))
    if (-not $fresh) {
        Invoke-DSDownload -Url $url -Destino $cab | Out-Null
        $sig = Get-AuthenticodeSignature $cab
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Dell') {
            Remove-Item $cab -Force; throw "El catálogo Dell descargado no tiene una firma válida de Dell ($($sig.Status))."
        }
        & expand.exe $cab $xmlP | Out-Null
        if (-not (Test-Path $xmlP)) { throw 'No se pudo extraer CatalogPC.xml del catálogo Dell.' }
    }

    # Mapa de drivers PCI instalados (VEN_xxxx&DEV_xxxx -> versión) para detectar qué ya está al día
    $instPorVenDev = @{}
    $instBios = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
    Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.HardWareID -and $_.DriverVersion } | ForEach-Object {
        if ($_.HardWareID -match 'VEN_([0-9A-Fa-f]{4})&DEV_([0-9A-Fa-f]{4})') {
            $k = "$($Matches[1].ToUpper()):$($Matches[2].ToUpper())"
            $instPorVenDev[$k] = [pscustomobject]@{ Nombre = $_.DeviceName; Version = $_.DriverVersion }
        }
    }

    $updates = New-Object System.Collections.Generic.List[object]
    $readerSettings = New-Object System.Xml.XmlReaderSettings
    $readerSettings.IgnoreWhitespace = $true
    $xr = [System.Xml.XmlReader]::Create($xmlP, $readerSettings)
    try {
        while ($xr.Read()) {
            if ($xr.NodeType -ne [System.Xml.XmlNodeType]::Element -or $xr.Name -ne 'SoftwareComponent') { continue }
            $sub = $xr.ReadOuterXml()
            # Filtro rápido por texto antes de parsear XML completo (hace el escaneo 10x más rápido)
            $matchSys = $false
            if ($sysIdNorm -and $sub.IndexOf("systemID=""$sysIdNorm""", [StringComparison]::OrdinalIgnoreCase) -ge 0) { $matchSys = $true }
            elseif ($modNorm -and $sub.IndexOf($modNorm, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $matchSys = $true }
            if (-not $matchSys) { continue }

            $doc = New-Object System.Xml.XmlDocument
            $doc.LoadXml($sub)
            $sc = $doc.SoftwareComponent
            $type = [string]$sc.ComponentType.value
            if ($type -notin 'DRVR', 'BIOS', 'FRMW') { continue }

            $pkgId = [string]$sc.packageID
            $ver   = [string]$sc.vendorVersion
            $name  = ([string]$sc.Name.Display.'#cdata-section')
            if (-not $name) { $name = [string]$sc.Name.Display.InnerText }
            $cat   = [string]$sc.Category.Display.InnerText
            $relPath = ([string]$sc.path).TrimStart('/')
            $dlUrl = "https://downloads.dell.com/$relPath"
            $sizeMB = [math]::Round(([double]$sc.size) / 1MB, 1)
            $motivo = if ($type -eq 'BIOS') { 'BIOS' } elseif ($type -eq 'FRMW') { 'Firmware' } else { 'Driver' }

            # Verificar si coincide con algún dispositivo PCI instalado y si ya está al día
            $dispMatch = New-Object System.Collections.Generic.List[string]
            $yaAlDia = $false
            foreach ($pci in $sc.SelectNodes('.//PCIInfo')) {
                $ven = ([string]$pci.vendorID).ToUpper()
                $dev = ([string]$pci.deviceID).ToUpper()
                if ($ven -and $dev) {
                    $k = "${ven}:${dev}"
                    if ($instPorVenDev.ContainsKey($k)) {
                        $inst = $instPorVenDev[$k]
                        $cmp = Compare-DSVersion $inst.Version $ver
                        if ($cmp -ge 0) { $yaAlDia = $true }
                        $dispMatch.Add("$($inst.Nombre) ($($inst.Version) -> $ver)")
                    }
                }
            }
            if ($yaAlDia) { continue }
            if ($motivo -eq 'BIOS' -and $instBios -and (Compare-DSVersion $instBios $ver) -ge 0) { continue }

            $dispTexto = if ($dispMatch.Count -gt 0) { ($dispMatch | Select-Object -Unique) -join '; ' } else { "$cat · Paquete oficial Dell para $Modelo" }
            $updates.Add([pscustomobject]@{
                Id                = $pkgId
                Marca             = 'Dell'
                Nombre            = $name
                Version           = $ver
                Fecha             = [string]$sc.releaseDate
                TamanoMB          = $sizeMB
                Motivo            = $motivo
                Categoria         = $cat
                Url               = $dlUrl
                SHA256            = $null
                MD5               = [string]$sc.hashMD5
                DispositivosTexto = $dispTexto
            })
        }
    } finally { $xr.Dispose() }

    # Deduplicar por Id tomando la versión más reciente
    $dedup = @($updates | Group-Object Id | ForEach-Object { $_.Group | Select-Object -First 1 })
    [pscustomobject]@{
        Marca           = 'Dell'
        PlataformaId    = if ($sysIdNorm) { $sysIdNorm } else { $modNorm }
        SO              = (Get-DSOSTag).Major
        Modelos         = $modNorm
        BiosInstalada   = $instBios
        BiosDisponible  = ($dedup | Where-Object Motivo -eq 'BIOS' | Select-Object -First 1).Version
        Actualizaciones = $dedup
    }
}

# ---------------------------------------------------------------------------
# Lenovo: catálogo oficial Lenovo System Update (download.lenovo.com/catalog)
# ---------------------------------------------------------------------------
function Get-DSLenovoUpdates {
    param(
        [string]$MachineType,
        [int]$CacheHoras = 12
    )
    $cs = Get-CimInstance Win32_ComputerSystem
    if (-not $MachineType) {
        $m = ([string]$cs.Model).Trim()
        if ($m.Length -ge 4) { $MachineType = $m.Substring(0, 4).ToUpper() }
    }
    if (-not $MachineType) { throw 'No se pudo determinar el Machine Type de Lenovo (primeros 4 caracteres del modelo).' }

    $osTag = if ((Get-DSOSTag).Major -eq '11.0') { 'Win11' } else { 'Win10' }
    $cacheDir = Join-Path $script:Root "cache\lenovo\$MachineType"
    if (-not (Test-Path $cacheDir)) { New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null }

    $catFile = Join-Path $cacheDir "${MachineType}_${osTag}.xml"
    $catUrl  = "https://download.lenovo.com/catalog/${MachineType}_${osTag}.xml"
    $fresh = (Test-Path $catFile) -and ((Get-Item $catFile).LastWriteTime -gt (Get-Date).AddHours(-$CacheHoras))
    if (-not $fresh) {
        try { Invoke-DSDownload -Url $catUrl -Destino $catFile | Out-Null }
        catch {
            if ($osTag -eq 'Win11') {
                $osTag = 'Win10'
                $catFile = Join-Path $cacheDir "${MachineType}_Win10.xml"
                $catUrl  = "https://download.lenovo.com/catalog/${MachineType}_Win10.xml"
                Invoke-DSDownload -Url $catUrl -Destino $catFile | Out-Null
            } else { throw }
        }
    }

    $catXml = New-Object System.Xml.XmlDocument
    $catXml.Load($catFile)

    # Mapa de Hardware IDs instalados para comparar versiones
    $instHw = @{}
    Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.HardWareID -and $_.DriverVersion } | ForEach-Object {
        $instHw[$_.HardWareID.ToUpper()] = [pscustomobject]@{ Nombre = $_.DeviceName; Version = $_.DriverVersion }
    }

    $updates = New-Object System.Collections.Generic.List[object]
    foreach ($pkg in $catXml.packages.package) {
        $loc = [string]$pkg.location
        if (-not $loc) { continue }
        $cat = [string]$pkg.category
        $leaf = Split-Path $loc -Leaf
        $descFile = Join-Path $cacheDir $leaf
        if (-not (Test-Path $descFile)) {
            try { Invoke-DSDownload -Url $loc -Destino $descFile | Out-Null } catch { continue }
        }

        try {
            $dXml = New-Object System.Xml.XmlDocument
            $dXml.Load($descFile)
            $p = $dXml.Package
            if (-not $p -or $p.hide -eq 'True') { continue }

            $fileNode = $p.Files.Installer.File | Select-Object -First 1
            if (-not $fileNode -or -not $fileNode.Name) { continue }

            $baseUrl = $loc.Substring(0, $loc.LastIndexOf('/') + 1)
            $exeName = [string]$fileNode.Name
            $dlUrl   = "$baseUrl$exeName"
            $sha256  = [string]$fileNode.CRC
            $sizeMB  = [math]::Round(([double]$fileNode.Size) / 1MB, 1)
            $ver     = [string]$p.version
            $title   = [string]($p.Title.Desc | Where-Object { $_.id -eq 'EN' } | Select-Object -First 1).InnerText
            if (-not $title) { $title = [string]$p.Title.Desc[0].InnerText }

            $motivo = if ($cat -match 'BIOS|UEFI') { 'BIOS' } elseif ($cat -match 'Firmware') { 'Firmware' } else { 'Driver' }

            # Comparar PnP IDs si existen
            $dispMatch = New-Object System.Collections.Generic.List[string]
            $yaAlDia = $false
            foreach ($hwNode in $p.SelectNodes('.//_PnPID | .//HardwareID')) {
                $hw = ([string]$hwNode.InnerText).Trim().ToUpper()
                if (-not $hw) { continue }
                foreach ($k in $instHw.Keys) {
                    if ($k.StartsWith($hw)) {
                        $inst = $instHw[$k]
                        if ((Compare-DSVersion $inst.Version $ver) -ge 0) { $yaAlDia = $true }
                        $dispMatch.Add("$($inst.Nombre) ($($inst.Version) -> $ver)")
                    }
                }
            }
            if ($yaAlDia) { continue }

            $updates.Add([pscustomobject]@{
                Id                = [string]$p.id
                Marca             = 'Lenovo'
                Nombre            = $title
                Version           = $ver
                Fecha             = [string]$p.ReleaseDate
                TamanoMB          = $sizeMB
                Motivo            = $motivo
                Categoria         = $cat
                Url               = $dlUrl
                SHA256            = $sha256
                MD5               = $null
                DispositivosTexto = if ($dispMatch.Count -gt 0) { ($dispMatch | Select-Object -Unique) -join '; ' } else { "$cat · Paquete oficial Lenovo ($MachineType)" }
            })
        } catch { continue }
    }

    $arr = $updates.ToArray()
    $biosDisp = ($arr | Where-Object { $_.Motivo -eq 'BIOS' } | Select-Object -First 1)
    [pscustomobject]@{
        Marca           = 'Lenovo'
        PlataformaId    = $MachineType
        SO              = $osTag
        Modelos         = "$MachineType ($($cs.Model))"
        BiosInstalada   = (Get-CimInstance Win32_BIOS).SMBIOSBIOSVersion
        BiosDisponible  = if ($biosDisp) { $biosDisp.Version } else { $null }
        Actualizaciones = $arr
    }
}

# ---------------------------------------------------------------------------
# Interfaz unificada de fabricante (HP / Dell / Lenovo)
# ---------------------------------------------------------------------------
function Get-DSVendorCatalogUpdates {
    param([string]$Marca, [string]$PlataformaId, [string]$Modelo)
    if (-not $Marca) {
        $cs = Get-CimInstance Win32_ComputerSystem
        $fab = [string]$cs.Manufacturer
        $Marca = if ($fab -match '^(HP|Hewlett)') { 'HP' }
                 elseif ($fab -match 'Dell')      { 'Dell' }
                 elseif ($fab -match 'Lenovo')    { 'Lenovo' }
                 else                             { 'Otro' }
        if (-not $Modelo) { $Modelo = [string]$cs.Model }
        if (-not $PlataformaId) {
            $PlataformaId = if ($Marca -eq 'HP')     { [string](Get-CimInstance Win32_BaseBoard).Product }
                            elseif ($Marca -eq 'Dell') { [string]$cs.SystemSKUNumber }
                            elseif ($Marca -eq 'Lenovo' -and $Modelo.Length -ge 4) { $Modelo.Substring(0, 4).ToUpper() }
                            else { '' }
        }
    }

    switch ($Marca) {
        'HP' {
            $cat  = Get-DSHPCatalog -PlataformaId $PlataformaId
            $cmp  = @(Compare-DSHPDrivers -Catalogo $cat)
            $bios = Get-DSHPBiosStatus -Catalogo $cat
            $upd  = @(Get-DSHPUpdates -Catalogo $cat -Comparacion $cmp -Bios $bios)
            [pscustomobject]@{
                Marca           = 'HP'
                PlataformaId    = $cat.PlataformaId
                SO              = $cat.SO
                Modelos         = $cat.Modelos
                BiosInstalada   = $bios.Instalada
                BiosDisponible  = $bios.Disponible
                BiosFecha       = $bios.FechaHP
                BiosEstado      = $bios.Estado
                Actualizaciones = @($upd | ForEach-Object {
                    [pscustomobject]@{
                        Id                = $_.SoftPaq.Id
                        Marca             = 'HP'
                        Nombre            = $_.SoftPaq.Nombre
                        Version           = $_.SoftPaq.Version
                        Fecha             = $_.SoftPaq.Fecha
                        TamanoMB          = $_.SoftPaq.TamanoMB
                        Motivo            = $_.Motivo
                        Categoria         = $_.SoftPaq.Categoria
                        Url               = $_.SoftPaq.Url
                        SHA256            = $_.SoftPaq.SHA256
                        MD5               = $null
                        DispositivosTexto = ($_.Dispositivos -join '; ')
                    }
                })
            }
        }
        'Dell'   { Get-DSDellUpdates -SystemId $PlataformaId -Modelo $Modelo }
        'Lenovo' { Get-DSLenovoUpdates -MachineType $PlataformaId }
        default  { throw "Marca '$Marca' sin catálogo directo integrado aún (usa Windows Update y Microsoft VC++)." }
    }
}

function Save-DSVendorPackage {
    param([Parameter(Mandatory)]$Paquete, [string]$Carpeta)
    $marca = if ($Paquete.Marca) { $Paquete.Marca } else { 'Vendor' }
    if (-not $Carpeta) { $Carpeta = Join-Path $script:Root "descargas\$marca" }
    $fileName = if ($Paquete.Url) { Split-Path ($Paquete.Url -replace '\?.*$', '') -Leaf } else { "$($Paquete.Id).exe" }
    $dest = Join-Path $Carpeta $fileName
    $firmante = switch ($marca) {
        'HP'     { 'HP Inc|Hewlett' }
        'Dell'   { 'Dell' }
        'Lenovo' { 'Lenovo' }
        default  { $null }
    }
    if (Test-Path $dest) {
        $t = Test-DSFileTrust -Archivo $dest -Sha256 $Paquete.SHA256 -Md5 $Paquete.MD5 -FirmantePatron $firmante
        if ($t.Confiable) { return $t }
        Remove-Item $dest -Force
    }
    Invoke-DSDownload -Url $Paquete.Url -Destino $dest | Out-Null
    $t = Test-DSFileTrust -Archivo $dest -Sha256 $Paquete.SHA256 -Md5 $Paquete.MD5 -FirmantePatron $firmante
    if (-not $t.Confiable) {
        Remove-Item $dest -Force
        throw "Validación fallida para $($Paquete.Id) (hash: $($t.HashOk), firma: $($t.EstadoFirma) $($t.Firmante)). Archivo eliminado."
    }
    $t
}

function Install-DSVendorPackage {
    param([Parameter(Mandatory)]$Paquete, [string]$Carpeta)
    Assert-DSAdmin
    if ($Paquete.Motivo -in 'BIOS', 'Firmware' -or $Paquete.Categoria -match 'BIOS|Firmware') {
        throw "$($Paquete.Id) es BIOS/firmware: por seguridad se instala manualmente (conectado a corriente)."
    }
    $t = Save-DSVendorPackage -Paquete $Paquete -Carpeta $Carpeta
    $args = switch ($Paquete.Marca) {
        'HP'     { @('-s') }
        'Dell'   { @('/s') }
        'Lenovo' { @('/VERYSILENT', '/NORESTART') }
        default  { @('/s') }
    }
    $p = Start-Process -FilePath $t.Archivo -ArgumentList $args -Wait -PassThru
    [pscustomobject]@{
        Id        = $Paquete.Id
        Nombre    = $Paquete.Nombre
        Codigo    = $p.ExitCode
        Resultado = switch ($p.ExitCode) {
            0    { 'Instalado' }
            2    { 'Instalado (requiere reiniciar)' }
            3010 { 'Instalado (requiere reiniciar)' }
            1641 { 'Instalado (reiniciando)' }
            default { "Revisar (código $($p.ExitCode))" }
        }
    }
}

Export-ModuleMember -Function Compare-DSVersion, Test-DSFileTrust, New-DSRestorePoint, Invoke-DSDownload,
    Get-DSHPCatalog, Compare-DSHPDrivers, Get-DSHPBiosStatus, Get-DSHPUpdates, Save-DSSoftPaq, Install-DSSoftPaq,
    Get-DSDellUpdates, Get-DSLenovoUpdates, Get-DSVendorCatalogUpdates, Save-DSVendorPackage, Install-DSVendorPackage,
    Install-DSWindowsUpdateDrivers, Get-DSVCRedistStatus, Install-DSVCRedist, New-DSRescueKit,
    Get-DSDriverStoreCache, Remove-DSDriverStorePackages, Get-DSTempInstallerCache, Clear-DSTempInstallerCache
