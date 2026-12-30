@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0drivers\swing-driver-server"
"..\..\runtime\dotnet\dotnet.exe" Swing.DriverServer.dll
