@echo off
REM Genera la carpeta portable lista para copiar a una USB (no requiere .NET en la PC destino)
set "ROOT=%~dp0"
set "OUT=%ROOT%portable\DriverScout_Portable"

echo Empaquetando DriverScout Portable (win-x64 autocontenido)...
dotnet publish "%ROOT%dotnet\DriverScout.Desktop\DriverScout.Desktop.csproj" -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:DebugType=None -p:DebugSymbols=false -o "%OUT%"
if errorlevel 1 (
    echo Error al publicar.
    pause
    exit /b 1
)

if not exist "%OUT%\powershell" mkdir "%OUT%\powershell"
copy /y "%ROOT%powershell\*.ps1" "%OUT%\powershell\" >nul
copy /y "%ROOT%powershell\*.psm1" "%OUT%\powershell\" >nul
copy /y "%ROOT%DriverScout.cmd" "%OUT%\DriverScout-Consola.cmd" >nul

echo.
echo Listo! Carpeta portable creada en:
echo   %OUT%
echo Copia toda esa carpeta a tu USB y abre DriverScout.exe en cualquier Windows 10/11 (64 bits).
pause
