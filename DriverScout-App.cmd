@echo off
REM Lanzador de DriverScout (App de escritorio WPF)
set "EXE=%~dp0dotnet\DriverScout.Desktop\bin\Release\net10.0-windows\DriverScout.exe"
if not exist "%EXE%" (
    echo Compilando DriverScout Desktop por primera vez...
    dotnet build "%~dp0dotnet\DriverScout.Desktop\DriverScout.Desktop.csproj" -c Release
    if errorlevel 1 (
        echo Error al compilar. Verifica que tengas instalado .NET SDK.
        pause
        exit /b 1
    )
)
start "" "%EXE%"
