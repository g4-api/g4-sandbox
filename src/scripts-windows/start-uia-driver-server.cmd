@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0drivers\uia-driver-server"
"..\..\runtime\dotnet\dotnet.exe" Uia.DriverServer.dll
