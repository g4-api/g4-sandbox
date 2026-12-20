@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0bot-utilities\uia-path-finder-win-x64"
"..\..\runtime\dotnet\dotnet.exe" G4.Recorders.Uia.PathFinder.dll
