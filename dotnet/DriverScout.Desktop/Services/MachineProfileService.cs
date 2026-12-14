using System.IO;
using System.Text.Json;
using DriverScout.Desktop.Models;

namespace DriverScout.Desktop.Services;

/// <summary>
/// Guarda y carga el perfil detectado del equipo (cache/perfil_equipo.json).
/// En la primera ejecución analiza el sistema, determina automáticamente la marca
/// y las fuentes oficiales disponibles, y lo guarda para las siguientes veces.
/// </summary>
public sealed class MachineProfileService
{
    private readonly string _profilePath;
    private static readonly JsonSerializerOptions JsonOpts = new() { WriteIndented = true, PropertyNameCaseInsensitive = true };

    public MachineProfileService(string rootDirectory)
    {
        var cacheDir = Path.Combine(rootDirectory, "cache");
        Directory.CreateDirectory(cacheDir);
        _profilePath = Path.Combine(cacheDir, "perfil_equipo.json");
    }

    public string ProfilePath => _profilePath;

    public MachineProfile? LoadSavedProfile()
    {
        if (!File.Exists(_profilePath)) return null;
        try
        {
            var json = File.ReadAllText(_profilePath);
            return JsonSerializer.Deserialize<MachineProfile>(json, JsonOpts);
        }
        catch
        {
            return null;
        }
    }

    public MachineProfile BuildAndSave(FullAnalysisModel analysis)
    {
        var eq = analysis.Equipo;
        var fab = (eq.Fabricante ?? string.Empty).Trim();
        var gpu = (eq.GPU ?? string.Empty).Trim();

        var fuentes = new List<string>();
        string proveedorPrincipal;
        string? urlFab = null;

        if (eq.EsHP || fab.StartsWith("HP", StringComparison.OrdinalIgnoreCase) || fab.Contains("Hewlett", StringComparison.OrdinalIgnoreCase))
        {
            proveedorPrincipal = "HP";
            fuentes.Add("Catálogo oficial HP (SoftPaqs + BIOS)");
            urlFab = "https://support.hp.com/drivers";
        }
        else if (fab.Contains("Lenovo", StringComparison.OrdinalIgnoreCase))
        {
            proveedorPrincipal = "Lenovo";
            fuentes.Add("Catálogo oficial Lenovo (System Update + BIOS)");
            urlFab = "https://pcsupport.lenovo.com/";
        }
        else if (fab.Contains("Dell", StringComparison.OrdinalIgnoreCase))
        {
            proveedorPrincipal = "Dell";
            fuentes.Add("Catálogo oficial Dell (Command Update + BIOS)");
            urlFab = "https://www.dell.com/support/home/drivers";
        }
        else if (fab.Contains("ASUS", StringComparison.OrdinalIgnoreCase))
        {
            proveedorPrincipal = "ASUS";
            urlFab = "https://www.asus.com/support/download-center/";
        }
        else if (fab.Contains("Acer", StringComparison.OrdinalIgnoreCase))
        {
            proveedorPrincipal = "Acer";
            urlFab = "https://www.acer.com/support/drivers-and-manuals";
        }
        else if (fab.Contains("MSI", StringComparison.OrdinalIgnoreCase) || fab.Contains("Micro-Star", StringComparison.OrdinalIgnoreCase))
        {
            proveedorPrincipal = "MSI";
            urlFab = "https://www.msi.com/support/download";
        }
        else
        {
            proveedorPrincipal = "Genérico";
        }

        fuentes.Add("Windows Update (Microsoft)");
        fuentes.Add("Microsoft Visual C++ / .NET");
        fuentes.Add("Kit de Rescate USB");

        string? urlGpu = null;
        if (gpu.Contains("NVIDIA", StringComparison.OrdinalIgnoreCase))
            urlGpu = "https://www.nvidia.com/Download/index.aspx";
        else if (gpu.Contains("AMD", StringComparison.OrdinalIgnoreCase) || gpu.Contains("Radeon", StringComparison.OrdinalIgnoreCase))
            urlGpu = "https://www.amd.com/support";
        else if (gpu.Contains("Intel", StringComparison.OrdinalIgnoreCase))
            urlGpu = "https://www.intel.com/content/www/us/en/download-center/home.html";

        var profile = new MachineProfile
        {
            FechaDeteccion = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"),
            Equipo = eq,
            ProveedorPrincipal = proveedorPrincipal,
            FuentesDisponibles = fuentes,
            UrlSoporteFabricante = urlFab,
            UrlSoporteGpu = urlGpu,
            TotalDrivers = analysis.Drivers.Count,
            ProblemasCount = analysis.Problemas.Count
        };

        File.WriteAllText(_profilePath, JsonSerializer.Serialize(profile, JsonOpts));
        return profile;
    }

    public List<RescueDriveOption> GetAvailableDestinations(string rootDirectory)
    {
        var list = new List<RescueDriveOption>();
        foreach (var d in DriveInfo.GetDrives())
        {
            try
            {
                if (d.DriveType == DriveType.Removable && d.IsReady)
                {
                    var freeGb = d.AvailableFreeSpace / (1024.0 * 1024 * 1024);
                    var label = string.IsNullOrWhiteSpace(d.VolumeLabel) ? "USB" : d.VolumeLabel;
                    list.Add(new RescueDriveOption
                    {
                        Ruta = d.RootDirectory.FullName,
                        Etiqueta = $"{d.Name}  {label}  ({freeGb:N1} GB libres) — USB"
                    });
                }
            }
            catch { }
        }

        var local = Path.Combine(rootDirectory, "kit_rescate");
        list.Add(new RescueDriveOption
        {
            Ruta = local,
            Etiqueta = $"{local} (carpeta local)"
        });
        return list;
    }
}
