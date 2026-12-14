using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json.Serialization;

namespace DriverScout.Desktop.Models;

public sealed class MachineProfile
{
    public string FechaDeteccion { get; set; } = string.Empty;
    public SystemInfoModel Equipo { get; set; } = new();
    public string ProveedorPrincipal { get; set; } = "WindowsUpdate";
    public List<string> FuentesDisponibles { get; set; } = new();
    public string? UrlSoporteFabricante { get; set; }
    public string? UrlSoporteGpu { get; set; }
    public int TotalDrivers { get; set; }
    public int ProblemasCount { get; set; }
}

public sealed class SystemInfoModel
{
    public string? Fabricante { get; set; }
    public string? Modelo { get; set; }
    public string? NumeroSerie { get; set; }
    public string? SKU { get; set; }
    public string? PlataformaId { get; set; }
    public string? BIOSVersion { get; set; }
    public string? BIOSFecha { get; set; }
    public double? BIOSEdad { get; set; }
    public string? SistemaOp { get; set; }
    public string? VersionSO { get; set; }
    public string? BuildSO { get; set; }
    public string? Arquitectura { get; set; }
    public string? CPU { get; set; }
    public double RAM_GB { get; set; }
    public string? GPU { get; set; }
    public bool EsHP { get; set; }
    public bool EsAdmin { get; set; }
}

public sealed class NetworkAdapterModel
{
    public string? Nombre { get; set; }
    public string? Descripcion { get; set; }
    public string? Tipo { get; set; }
    public string? Estado { get; set; }
    public string? Velocidad { get; set; }
    public string? Version { get; set; }
    public string? Fecha { get; set; }
    public double? Edad { get; set; }
    public string? Proveedor { get; set; }
    public string? MAC { get; set; }
}

public sealed class ProblemDeviceModel
{
    public string? Dispositivo { get; set; }
    public string? Clase { get; set; }
    public int Codigo { get; set; }
    public string? Problema { get; set; }
    public string? FabricanteHW { get; set; }
    public string? HardwareId { get; set; }
}

public sealed class DriverModel
{
    public string? Dispositivo { get; set; }
    public string? Clase { get; set; }
    public string? Fabricante { get; set; }
    public string? Proveedor { get; set; }
    public string? Version { get; set; }
    public string? Fecha { get; set; }
    public double? Edad { get; set; }
    public string? Estado { get; set; }
    public bool Firmado { get; set; }
    public string? Inf { get; set; }
    public string? HardwareId { get; set; }
}

public sealed class RuntimeModel
{
    public string? Tipo { get; set; }
    public string? Nombre { get; set; }
    public string? Version { get; set; }
    public string? Arquitectura { get; set; }
    public string? Estado { get; set; }
}

public sealed class WindowsUpdateDriverModel : INotifyPropertyChanged
{
    private bool _selected = true;
    public bool Selected
    {
        get => _selected;
        set { _selected = value; OnPropertyChanged(); }
    }

    public string? Titulo { get; set; }
    public string? Fabricante { get; set; }
    public string? Clase { get; set; }
    public string? FechaDisponible { get; set; }
    public string? VersionInstalada { get; set; }
    public string? FechaInstalada { get; set; }
    public string? HardwareId { get; set; }
    public double TamanoMB { get; set; }
    public string? UpdateId { get; set; }

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? n = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(n));
}

public sealed class FullAnalysisModel
{
    public string? FechaAnalisis { get; set; }
    public SystemInfoModel Equipo { get; set; } = new();
    public List<NetworkAdapterModel> Red { get; set; } = new();
    public List<ProblemDeviceModel> Problemas { get; set; } = new();
    public List<DriverModel> Drivers { get; set; } = new();
    public List<RuntimeModel> Runtimes { get; set; } = new();
}

public sealed class HPComparisonRow
{
    public string? Dispositivo { get; set; }
    public string? Clase { get; set; }
    public string? VersionInstalada { get; set; }
    public string? VersionHP { get; set; }
    public string? Estado { get; set; }
    public string? SoftPaq { get; set; }
    public string? Paquete { get; set; }
}

public sealed class HPUpdateItem : INotifyPropertyChanged
{
    private bool _selected;
    public bool Selected
    {
        get => _selected;
        set { _selected = value; OnPropertyChanged(); }
    }

    public string Id { get; set; } = string.Empty;
    public string Marca { get; set; } = "HP";
    public string Nombre { get; set; } = string.Empty;
    public string Version { get; set; } = string.Empty;
    public string Fecha { get; set; } = string.Empty;
    public double TamanoMB { get; set; }
    public string Motivo { get; set; } = "Driver";
    public string Categoria { get; set; } = string.Empty;
    public string? Url { get; set; }
    public string? SHA256 { get; set; }
    public string? MD5 { get; set; }
    public string DispositivosTexto { get; set; } = string.Empty;
    public bool EsBios => Motivo.Equals("BIOS", StringComparison.OrdinalIgnoreCase) || Motivo.Equals("Firmware", StringComparison.OrdinalIgnoreCase);

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? n = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(n));
}

public sealed class HPCheckResult
{
    public string? Marca { get; set; }
    public string? PlataformaId { get; set; }
    public string? SO { get; set; }
    public string? Modelos { get; set; }
    public string? BiosInstalada { get; set; }
    public string? BiosDisponible { get; set; }
    public string? BiosFecha { get; set; }
    public string? BiosEstado { get; set; }
    public List<HPComparisonRow> Comparacion { get; set; } = new();
    public List<HPUpdateItem> Actualizaciones { get; set; } = new();
}

public sealed class ActionResultItem
{
    public string? Id { get; set; }
    public string? Nombre { get; set; }
    public string? Resultado { get; set; }
    public bool Exito { get; set; }
    public bool Reiniciar { get; set; }
    public string? Archivo { get; set; }
}

public sealed class VCRedistItem
{
    public string? Arquitectura { get; set; }
    public string? Instalada { get; set; }
    public string? Ultima { get; set; }
    public string? Estado { get; set; }
    public string? Archivo { get; set; }
}

public sealed class RescueDriveOption
{
    public string Ruta { get; set; } = string.Empty;
    public string Etiqueta { get; set; } = string.Empty;
    public override string ToString() => Etiqueta;
}

public sealed class RescueKitResult
{
    public string? Carpeta { get; set; }
    public int Exportados { get; set; }
    public int Errores { get; set; }
}

public sealed class DriverCacheItem : INotifyPropertyChanged
{
    private bool _selected;
    public bool Selected
    {
        get => _selected;
        set { _selected = value; OnPropertyChanged(); }
    }

    public string InfPublicado { get; set; } = string.Empty;
    public string NombreOriginal { get; set; } = string.Empty;
    public string Proveedor { get; set; } = string.Empty;
    public string Clase { get; set; } = string.Empty;
    public string Version { get; set; } = string.Empty;
    public string Fecha { get; set; } = string.Empty;
    public string VersionActiva { get; set; } = "-";
    public string Estado { get; set; } = string.Empty;
    public double TamanoMB { get; set; }

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? n = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(n));
}

public sealed class TempCacheItem : INotifyPropertyChanged
{
    private bool _selected = true;
    public bool Selected
    {
        get => _selected;
        set { _selected = value; OnPropertyChanged(); }
    }

    public string Id { get; set; } = string.Empty;
    public string Nombre { get; set; } = string.Empty;
    public string Ruta { get; set; } = string.Empty;
    public int Archivos { get; set; }
    public double TamanoMB { get; set; }

    public event PropertyChangedEventHandler? PropertyChanged;
    private void OnPropertyChanged([CallerMemberName] string? n = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(n));
}

public sealed class CacheScanResult
{
    public List<DriverCacheItem> DriverStore { get; set; } = new();
    public List<TempCacheItem> Temporales { get; set; } = new();
}

public sealed class DiskHealthItem
{
    public string? Modelo { get; set; }
    public string? Tipo { get; set; }
    public string? Bus { get; set; }
    public double TamanoGB { get; set; }
    public string? Salud { get; set; }
    public int? VidaUtilPct { get; set; }
    public int? TempC { get; set; }
    public long? HorasUso { get; set; }
    public long Errores { get; set; }

    public string VidaTexto => VidaUtilPct.HasValue ? $"{VidaUtilPct}%" : "Requiere Admin";
    public string TempTexto => TempC.HasValue ? $"{TempC} °C" : "n/d";
    public string HorasTexto => HorasUso.HasValue ? $"{HorasUso:N0} h" : "n/d";
}

public sealed class VolumeHealthItem
{
    public string? Unidad { get; set; }
    public string? Etiqueta { get; set; }
    public double TotalGB { get; set; }
    public double LibreGB { get; set; }
    public double LibrePct { get; set; }
}

public sealed class BatteryHealthModel
{
    public bool Presente { get; set; }
    public int CargaPct { get; set; }
    public string? Estado { get; set; }
    public double? SaludPct { get; set; }
    public int? Ciclos { get; set; }
    public int? CapacidadDiseno { get; set; }
    public int? CapacidadActual { get; set; }
}

public sealed class ThermalSensorItem
{
    public string? Sensor { get; set; }
    public double TempC { get; set; }
}

public sealed class FanItem
{
    public string? Nombre { get; set; }
    public string? Estado { get; set; }
    public object? VelocidadRPM { get; set; }
}

public sealed class RamModuleItem
{
    public string? Slot { get; set; }
    public double CapacidadGB { get; set; }
    public int? VelocidadMHz { get; set; }
    public string? Fabricante { get; set; }
}

public sealed class HardwareAlertItem
{
    public string? Nivel { get; set; }
    public string? Area { get; set; }
    public string? Mensaje { get; set; }
}

public sealed class HardwareHealthResult
{
    public bool EsAdmin { get; set; }
    public bool RequiereAdminSensores { get; set; }
    public List<DiskHealthItem> Discos { get; set; } = new();
    public List<VolumeHealthItem> Volumenes { get; set; } = new();
    public BatteryHealthModel? Bateria { get; set; }
    public List<ThermalSensorItem> Temperaturas { get; set; } = new();
    public List<FanItem> Ventiladores { get; set; } = new();
    public double RamTotalGB { get; set; }
    public double RamUsoPct { get; set; }
    public List<RamModuleItem> ModulosRam { get; set; } = new();
    public double UptimeDias { get; set; }
    public List<HardwareAlertItem> Alertas { get; set; } = new();
}


