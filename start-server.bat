@echo off
setlocal
cd /d "%~dp0"
title Uncreate+ Server
if not exist "UncreatePlusServer.exe" (
  echo Run this launcher from the extracted Windows release folder.
  pause
  exit /b 1
)
echo Uncreate+  /  Choose a project
echo [1] Lobby      7888
echo [2] Main Game  7890
echo [3] Chapter 2  7892
choice /c 123 /n /m "Project: "
if errorlevel 4 exit /b 1
if errorlevel 3 (
 set "project=Chapter2"
 set "port=7892"
) else if errorlevel 2 (
 set "project=MainGame"
 set "port=7890"
) else (
 set "project=Lobby"
 set "port=7888"
)
echo [1] This computer only
echo [2] Radmin VPN - trusted teammates
choice /c 12 /n /m "Network: "
if errorlevel 3 exit /b 1
if errorlevel 2 goto vpn
set "addr=127.0.0.1"
goto launch
:vpn
set "addr="
for /f "delims=" %%i in ('powershell.exe -NoProfile -Command "Get-NetIPAddress -InterfaceAlias 'Radmin VPN' -AddressFamily IPv4 -AddressState Preferred -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty IPAddress"') do set "addr=%%i"
if not defined addr (
 echo No Radmin VPN address found. Check the adapter and try again.
 pause
 exit /b 1
)
:launch
title Uncreate+ - %project%
echo.
echo Studio address: %addr%:%port%
echo Access keys: data\%project%\keys.local.json
echo Keep Owner private. Never share the whole keys file.
echo.
"%~dp0UncreatePlusServer.exe" --port %port% --bind "%addr%" --data "data\%project%"
pause
