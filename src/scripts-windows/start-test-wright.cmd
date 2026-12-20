@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0bot-utilities\g4-test-wright"
g4-test-wright.exe
