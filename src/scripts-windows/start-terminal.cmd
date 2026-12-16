@echo off
setlocal

rem Put the bundled curl first on PATH so the terminal uses it instead of the Windows copy.
if exist "%~dp0bot-utilities\curl\curl.exe" set "PATH=%~dp0bot-utilities\curl;%PATH%"

set "WT_EXE=%~dp0bot-utilities\windows-terminal\wt.exe"

if not exist "%WT_EXE%" (
    echo Bundled Windows Terminal was not found: "%WT_EXE%"
    exit /b 1
)

start "" "%WT_EXE%" -w new -d "%~dp0."

endlocal
