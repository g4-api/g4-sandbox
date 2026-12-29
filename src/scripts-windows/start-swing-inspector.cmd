@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0bot-utilities\swing-inspector-win-x64"
"..\..\runtime\dotnet\dotnet.exe" Swing.DriverServer.Inspector.dll
