@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0bot-utilities\swing-inspector-x64"
"G4 Swing Inspector.exe"
