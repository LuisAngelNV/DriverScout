using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using DriverScout.Desktop.Models;
using DriverScout.Desktop.Services;

namespace DriverScout.Desktop;

public partial class MainWindow : Window
{
    private readonly PowerShellBridge _ps;
    private readonly MachineProfileService _profileService;

    private MachineProfile? _profile;
    private FullAnalysisModel? _analysis;
    private HPCheckResult? _hpResult;
    private readonly ObservableCollection<HPUpdateItem> _hpUpdates = new();
    private readonly ObservableCollection<WindowsUpdateDriverModel> _wuDrivers = new();
    private readonly ObservableCollection<VCRedistItem> _vcItems = new();
    private readonly ObservableCollection<DriverCacheItem> _cacheDrivers = new();
    private readonly ObservableCollection<TempCacheItem> _cacheTemps = new();
    private bool _healthLoaded;
    private bool _isBusy;

    public MainWindow()
    {
        InitializeComponent();
        _ps = new PowerShellBridge();
        _profileService = new MachineProfileService(_ps.RootDirectory);

        HpUpdatesGrid.ItemsSource = _hpUpdates;
        WuGrid.ItemsSource = _wuDrivers;
        VcGrid.ItemsSource = _vcItems;
        CacheDriversGrid.ItemsSource = _cacheDrivers;
        CacheTempsGrid.ItemsSource = _cacheTemps;

        UpdateAdminIndicator();
        RefreshDrivesList();
        SelectNav(NavSummaryBtn, ViewSummary);

        Loaded += MainWindow_Loaded;
    }

    private async void MainWindow_Loaded(object sender, RoutedEventArgs e)
    {
        var saved = _profileService.LoadSavedProfile();
        if (saved == null)
        {
            // Primera ejecución: muestra el asistente de detección automática
            await RunFirstTimeDetectionAsync();
        }
        else
        {
            // Ejecuciones siguientes: carga perfil guardado al instante y refresca datos en segundo plano
            _profile = saved;
            ApplyProfileToUi(saved, fromCache: true);
            await RefreshAnalysisAsync(silentFirstRun: true);
        }
    }

    private async Task RunFirstTimeDetectionAsync()
    {
        ViewSummary.Visibility = Visibility.Collapsed;
        FirstRunOverlay.Visibility = Visibility.Visible;
        FirstRunProgress.Visibility = Visibility.Visible;
        FirstRunResultBox.Visibility = Visibility.Collapsed;
        FirstRunContinueBtn.Visibility = Visibility.Collapsed;
        FirstRunSubtitle.Text = "Esta es la primera ejecución. DriverScout está analizando tu equipo para identificar marca, hardware y fuentes oficiales disponibles...";

        SetBusy(true, "Detectando equipo por primera vez...");
        try
        {
            _analysis = await _ps.RunFullAnalysisAsync();
            _profile = _profileService.BuildAndSave(_analysis);
            ApplyProfileToUi(_profile, fromCache: false);
            ApplyAnalysisToUi(_analysis);

            FirstRunProgress.Visibility = Visibility.Collapsed;
            FirstRunResultBox.Visibility = Visibility.Visible;
            FirstRunContinueBtn.Visibility = Visibility.Visible;
            FirstRunSubtitle.Text = "Detección completada. DriverScout guardó el perfil de este equipo para que en futuras ejecuciones ya sepa qué fuentes oficiales usar.";
            FirstRunDetectedTitle.Text = $"{_profile.ProveedorPrincipal} · {_profile.Equipo.Modelo}";
            FirstRunDetectedDetails.Text = $"SO: {_profile.Equipo.SistemaOp} {_profile.Equipo.VersionSO}\nCPU: {_profile.Equipo.CPU}\nGPU: {_profile.Equipo.GPU}\nDrivers analizados: {_profile.TotalDrivers}  |  Problemas: {_profile.ProblemasCount}";
            FirstRunSourcesText.Text = "• " + string.Join("\n• ", _profile.FuentesDisponibles);
            SetBusy(false, "Perfil del equipo detectado y guardado.");
        }
        catch (Exception ex)
        {
            FirstRunProgress.Visibility = Visibility.Collapsed;
            FirstRunSubtitle.Text = $"Ocurrió un error durante la detección inicial:\n{ex.Message}";
            FirstRunContinueBtn.Visibility = Visibility.Visible;
            SetBusy(false, "Error en la detección inicial.");
        }
    }

    private void FirstRunContinue_Click(object sender, RoutedEventArgs e)
    {
        FirstRunOverlay.Visibility = Visibility.Collapsed;
        SelectNav(NavSummaryBtn, ViewSummary);
    }

    private async Task RefreshAnalysisAsync(bool silentFirstRun = false)
    {
        if (_isBusy) return;
        SetBusy(true, "Analizando hardware, drivers y runtimes...");
        try
        {
            _analysis = await _ps.RunFullAnalysisAsync();

            // Si el equipo cambió (ej. se ejecutó desde una USB en otra PC), regenera el perfil automáticamente
            bool changedMachine = _profile == null
                || !string.Equals(_profile.Equipo.NumeroSerie, _analysis.Equipo.NumeroSerie, StringComparison.OrdinalIgnoreCase)
                || !string.Equals(_profile.Equipo.Modelo, _analysis.Equipo.Modelo, StringComparison.OrdinalIgnoreCase);

            _profile = _profileService.BuildAndSave(_analysis);
            ApplyProfileToUi(_profile, fromCache: false);
            ApplyAnalysisToUi(_analysis);

            SetBusy(false, changedMachine && silentFirstRun
                ? $"Se detectó un equipo diferente ({_profile.Equipo.Modelo}). Perfil actualizado automáticamente."
                : $"Análisis completado ({_analysis.Drivers.Count} drivers revisados).");
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error al analizar el equipo.");
            MessageBox.Show($"No se pudo completar el análisis:\n\n{ex.Message}", "DriverScout", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void ApplyProfileToUi(MachineProfile profile, bool fromCache)
    {
        BrandBadgeText.Text = profile.ProveedorPrincipal.ToUpperInvariant();
        ProfileStateText.Text = fromCache ? "Perfil guardado" : "Actualizado";
        SidebarModelText.Text = profile.Equipo.Modelo ?? "Equipo Windows";
        SidebarOsText.Text = $"{profile.Equipo.SistemaOp} {profile.Equipo.VersionSO}".Trim();

        SummarySubtitle.Text = $"Perfil detectado automáticamente ({profile.FechaDeteccion})";
        KpiBrand.Text = profile.ProveedorPrincipal;
        KpiPlatform.Text = string.IsNullOrWhiteSpace(profile.Equipo.PlataformaId)
            ? (profile.Equipo.Fabricante ?? "")
            : $"Plataforma {profile.Equipo.PlataformaId}";

        KpiBios.Text = profile.Equipo.BIOSVersion ?? "-";
        KpiBiosDate.Text = string.IsNullOrWhiteSpace(profile.Equipo.BIOSFecha)
            ? ""
            : $"{profile.Equipo.BIOSFecha} ({profile.Equipo.BIOSEdad} años)";

        SystemSpecsText.Text =
            $"Modelo: {profile.Equipo.Modelo}\n" +
            $"Fabricante: {profile.Equipo.Fabricante}\n" +
            $"Serie / SKU: {profile.Equipo.NumeroSerie}  ({profile.Equipo.SKU})\n" +
            $"Sistema: {profile.Equipo.SistemaOp} {profile.Equipo.VersionSO} (build {profile.Equipo.BuildSO})\n" +
            $"Procesador: {profile.Equipo.CPU}\n" +
            $"Gráficos: {profile.Equipo.GPU}\n" +
            $"Memoria RAM: {profile.Equipo.RAM_GB} GB";

        ActiveSourcesText.Text = "• " + string.Join("\n• ", profile.FuentesDisponibles);
        OpenVendorUrlBtn.IsEnabled = !string.IsNullOrWhiteSpace(profile.UrlSoporteFabricante);
        OpenGpuUrlBtn.IsEnabled = !string.IsNullOrWhiteSpace(profile.UrlSoporteGpu);

        // Adaptar vista de actualizaciones según el fabricante detectado (HP, Dell y Lenovo tienen catálogo oficial)
        bool hasDirectCatalog = profile.ProveedorPrincipal is "HP" or "Dell" or "Lenovo";
        HpPanel.Visibility = hasDirectCatalog ? Visibility.Visible : Visibility.Collapsed;
        NonHpPanel.Visibility = hasDirectCatalog ? Visibility.Collapsed : Visibility.Visible;
        if (hasDirectCatalog)
        {
            VendorCatalogTitle.Text = profile.ProveedorPrincipal switch
            {
                "HP"     => "Catálogo oficial HP (SoftPaqs + BIOS)",
                "Dell"   => "Catálogo oficial Dell (Command Update + BIOS)",
                "Lenovo" => "Catálogo oficial Lenovo (System Update + BIOS)",
                _        => "Catálogo oficial del fabricante"
            };
            VendorCheckBtn.Content = $"Buscar en {profile.ProveedorPrincipal}";
            HpSummaryText.Text = $"Pulsa 'Buscar en {profile.ProveedorPrincipal}' para comparar tus drivers con el catálogo oficial.";
        }
        else
        {
            NonHpTitle.Text = $"Equipo {profile.ProveedorPrincipal} detectado";
        }
    }

    private void ApplyAnalysisToUi(FullAnalysisModel analysis)
    {
        KpiProblems.Text = analysis.Problemas.Count.ToString();
        KpiProblems.Foreground = (Brush)FindResource(analysis.Problemas.Count == 0 ? "AccentGreen" : "AccentRed");

        int oldCount = analysis.Drivers.Count(d => d.Estado is "Antiguo" or "Revisar");
        KpiOldDrivers.Text = oldCount.ToString();
        KpiTotalDrivers.Text = $"Total: {analysis.Drivers.Count} drivers";

        ProblemsCard.Visibility = analysis.Problemas.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        ProblemsGrid.ItemsSource = analysis.Problemas;

        NetworkGrid.ItemsSource = analysis.Red;
        ApplyDriverFilter();
    }

    private void ApplyDriverFilter()
    {
        if (_analysis == null) return;
        var q = (DriverSearchBox.Text ?? string.Empty).Trim();
        var state = (DriverStateFilter.SelectedItem as ComboBoxItem)?.Content?.ToString() ?? "Todos";

        var filtered = _analysis.Drivers.Where(d =>
            (state == "Todos" || string.Equals(d.Estado, state, StringComparison.OrdinalIgnoreCase)) &&
            (string.IsNullOrEmpty(q) ||
             (d.Dispositivo?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false) ||
             (d.Proveedor?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false) ||
             (d.Clase?.Contains(q, StringComparison.OrdinalIgnoreCase) ?? false)))
            .OrderByDescending(d => d.Edad ?? -1)
            .ToList();

        DriversGrid.ItemsSource = filtered;
        DriverCountText.Text = $"{filtered.Count} de {_analysis.Drivers.Count} drivers";
    }

    // ----------------------------------------------------------------------- Navegación
    private void SelectNav(Button activeButton, UIElement activeView)
    {
        if (FirstRunOverlay.Visibility == Visibility.Visible) return;

        foreach (var btn in new[] { NavSummaryBtn, NavUpdatesBtn, NavDriversBtn, NavHealthBtn, NavCacheBtn, NavRescueBtn })
        {
            btn.Background = Brushes.Transparent;
            btn.Foreground = (Brush)FindResource("TextSecondary");
            btn.FontWeight = FontWeights.Normal;
        }
        activeButton.Background = new SolidColorBrush(Color.FromRgb(0x1E, 0x29, 0x3B));
        activeButton.Foreground = (Brush)FindResource("AccentBlue");
        activeButton.FontWeight = FontWeights.SemiBold;

        ViewSummary.Visibility = Visibility.Collapsed;
        ViewUpdates.Visibility = Visibility.Collapsed;
        ViewDrivers.Visibility = Visibility.Collapsed;
        ViewHealth.Visibility = Visibility.Collapsed;
        ViewCache.Visibility = Visibility.Collapsed;
        ViewRescue.Visibility = Visibility.Collapsed;
        activeView.Visibility = Visibility.Visible;
    }

    private void NavSummary_Click(object sender, RoutedEventArgs e) => SelectNav(NavSummaryBtn, ViewSummary);
    private void NavUpdates_Click(object sender, RoutedEventArgs e) => SelectNav(NavUpdatesBtn, ViewUpdates);
    private void NavDrivers_Click(object sender, RoutedEventArgs e) => SelectNav(NavDriversBtn, ViewDrivers);
    private async void NavHealth_Click(object sender, RoutedEventArgs e)
    {
        SelectNav(NavHealthBtn, ViewHealth);
        if (!_healthLoaded) await RefreshHealthAsync();
    }
    private void NavCache_Click(object sender, RoutedEventArgs e) => SelectNav(NavCacheBtn, ViewCache);
    private void NavRescue_Click(object sender, RoutedEventArgs e) => SelectNav(NavRescueBtn, ViewRescue);

    private void DriverFilter_Changed(object sender, EventArgs e) => ApplyDriverFilter();

    private async void RefreshAnalysis_Click(object sender, RoutedEventArgs e) => await RefreshAnalysisAsync();
    private async void Redetect_Click(object sender, RoutedEventArgs e) => await RunFirstTimeDetectionAsync();

    // ----------------------------------------------------------------------- Actualizaciones del fabricante (HP / Dell / Lenovo)
    private async void CheckHp_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy || _profile == null) return;
        var marca = _profile.ProveedorPrincipal;
        string? idPlataforma = marca switch
        {
            "HP"     => _profile.Equipo.PlataformaId,
            "Dell"   => _profile.Equipo.SKU,
            "Lenovo" => (_profile.Equipo.Modelo?.Length >= 4 ? _profile.Equipo.Modelo.Substring(0, 4).ToUpperInvariant() : _profile.Equipo.Modelo),
            _        => _profile.Equipo.PlataformaId
        };

        SetBusy(true, $"Consultando catálogo oficial de {marca}...");
        try
        {
            _hpResult = await _ps.CheckVendorCatalogAsync(marca, idPlataforma, _profile.Equipo.Modelo);
            _hpUpdates.Clear();
            foreach (var u in _hpResult.Actualizaciones)
            {
                u.Selected = !u.EsBios;
                _hpUpdates.Add(u);
            }

            var hasBios = _hpUpdates.Any(u => u.EsBios);
            HpBiosNotice.Visibility = hasBios ? Visibility.Visible : Visibility.Collapsed;
            if (hasBios)
            {
                HpBiosNotice.Text = $"⚠ Hay actualización de BIOS/Firmware ({_hpResult.BiosInstalada} → {_hpResult.BiosDisponible}). Por seguridad no se instala automáticamente: descárgala y ejecútala manualmente con el cargador conectado.";
            }

            HpSummaryText.Text = _hpUpdates.Count == 0
                ? $"Todo al día según {marca} ({_hpResult.PlataformaId} · Windows {_hpResult.SO})."
                : $"{_hpUpdates.Count} paquete(s) oficial(es) de {marca} ({_hpResult.PlataformaId} · Windows {_hpResult.SO}).";

            HpDownloadBtn.IsEnabled = _hpUpdates.Count > 0;
            HpInstallBtn.IsEnabled = _hpUpdates.Any(u => !u.EsBios);
            SetBusy(false, HpSummaryText.Text);
        }
        catch (Exception ex)
        {
            SetBusy(false, $"Error consultando catálogo de {marca}.");
            MessageBox.Show($"Error consultando {marca}:\n\n{ex.Message}", "DriverScout", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private async void DownloadHp_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy || _profile == null) return;
        var selected = _hpUpdates.Where(u => u.Selected).ToList();
        if (selected.Count == 0) { MessageBox.Show("Selecciona al menos un paquete.", "DriverScout"); return; }

        SetBusy(true, $"Descargando y verificando {selected.Count} paquete(s) de {_profile.ProveedorPrincipal}...");
        try
        {
            var res = await _ps.DownloadVendorPackagesAsync(selected);
            var msg = string.Join("\n", res.Select(r => $"{(r.Exito ? "✔" : "✖")} {r.Id} ({r.Nombre}): {r.Resultado}"));
            SetBusy(false, "Descarga finalizada.");
            MessageBox.Show(msg, $"Descarga {_profile.ProveedorPrincipal} verificada", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error al descargar.");
            MessageBox.Show(ex.Message, "DriverScout", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private async void InstallHp_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy || _profile == null) return;
        if (!EnsureAdministrator($"instalar drivers de {_profile.ProveedorPrincipal}")) return;

        var selected = _hpUpdates.Where(u => u.Selected && !u.EsBios).ToList();
        if (selected.Count == 0)
        {
            MessageBox.Show("Selecciona al menos un driver (el BIOS/firmware no se instala automáticamente por seguridad).", "DriverScout");
            return;
        }

        if (MessageBox.Show($"Se descargarán, verificarán e instalarán {selected.Count} paquete(s) oficiales de {_profile.ProveedorPrincipal}.\n¿Deseas continuar?", "Confirmar instalación", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
            return;

        SetBusy(true, $"Instalando {selected.Count} paquete(s) de {_profile.ProveedorPrincipal}...");
        try
        {
            var res = await _ps.InstallVendorPackagesAsync(selected);
            var msg = string.Join("\n", res.Select(r => $"{(r.Exito ? "✔" : "✖")} {r.Id} ({r.Nombre}): {r.Resultado}"));
            if (res.Any(r => r.Reiniciar)) msg += "\n\n⚠ Reinicia el equipo para completar la instalación.";
            SetBusy(false, $"Instalación de {_profile.ProveedorPrincipal} finalizada.");
            MessageBox.Show(msg, $"Resultado de instalación {_profile.ProveedorPrincipal}", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error durante la instalación.");
            MessageBox.Show(ex.Message, "DriverScout", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // ----------------------------------------------------------------------- Windows Update
    private async void CheckWu_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        SetBusy(true, "Consultando Windows Update (puede tardar 1-2 minutos)...");
        try
        {
            var list = await _ps.FindWindowsUpdateDriversAsync();
            _wuDrivers.Clear();
            foreach (var d in list) _wuDrivers.Add(d);

            WuSummaryText.Text = _wuDrivers.Count == 0
                ? "Windows Update no tiene drivers pendientes para este equipo."
                : $"{_wuDrivers.Count} driver(s) oficial(es) disponible(s) en Windows Update.";
            WuInstallBtn.IsEnabled = _wuDrivers.Count > 0;
            SetBusy(false, WuSummaryText.Text);
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error consultando Windows Update.");
            MessageBox.Show(ex.Message, "Windows Update", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private async void InstallWu_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        if (!EnsureAdministrator("instalar drivers de Windows Update")) return;

        var ids = _wuDrivers.Where(d => d.Selected && !string.IsNullOrEmpty(d.UpdateId)).Select(d => d.UpdateId!).ToList();
        if (ids.Count == 0) { MessageBox.Show("Selecciona al menos un driver.", "DriverScout"); return; }

        if (MessageBox.Show($"Se descargarán e instalarán {ids.Count} driver(s) desde Windows Update.\n¿Continuar?", "Confirmar", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
            return;

        SetBusy(true, "Descargando e instalando desde Windows Update...");
        try
        {
            var res = await _ps.InstallWindowsUpdateDriversAsync(ids);
            var msg = string.Join("\n", res.Select(r => $"{(r.Exito ? "✔" : "✖")} {r.Nombre}: {r.Resultado}"));
            if (res.Any(r => r.Reiniciar)) msg += "\n\n⚠ Reinicia el equipo para terminar.";
            SetBusy(false, "Instalación de Windows Update finalizada.");
            MessageBox.Show(msg, "Windows Update", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error instalando desde Windows Update.");
            MessageBox.Show(ex.Message, "Windows Update", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // ----------------------------------------------------------------------- Visual C++
    private async void CheckVc_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        SetBusy(true, "Descargando y verificando instaladores oficiales de Microsoft Visual C++...");
        try
        {
            var list = await _ps.CheckVCRedistAsync();
            _vcItems.Clear();
            foreach (var v in list) _vcItems.Add(v);

            var pending = _vcItems.Count(v => !string.Equals(v.Estado, "AlDia", StringComparison.OrdinalIgnoreCase));
            VcSummaryText.Text = pending == 0
                ? "Visual C++ (x64 y x86) está al día y verificado."
                : $"{pending} paquete(s) de Visual C++ pendiente(s) de instalar o actualizar.";
            VcInstallBtn.IsEnabled = pending > 0;
            SetBusy(false, VcSummaryText.Text);
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error comprobando Visual C++.");
            MessageBox.Show(ex.Message, "Visual C++", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private async void InstallVc_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        if (!EnsureAdministrator("instalar Visual C++ Redistributable")) return;

        var files = _vcItems.Where(v => !string.Equals(v.Estado, "AlDia", StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(v.Archivo))
                            .Select(v => v.Archivo!).ToList();
        if (files.Count == 0) return;

        SetBusy(true, "Instalando Microsoft Visual C++ Redistributable...");
        try
        {
            var res = await _ps.InstallVCRedistAsync(files);
            var msg = string.Join("\n", res.Select(r => $"• {r.Nombre}: {r.Resultado}"));
            SetBusy(false, "Instalación de Visual C++ completada.");
            MessageBox.Show(msg, "Visual C++", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error instalando Visual C++.");
            MessageBox.Show(ex.Message, "Visual C++", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // ----------------------------------------------------------------------- Salud del hardware
    private async void RefreshHealth_Click(object sender, RoutedEventArgs e) => await RefreshHealthAsync();

    private async Task RefreshHealthAsync()
    {
        if (_isBusy) return;
        SetBusy(true, "Leyendo sensores de salud del hardware (SSD, batería, temperaturas, RAM)...");
        try
        {
            var h = await _ps.GetHardwareHealthAsync();
            _healthLoaded = true;

            HealthAdminBanner.Visibility = h.RequiereAdminSensores ? Visibility.Visible : Visibility.Collapsed;

            if (h.Alertas.Count == 0)
            {
                HealthAlertsTitle.Text = "✔ Estado general: Saludable";
                HealthAlertsTitle.Foreground = (Brush)FindResource("AccentGreen");
                HealthAlertsText.Text = "No se detectaron alertas críticas en discos, espacio libre, batería, temperaturas ni memoria.";
                HealthAlertsText.Foreground = (Brush)FindResource("TextSecondary");
            }
            else
            {
                bool crit = h.Alertas.Any(a => string.Equals(a.Nivel, "Critico", StringComparison.OrdinalIgnoreCase));
                HealthAlertsTitle.Text = $"⚠ {h.Alertas.Count} alerta(s) detectada(s)";
                HealthAlertsTitle.Foreground = (Brush)FindResource(crit ? "AccentRed" : "AccentAmber");
                HealthAlertsText.Text = string.Join("\n", h.Alertas.Select(a => $"• [{a.Area}] {a.Mensaje}"));
                HealthAlertsText.Foreground = (Brush)FindResource("TextPrimary");
            }

            HealthDisksGrid.ItemsSource = h.Discos;
            HealthVolumesGrid.ItemsSource = h.Volumenes;

            if (h.Bateria != null && h.Bateria.Presente)
            {
                HealthBatteryCard.Visibility = Visibility.Visible;
                var saludTxt = h.Bateria.SaludPct.HasValue ? $"{h.Bateria.SaludPct}% de su capacidad original" : "No expuesta por firmware";
                var ciclosTxt = h.Bateria.Ciclos.HasValue ? h.Bateria.Ciclos.Value.ToString() : "n/d";
                HealthBatteryText.Text =
                    $"Carga actual: {h.Bateria.CargaPct}% ({h.Bateria.Estado})\n" +
                    $"Salud estimada: {saludTxt}\n" +
                    $"Ciclos de carga: {ciclosTxt}";
            }
            else
            {
                HealthBatteryCard.Visibility = Visibility.Collapsed;
            }

            var lines = new List<string>();
            if (h.Temperaturas.Count > 0)
            {
                lines.Add("Sensores térmicos ACPI:");
                foreach (var t in h.Temperaturas)
                    lines.Add($"  • {t.Sensor}: {t.TempC} °C");
            }
            else
            {
                lines.Add(h.RequiereAdminSensores
                    ? "Sensores térmicos: ejecuta como Administrador para leer zonas térmicas ACPI."
                    : "Sensores térmicos: esta placa no expone zonas térmicas vía WMI estándar.");
            }

            if (h.Ventiladores.Count > 0)
            {
                lines.Add("");
                lines.Add("Ventiladores detectados:");
                foreach (var f in h.Ventiladores)
                    lines.Add($"  • {f.Nombre} ({f.Estado})");
            }
            else
            {
                lines.Add("Ventiladores: controlados automáticamente por BIOS/firmware (no expuestos por WMI estándar).");
            }
            HealthThermalText.Text = string.Join("\n", lines);

            HealthRamSummaryText.Text = $"RAM en uso: {h.RamUsoPct}% de {h.RamTotalGB} GB\nTiempo encendido desde el último reinicio: {h.UptimeDias} días";
            HealthRamGrid.ItemsSource = h.ModulosRam;

            SetBusy(false, $"Salud del hardware actualizada ({h.Discos.Count} disco(s) · {h.Alertas.Count} alerta(s)).");
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error leyendo sensores de salud.");
            MessageBox.Show(ex.Message, "Salud del hardware", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // ----------------------------------------------------------------------- Limpieza de caché
    private async void ScanCache_Click(object sender, RoutedEventArgs e) => await ScanCacheAsync();

    private async Task ScanCacheAsync()
    {
        if (_isBusy) return;
        SetBusy(true, "Analizando Windows DriverStore y carpetas temporales...");
        try
        {
            var res = await _ps.ScanDriverCacheAsync();
            _cacheDrivers.Clear();
            foreach (var d in res.DriverStore.OrderBy(x => x.Estado == "Obsoleto" ? 0 : 1).ThenByDescending(x => x.TamanoMB))
            {
                d.Selected = d.Estado.Equals("Obsoleto", StringComparison.OrdinalIgnoreCase);
                _cacheDrivers.Add(d);
            }

            _cacheTemps.Clear();
            foreach (var t in res.Temporales)
            {
                t.Selected = true;
                _cacheTemps.Add(t);
            }

            int obsCount = _cacheDrivers.Count(d => d.Estado == "Obsoleto");
            double obsMb = Math.Round(_cacheDrivers.Where(d => d.Estado == "Obsoleto").Sum(d => d.TamanoMB), 1);
            double totalTempMb = Math.Round(_cacheTemps.Sum(t => t.TamanoMB), 1);

            CacheDriverSummaryText.Text = _cacheDrivers.Count == 0
                ? "✔ DriverStore limpio: no hay paquetes sin uso."
                : $"{obsCount} versión(es) obsoleta(s) (~{obsMb} MB) y {_cacheDrivers.Count - obsCount} sin dispositivo activo.";
            CacheTempSummaryText.Text = _cacheTemps.Count == 0
                ? "✔ No hay carpetas temporales de instaladores pendientes."
                : $"{_cacheTemps.Count} ubicación(es) temporal(es) ocupando {totalTempMb} MB.";

            CacheSelectObsoleteBtn.IsEnabled = obsCount > 0;
            CacheCleanDriversBtn.IsEnabled = _cacheDrivers.Count > 0;
            CacheCleanTempsBtn.IsEnabled = _cacheTemps.Count > 0;
            SetBusy(false, $"Escaneo de caché completado ({obsCount} obsoletos · {totalTempMb} MB temporales).");
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error analizando caché de drivers.");
            MessageBox.Show(ex.Message, "Limpieza de caché", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void SelectObsoleteCache_Click(object sender, RoutedEventArgs e)
    {
        foreach (var d in _cacheDrivers)
            d.Selected = d.Estado.Equals("Obsoleto", StringComparison.OrdinalIgnoreCase);
    }

    private async void CleanDriverCache_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        if (!EnsureAdministrator("eliminar paquetes obsoletos del DriverStore")) return;

        var selected = _cacheDrivers.Where(d => d.Selected).Select(d => d.InfPublicado).ToList();
        if (selected.Count == 0) { MessageBox.Show("Selecciona al menos un paquete para eliminar.", "DriverScout"); return; }

        if (MessageBox.Show($"Se eliminarán {selected.Count} paquete(s) del Windows DriverStore.\nWindows impide automáticamente borrar cualquier driver que esté en uso.\n\n¿Continuar?", "Confirmar limpieza", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
            return;

        SetBusy(true, $"Eliminando {selected.Count} paquete(s) del DriverStore...");
        try
        {
            var res = await _ps.CleanDriverStoreAsync(selected);
            var ok = res.Count(r => r.Exito);
            var err = res.Count(r => !r.Exito);
            var msg = $"Eliminados: {ok}  |  Omitidos/Error: {err}\n\n" + string.Join("\n", res.Take(15).Select(r => $"{(r.Exito ? "✔" : "✖")} {r.Id}: {r.Resultado}"));
            SetBusy(false, $"Limpieza finalizada ({ok} eliminados).");
            MessageBox.Show(msg, "Limpieza de DriverStore", MessageBoxButton.OK, MessageBoxImage.Information);
            await ScanCacheAsync();
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error limpiando DriverStore.");
            MessageBox.Show(ex.Message, "Limpieza de DriverStore", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private async void CleanTempCache_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        var selected = _cacheTemps.Where(t => t.Selected).ToList();
        if (selected.Count == 0) { MessageBox.Show("Selecciona al menos una carpeta temporal.", "DriverScout"); return; }
        if (selected.Any(t => t.Id != "Descargas") && !EnsureAdministrator("limpiar carpetas temporales de fabricantes en C:\\")) return;

        if (MessageBox.Show($"Se vaciarán {selected.Count} carpeta(s) temporal(es) ({selected.Sum(s => s.TamanoMB):N1} MB).\n¿Continuar?", "Confirmar limpieza", MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
            return;

        SetBusy(true, "Limpiando carpetas temporales...");
        try
        {
            var res = await _ps.CleanTempInstallersAsync(selected.Select(s => s.Id));
            var msg = string.Join("\n", res.Select(r => $"{(r.Exito ? "✔" : "✖")} {r.Id}: {r.Resultado}"));
            SetBusy(false, "Temporales limpiados.");
            MessageBox.Show(msg, "Limpieza de temporales", MessageBoxButton.OK, MessageBoxImage.Information);
            await ScanCacheAsync();
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error limpiando temporales.");
            MessageBox.Show(ex.Message, "Limpieza de temporales", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // ----------------------------------------------------------------------- Kit de Rescate
    private void RefreshDrivesList()
    {
        var list = _profileService.GetAvailableDestinations(_ps.RootDirectory);
        RescueDestCombo.ItemsSource = list;
        if (list.Count > 0) RescueDestCombo.SelectedIndex = 0;
    }

    private void RefreshDrives_Click(object sender, RoutedEventArgs e) => RefreshDrivesList();

    private async void CreateRescueKit_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        if (!EnsureAdministrator("crear el Kit de Rescate")) return;

        if (RescueDestCombo.SelectedItem is not RescueDriveOption dest) return;
        var scope = (RescueScopeCombo.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "Red";
        var includeTool = RescueIncludeToolCheck.IsChecked == true;

        SetBusy(true, "Exportando drivers al Kit de Rescate...");
        try
        {
            var res = await _ps.CreateRescueKitAsync(dest.Ruta, scope, includeTool);
            RescueResultText.Text = $"✔ Kit creado en: {res.Carpeta}\nDrivers exportados: {res.Exportados}  |  Errores: {res.Errores}\nPara usarlo tras formatear: clic derecho en INSTALAR_DRIVERS.cmd → Ejecutar como administrador.";
            SetBusy(false, "Kit de Rescate creado.");
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error creando el Kit de Rescate.");
            MessageBox.Show(ex.Message, "Kit de Rescate", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    // ----------------------------------------------------------------------- Acciones generales
    private async void Export_Click(object sender, RoutedEventArgs e)
    {
        if (_isBusy) return;
        SetBusy(true, "Exportando reporte JSON y CSV...");
        try
        {
            var files = await _ps.ExportReportAsync();
            SetBusy(false, "Reporte exportado.");
            MessageBox.Show("Archivos creados:\n\n" + string.Join("\n", files), "Reporte exportado", MessageBoxButton.OK, MessageBoxImage.Information);
        }
        catch (Exception ex)
        {
            SetBusy(false, "Error al exportar.");
            MessageBox.Show(ex.Message, "Exportar", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private void OpenVendorUrl_Click(object sender, RoutedEventArgs e) => OpenUrl(_profile?.UrlSoporteFabricante);
    private void OpenGpuUrl_Click(object sender, RoutedEventArgs e) => OpenUrl(_profile?.UrlSoporteGpu);

    private static void OpenUrl(string? url)
    {
        if (string.IsNullOrWhiteSpace(url)) return;
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
    }

    private void UpdateAdminIndicator()
    {
        bool admin = PowerShellBridge.IsAdministrator();
        AdminStatusText.Text = admin ? "Modo: Administrador" : "Modo: Usuario";
        AdminStatusText.Foreground = (Brush)FindResource(admin ? "AccentGreen" : "AccentAmber");
        ElevateBtn.Visibility = admin ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Elevate_Click(object sender, RoutedEventArgs e)
    {
        if (PowerShellBridge.RelaunchAsAdministrator())
            Application.Current.Shutdown();
    }

    private bool EnsureAdministrator(string accion)
    {
        if (PowerShellBridge.IsAdministrator()) return true;
        var r = MessageBox.Show($"Para {accion} se necesitan permisos de Administrador.\n\n¿Reabrir DriverScout como Administrador?", "Permisos requeridos", MessageBoxButton.YesNo, MessageBoxImage.Warning);
        if (r == MessageBoxResult.Yes && PowerShellBridge.RelaunchAsAdministrator())
            Application.Current.Shutdown();
        return false;
    }

    private void SetBusy(bool busy, string message)
    {
        _isBusy = busy;
        StatusText.Text = message;
        BusyBar.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
    }
}
