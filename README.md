# DriverScout

Herramienta para **analizar** los drivers de un equipo Windows y **actualizarlos**
solo desde fuentes oficiales (HP, Windows Update, Microsoft).

| Edición | Para quién | Estado |
|---|---|---|
| `powershell/` – Consola | El usuario que quiere algo rápido: menú, eliges y listo | ✅ Fase 1 + Fase 2 |
| `dotnet/` – App de escritorio (C# WPF) | Interfaz gráfica con detección automática de marca y perfil guardado | ✅ v0.3 |

## Uso rápido

- **App de escritorio (C# WPF)**: doble clic en **`DriverScout-App.cmd`**
  - En la **primera ejecución** detecta automáticamente tu equipo (marca, modelo, hardware y fuentes oficiales) y guarda el perfil en `cache/perfil_equipo.json`.
  - En las siguientes ejecuciones abre directo con tu perfil y se adapta automáticamente si lo ejecutas en otra PC.
- **Consola (PowerShell)**: doble clic en **`DriverScout.cmd`**, o desde PowerShell:

```powershell
.\DriverScout.cmd                                       # menú interactivo
.\DriverScout.cmd -Completo                             # análisis sin menú
.\DriverScout.cmd -Completo -WindowsUpdate -HP -Exportar
```

En el menú se pueden elegir varias opciones a la vez: `1,3,H` o `1-4`. `A` = análisis completo.

Para analizar no hace falta ser administrador. Para instalar (`I`, `W`, `K`) sí; el menú ofrece reabrirse como administrador.

## Fase 1 – Análisis

| Opción | Qué muestra |
|---|---|
| `1` | Equipo: marca, modelo, serie, SKU y plataforma (HP), BIOS, Windows, CPU, GPU, RAM |
| `2` | Adaptadores de red físicos y su driver |
| `3` | Dispositivos sin driver (código 28), deshabilitados o con error, con su Hardware ID |
| `4` / `5` | Antigüedad de drivers: `Reciente` (<2 años), `Revisar` (2–4), `Antiguo` (>4), `Generico` (de Windows) |
| `6` | Visual C++ Redistributables y .NET |
| `7` | Drivers pendientes en Windows Update (solo consulta) |
| `8` | Exporta JSON (para la app C#) y CSV (Excel) en `reportes/` |

## Fase 2 – Actualizar

| Opción | Qué hace | Fuente oficial |
|---|---|---|
| `H` | Compara tus drivers y BIOS con el catálogo oficial del fabricante (**HP / Dell / Lenovo**) | HP (`hpia.hpcloud.hp.com`), Dell (`downloads.dell.com`), Lenovo (`download.lenovo.com`) |
| `D` | Descarga los paquetes elegidos y valida hash + firma digital | Servidores oficiales HTTPS |
| `I` | Instala los paquetes en modo silencioso, después de crear un punto de restauración. **El BIOS nunca se instala solo** | — |
| `W` | Descarga e instala los drivers pendientes de Windows Update | API oficial de Windows Update Agent |
| `V` | Compara VC++ instalado con la última versión y ofrece instalarla | `aka.ms/vc14` (Microsoft) |
| `K` | **Kit de rescate**: exporta los drivers (solo red o todos) a una USB, con `INSTALAR_DRIVERS.cmd` | Drivers ya instalados (`pnputil`) |
| `L` | **Limpieza de caché**: elimina versiones obsoletas en Windows DriverStore y temporales de instaladores (HP, AMD, NVIDIA, Dell, Lenovo, Intel) | `pnputil /delete-driver` (sin `/force`) |

**Seguridad:** cada archivo descargado se valida con el **SHA256 publicado por HP** y con la
**firma digital** del fabricante (`HP Inc.` / `Microsoft Corporation`). Si la validación falla, el archivo se borra.
El catálogo de HP también se valida por firma antes de usarlo.

## Estructura

```
DriverScout/
├─ DriverScout-App.cmd           lanzador de la app de escritorio (C# WPF)
├─ DriverScout.cmd               lanzador de consola (PowerShell)
├─ dotnet/
│  └─ DriverScout.Desktop/       app WPF (.NET 10) con detección automática
├─ powershell/
│  ├─ DriverScout.ps1            menú de consola / modo directo
│  ├─ DriverScout.Core.psm1      Fase 1: análisis (devuelve objetos)
│  └─ DriverScout.Update.psm1    Fase 2: catálogo HP, descargas, instalación, kit
├─ cache/                        perfil del equipo + catálogo HP (12 h)
├─ descargas/                    SoftPaqs de HP y VC++ ya verificados
└─ reportes/                     se crea al exportar
```

## Hoja de ruta

- [x] Fase 1: análisis
- [x] Fase 2: HP + Dell + Lenovo + Windows Update + VC++ + kit de rescate + limpieza de caché
- [x] **App C# (WPF)**: interfaz gráfica con detección automática de equipo y perfil guardado
- [x] Empaquetado portable autocontenido para USB (`Empaquetar-Portable.cmd` → `portable/DriverScout_Portable/`)
