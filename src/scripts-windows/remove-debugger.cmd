@echo off
rem remove-debugger.cmd - deletes Microsoft's vsdbg debugger from this sandbox, so the sandbox can be passed on.
rem
rem Usage:  remove-debugger.cmd
rem Why:    the builder downloads vsdbg from Microsoft for use on the machine that builds the sandbox. Microsoft's license
rem         for it allows use with VS Code but does not allow sharing it or offering it to others, so remove it before a
rem         sandbox leaves your machines.
rem Effect: deletes bot-utilities\vs-code\data\home\.vscode-csharp-dev-tools\debuggers and nothing else. The folder above it
rem         also holds your own C# Dev Tools diagrams, which stay. Nothing else in the sandbox changes.
rem After:  the next time VS Code starts with internet access the extension downloads the debugger again into the same
rem         folder, so whoever uses the sandbox gets their own copy from Microsoft. Without internet access the extension
rem         reports that the debugger could not be installed and C# debugging is unavailable; everything else works.
rem Exit:   0 when the debugger is gone (or was not there), 1 when it could not be deleted (close VS Code and run again).
setlocal

set "DEBUGGER_FOLDER=%~dp0bot-utilities\vs-code\data\home\.vscode-csharp-dev-tools\debuggers"

if not exist "%DEBUGGER_FOLDER%\" (
    echo This sandbox holds no debugger; nothing to remove.
    exit /b 0
)

echo Removing "%DEBUGGER_FOLDER%"
rmdir /s /q "%DEBUGGER_FOLDER%"

if exist "%DEBUGGER_FOLDER%\" (
    echo [ERROR] Could not delete "%DEBUGGER_FOLDER%". Close VS Code and run this script again.
    exit /b 1
)

echo The debugger was removed. VS Code downloads it again on its next start when it has internet access.
exit /b 0
