@echo off
REM Lanzador de DriverScout (evita problemas con la política de ejecución de scripts)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0powershell\DriverScout.ps1" %*
