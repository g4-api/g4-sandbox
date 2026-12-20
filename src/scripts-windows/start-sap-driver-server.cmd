@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0drivers\sap-driver-server"
"..\..\runtime\dotnet\dotnet.exe" Sap.DriverServer.dll
