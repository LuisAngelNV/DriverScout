using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using DriverScout.Desktop.Models;

namespace DriverScout.Desktop.Services;

public sealed class PowerShellBridge
{
    private const string StartMarker = "<<<DS_JSON_START>>>";
    private const string EndMarker = "<<<DS_JSON_END>>>";

    public string RootDirectory { get; }
    private readonly string _coreModule;
    private readonly string _updateModule;
    private readonly JsonSerializerOptions _jsonOptions;

    public PowerShellBridge()
    {
        RootDirectory = LocateRootDirectory();
        _coreModule = Path.Combine(RootDirectory, "powershell", "DriverScout.Core.psm1");
        _updateModule = Path.Combine(RootDirectory, "powershell", "DriverScout.Update.psm1");

        _jsonOptions = new JsonSerializerOptions
        {
            PropertyNameCaseInsensitive = true
        };
        _jsonOptions.Converters.Add(new FlexibleListConverterFactory());
    }

    public static bool IsAdministrator()
    {
        using var identity = WindowsIdentity.GetCurrent();
        var principal = new WindowsPrincipal(identity);
        return principal.IsInRole(WindowsBuiltInRole.Administrator);
    }

    public static bool RelaunchAsAdministrator(string? arguments = null)
    {
        var exePath = Environment.ProcessPath;
        if (string.IsNullOrEmpty(exePath)) return false;

        try
        {
            var psi = new ProcessStartInfo
            {
                FileName = exePath,
                Arguments = arguments ?? string.Empty,
                UseShellExecute = true,
                Verb = "runas"
            };
            Process.Start(psi);
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static string LocateRootDirectory()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        for (int i = 0; i < 8 && dir != null; i++)
        {
            if (File.Exists(Path.Combine(dir.FullName, "powershell", "DriverScout.Core.psm1")))
                return dir.FullName;
            dir = dir.Parent;
        }
        throw new FileNotFoundException("No se encontró la carpeta powershell/DriverScout.Core.psm1 junto a la aplicación.");
    }

    private async Task<T> RunJsonAsync<T>(string bodyScript, CancellationToken ct = default)
    {
        var fullScript = $@"
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Import-Module '{EscapePs(_coreModule)}' -Force -DisableNameChecking
Import-Module '{EscapePs(_updateModule)}' -Force -DisableNameChecking
$__res = & {{
{bodyScript}
}}
Write-Output '{StartMarker}'
if ($null -eq $__res) {{ Write-Output 'null' }} else {{ ConvertTo-Json -InputObject $__res -Depth 6 -Compress }}
Write-Output '{EndMarker}'
";
        var encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(fullScript));

        var psi = new ProcessStartInfo
        {
            FileName = "powershell.exe",
            Arguments = $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand {encoded}",
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8
        };

        using var proc = new Process { StartInfo = psi };
        var stdout = new StringBuilder();
        var stderr = new StringBuilder();

        proc.OutputDataReceived += (_, e) => { if (e.Data != null) stdout.AppendLine(e.Data); };
        proc.ErrorDataReceived += (_, e) => { if (e.Data != null) stderr.AppendLine(e.Data); };

        proc.Start();
        proc.BeginOutputReadLine();
        proc.BeginErrorReadLine();

        await proc.WaitForExitAsync(ct);

        var text = stdout.ToString();
        var startIdx = text.IndexOf(StartMarker, StringComparison.Ordinal);
        var endIdx = text.IndexOf(EndMarker, StringComparison.Ordinal);

        if (startIdx < 0 || endIdx <= startIdx)
        {
            var err = stderr.ToString().Trim();
            throw new InvalidOperationException(string.IsNullOrWhiteSpace(err)
                ? $"PowerShell terminó con código {proc.ExitCode} sin devolver datos."
                : err);
        }

        var json = text.Substring(startIdx + StartMarker.Length, endIdx - startIdx - StartMarker.Length).Trim();
        if (string.IsNullOrWhiteSpace(json) || json.Equals("null", StringComparison.OrdinalIgnoreCase))
        {
            if (typeof(T).IsGenericType && typeof(T).GetGenericTypeDefinition() == typeof(List<>))
                return Activator.CreateInstance<T>()!;
            throw new InvalidOperationException("El motor no devolvió datos.");
        }
        var result = JsonSerializer.Deserialize<T>(json, _jsonOptions);
        if (result == null)
            throw new InvalidOperationException("No se pudieron interpretar los datos devueltos por el motor.");
        return result;
    }

    private static string EscapePs(string s) => s.Replace("'", "''");

    public Task<FullAnalysisModel> RunFullAnalysisAsync(CancellationToken ct = default)
        => RunJsonAsync<FullAnalysisModel>("Invoke-DSFullAnalysis", ct);

    public Task<List<WindowsUpdateDriverModel>> FindWindowsUpdateDriversAsync(CancellationToken ct = default)
        => RunJsonAsync<List<WindowsUpdateDriverModel>>(@"
$d = @(Get-DSDrivers)
$wu = @(Find-DSWindowsUpdateDrivers -DriversInstalados $d)
,$wu
", ct);

    public Task<HPCheckResult> CheckVendorCatalogAsync(string marca, string? plataformaId, string? modelo, CancellationToken ct = default)
        => RunJsonAsync<HPCheckResult>($@"
Get-DSVendorCatalogUpdates -Marca '{EscapePs(marca)}' -PlataformaId '{EscapePs(plataformaId ?? "")}' -Modelo '{EscapePs(modelo ?? "")}'
", ct);

    public Task<List<ActionResultItem>> DownloadVendorPackagesAsync(IEnumerable<HPUpdateItem> packages, CancellationToken ct = default)
    {
        var json = JsonSerializer.Serialize(packages);
        var b64 = Convert.ToBase64String(Encoding.UTF8.GetBytes(json));
        return RunJsonAsync<List<ActionResultItem>>($@"
$pkgs = @([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{b64}')) | ConvertFrom-Json)
$out = foreach ($p in $pkgs) {{
    try {{
        $t = Save-DSVendorPackage -Paquete $p
        [pscustomobject]@{{ Id = $p.Id; Nombre = $p.Nombre; Resultado = ""Descargado y verificado ($($t.Firmante))""; Exito = $true; Reiniciar = $false; Archivo = $t.Archivo }}
    }} catch {{
        [pscustomobject]@{{ Id = $p.Id; Nombre = $p.Nombre; Resultado = $_.Exception.Message; Exito = $false; Reiniciar = $false; Archivo = $null }}
    }}
}}
@($out)
", ct);
    }

    public Task<List<ActionResultItem>> InstallVendorPackagesAsync(IEnumerable<HPUpdateItem> packages, CancellationToken ct = default)
    {
        var json = JsonSerializer.Serialize(packages);
        var b64 = Convert.ToBase64String(Encoding.UTF8.GetBytes(json));
        return RunJsonAsync<List<ActionResultItem>>($@"
$pkgs = @([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('{b64}')) | ConvertFrom-Json)
$null = New-DSRestorePoint
$out = foreach ($p in $pkgs) {{
    try {{
        $r = Install-DSVendorPackage -Paquete $p
        $ok = ($r.Codigo -in 0, 2, 3010, 1641)
        $reb = ($r.Codigo -in 2, 3010, 1641)
        [pscustomobject]@{{ Id = $p.Id; Nombre = $p.Nombre; Resultado = $r.Resultado; Exito = $ok; Reiniciar = $reb; Archivo = $null }}
    }} catch {{
        [pscustomobject]@{{ Id = $p.Id; Nombre = $p.Nombre; Resultado = $_.Exception.Message; Exito = $false; Reiniciar = $false; Archivo = $null }}
    }}
}}
@($out)
", ct);
    }

    public Task<List<ActionResultItem>> InstallWindowsUpdateDriversAsync(IEnumerable<string> updateIds, CancellationToken ct = default)
    {
        var idsLiteral = string.Join(",", updateIds.Select(id => $"'{EscapePs(id)}'"));
        return RunJsonAsync<List<ActionResultItem>>($@"
$null = New-DSRestorePoint
$res = @(Install-DSWindowsUpdateDrivers -UpdateIds @({idsLiteral}))
@($res | ForEach-Object {{
    [pscustomobject]@{{
        Id = ''
        Nombre = $_.Titulo
        Resultado = $_.Resultado
        Exito = ($_.Resultado -like 'Instalado*')
        Reiniciar = $_.Reiniciar
        Archivo = $null
    }}
}})
", ct);
    }

    public Task<List<VCRedistItem>> CheckVCRedistAsync(CancellationToken ct = default)
    {
        var dest = Path.Combine(RootDirectory, "descargas", "Microsoft");
        return RunJsonAsync<List<VCRedistItem>>($@"
@(Get-DSVCRedistStatus -Carpeta '{EscapePs(dest)}')
", ct);
    }

    public Task<List<ActionResultItem>> InstallVCRedistAsync(IEnumerable<string> archivos, CancellationToken ct = default)
    {
        var filesLiteral = string.Join(",", archivos.Select(f => $"'{EscapePs(f)}'"));
        return RunJsonAsync<List<ActionResultItem>>($@"
$out = foreach ($f in @({filesLiteral})) {{
    try {{
        $r = Install-DSVCRedist -Archivo $f
        [pscustomobject]@{{ Id = ''; Nombre = (Split-Path $f -Leaf); Resultado = $r; Exito = $true; Reiniciar = ($r -match 'reiniciar'); Archivo = $f }}
    }} catch {{
        [pscustomobject]@{{ Id = ''; Nombre = (Split-Path $f -Leaf); Resultado = $_.Exception.Message; Exito = $false; Reiniciar = $false; Archivo = $f }}
    }}
}}
@($out)
", ct);
    }

    public Task<RescueKitResult> CreateRescueKitAsync(string destino, string alcance, bool incluirHerramienta, CancellationToken ct = default)
    {
        var sw = incluirHerramienta ? "-IncluirHerramienta" : "";
        return RunJsonAsync<RescueKitResult>($@"
$k = New-DSRescueKit -Destino '{EscapePs(destino)}' -Alcance '{EscapePs(alcance)}' {sw}
[pscustomobject]@{{
    Carpeta    = $k.Carpeta
    Exportados = @($k.Drivers | Where-Object Exportado).Count
    Errores    = @($k.Drivers | Where-Object {{ -not $_.Exportado }}).Count
}}
", ct);
    }

    public Task<List<string>> ExportReportAsync(CancellationToken ct = default)
    {
        var reportesDir = Path.Combine(RootDirectory, "reportes");
        return RunJsonAsync<List<string>>($@"
$an = Invoke-DSFullAnalysis
$files = @(Export-DSReport -Analisis $an -Carpeta '{EscapePs(reportesDir)}')
@($files | ForEach-Object {{ $_.FullName }})
", ct);
    }

    public Task<CacheScanResult> ScanDriverCacheAsync(CancellationToken ct = default)
        => RunJsonAsync<CacheScanResult>(@"
[pscustomobject]@{
    DriverStore = @(Get-DSDriverStoreCache)
    Temporales  = @(Get-DSTempInstallerCache)
}
", ct);

    public Task<List<ActionResultItem>> CleanDriverStoreAsync(IEnumerable<string> infNames, CancellationToken ct = default)
    {
        var idsLiteral = string.Join(",", infNames.Select(id => $"'{EscapePs(id)}'"));
        return RunJsonAsync<List<ActionResultItem>>($@"
$res = @(Remove-DSDriverStorePackages -InfNames @({idsLiteral}))
@($res | ForEach-Object {{
    [pscustomobject]@{{ Id = $_.Inf; Nombre = $_.Inf; Resultado = $_.Resultado; Exito = $_.Exito; Reiniciar = $false; Archivo = $null }}
}})
", ct);
    }

    public Task<List<ActionResultItem>> CleanTempInstallersAsync(IEnumerable<string> ids, CancellationToken ct = default)
    {
        var idsLiteral = string.Join(",", ids.Select(id => $"'{EscapePs(id)}'"));
        return RunJsonAsync<List<ActionResultItem>>($@"
$res = @(Clear-DSTempInstallerCache -Ids @({idsLiteral}))
@($res | ForEach-Object {{
    [pscustomobject]@{{ Id = $_.Id; Nombre = $_.Id; Resultado = $_.Resultado; Exito = $_.Exito; Reiniciar = $false; Archivo = $null }}
}})
", ct);
    }

    public Task<HardwareHealthResult> GetHardwareHealthAsync(CancellationToken ct = default)
        => RunJsonAsync<HardwareHealthResult>("Get-DSHardwareHealth", ct);
}

/// <summary>
/// Permite deserializar JSON de PowerShell 5.1 donde una lista de 1 elemento
/// puede venir como objeto único en vez de arreglo, o null como lista vacía.
/// </summary>
file sealed class FlexibleListConverterFactory : JsonConverterFactory
{
    public override bool CanConvert(Type typeToConvert)
        => typeToConvert.IsGenericType && typeToConvert.GetGenericTypeDefinition() == typeof(List<>);

    public override JsonConverter CreateConverter(Type typeToConvert, JsonSerializerOptions options)
    {
        var itemType = typeToConvert.GetGenericArguments()[0];
        var converterType = typeof(FlexibleListConverter<>).MakeGenericType(itemType);
        return (JsonConverter)Activator.CreateInstance(converterType)!;
    }

    private sealed class FlexibleListConverter<T> : JsonConverter<List<T>>
    {
        public override List<T> Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
        {
            var list = new List<T>();
            if (reader.TokenType == JsonTokenType.Null)
                return list;

            if (reader.TokenType == JsonTokenType.StartArray)
            {
                while (reader.Read() && reader.TokenType != JsonTokenType.EndArray)
                {
                    var item = JsonSerializer.Deserialize<T>(ref reader, options);
                    if (item != null) list.Add(item);
                }
                return list;
            }

            var single = JsonSerializer.Deserialize<T>(ref reader, options);
            if (single != null) list.Add(single);
            return list;
        }

        public override void Write(Utf8JsonWriter writer, List<T> value, JsonSerializerOptions options)
            => JsonSerializer.Serialize(writer, value, options);
    }
}
