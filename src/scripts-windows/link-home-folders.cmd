@echo off
rem link-home-folders.cmd - keeps folders that an extension insists on creating in the user's profile inside the sandbox.
rem
rem Usage:   call "%~dp0link-home-folders.cmd"
rem Why:     VS Code portable mode moves VS Code's own folders into bot-utilities\vs-code\data, but an extension may still
rem          write to %USERPROFILE%. C# Dev Tools keeps its debugger and diagrams in %USERPROFILE%\.vscode-csharp-dev-tools.
rem Effect:  %USERPROFILE%\.vscode-csharp-dev-tools becomes a junction to bot-utilities\vs-code\data\home\.vscode-csharp-dev-tools,
rem          so what the extension writes there lands in the sandbox and travels with it. A junction needs no administrator
rem          rights, and the profile holds only the link.
rem Existing: a real folder of that name is moved into the sandbox first (nothing is lost), a junction to another sandbox
rem          is pointed at this one, and a junction that is already right is left alone so a running VS Code is not disturbed.
rem Failure: a problem (a volume without junction support, a locked file) prints a warning and the launcher carries on,
rem          because the link is a convenience and VS Code itself works without it.
rem Note:    this file has no setlocal, like add-runtime.cmd, and clears every variable it sets.

set "G4_HOME_LINK_ROOT=%~dp0bot-utilities\vs-code\data\home"

if not defined USERPROFILE exit /b 0
if not exist "%~dp0bot-utilities\vs-code\data\" exit /b 0

call :LinkFolder ".vscode-csharp-dev-tools"

set "G4_HOME_LINK_ROOT="
exit /b 0

rem Links one folder of the profile to the same name under the sandbox's home mirror.
:LinkFolder
set "G4_LINK=%USERPROFILE%\%~1"
set "G4_TARGET=%G4_HOME_LINK_ROOT%\%~1"

rem Leave a junction that already points here alone; dir /AL lists the links of the profile with their targets.
set "G4_CURRENT="
for /f "tokens=2 delims=[]" %%T in ('dir "%USERPROFILE%" /AL 2^>nul ^| findstr /C:" %~1 ["') do set "G4_CURRENT=%%T"
if /i "%G4_CURRENT%"=="%G4_TARGET%" if exist "%G4_TARGET%\" call :ClearLinkVariables & exit /b 0

if not exist "%G4_TARGET%\" mkdir "%G4_TARGET%"

rem Remove a link to another place, or an empty folder; rmdir cannot remove a folder that still holds files.
rmdir "%G4_LINK%" 2>nul

rem A real folder with content is moved into the sandbox first, so a debugger installed earlier is kept.
if exist "%G4_LINK%\" (
    robocopy "%G4_LINK%" "%G4_TARGET%" /E /MOVE /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
    if errorlevel 8 (
        echo [WARNING] Could not move "%G4_LINK%" into the sandbox; it stays where it is.
        call :ClearLinkVariables
        exit /b 0
    )
    rmdir "%G4_LINK%" 2>nul
)

mklink /J "%G4_LINK%" "%G4_TARGET%" >nul 2>nul
if errorlevel 1 echo [WARNING] Could not link "%G4_LINK%" to "%G4_TARGET%"; the extension will use the profile folder.

call :ClearLinkVariables
exit /b 0

rem Clears the variables of LinkFolder.
:ClearLinkVariables
set "G4_LINK="
set "G4_TARGET="
set "G4_CURRENT="
exit /b 0
