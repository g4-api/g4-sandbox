@echo off
rem add-runtime.cmd - points the current command window at the sandbox's own runtimes.
rem
rem Usage:   call "%~dp0add-runtime.cmd"
rem Effect:  sets JAVA_HOME, DOTNET_ROOT, ANDROID_HOME and ANDROID_SDK_ROOT to the runtimes under runtime\ and puts
rem          their tool folders (and the bundled curl) at the front of PATH. The values always replace what the caller
rem          had, so a stale JAVA_HOME or ANDROID_HOME can never win over the sandbox. A runtime the sandbox was
rem          published without is skipped and the caller's value for it is left unchanged.
rem Note:    this file deliberately has no setlocal, so the values reach the caller. The caller must run
rem          setlocal first, otherwise the values stay in the user's command window.
rem Runtimes: runtime\jdk, runtime\dotnet, runtime\nodejs, runtime\git and runtime\android (platform-tools and the
rem          newest build-tools); bot-utilities\curl.

set "G4_RUNTIME_ROOT=%~dp0runtime"
set "G4_RUNTIME_PATH="

rem Java: the JDK is used by the Selenium grid, Appium and every VS Code extension that needs Java (SonarQube for IDE).
if exist "%G4_RUNTIME_ROOT%\jdk\bin\java.exe" (
    set "JAVA_HOME=%G4_RUNTIME_ROOT%\jdk"
    call :AddFolder "%G4_RUNTIME_ROOT%\jdk\bin"
)

rem .NET: the host that runs the Hub, the driver servers and the recorders.
if exist "%G4_RUNTIME_ROOT%\dotnet\dotnet.exe" (
    set "DOTNET_ROOT=%G4_RUNTIME_ROOT%\dotnet"
    call :AddFolder "%G4_RUNTIME_ROOT%\dotnet"
)

rem Node.js: node, npm and the globally installed packages (Appium) all live in the runtime folder itself.
if exist "%G4_RUNTIME_ROOT%\nodejs\node.exe" call :AddFolder "%G4_RUNTIME_ROOT%\nodejs"

rem Git: the portable Git for Windows.
if exist "%G4_RUNTIME_ROOT%\git\cmd\git.exe" call :AddFolder "%G4_RUNTIME_ROOT%\git\cmd"

rem Android SDK: adb, apksigner and aapt2. ANDROID_SDK_ROOT is the older name that some tools still read.
if exist "%G4_RUNTIME_ROOT%\android\platform-tools\adb.exe" (
    set "ANDROID_HOME=%G4_RUNTIME_ROOT%\android"
    set "ANDROID_SDK_ROOT=%G4_RUNTIME_ROOT%\android"
    call :AddFolder "%G4_RUNTIME_ROOT%\android\platform-tools"
    call :AddLatestBuildTools "%G4_RUNTIME_ROOT%\android\build-tools"
)

rem curl: the bundled copy wins over the Windows one for VS Code terminals and the bots they start.
if exist "%~dp0bot-utilities\curl\curl.exe" call :AddFolder "%~dp0bot-utilities\curl"

rem Put every folder found at the front of PATH in one step, in the order they were added.
if defined G4_RUNTIME_PATH set "PATH=%G4_RUNTIME_PATH%%PATH%"

set "G4_RUNTIME_ROOT="
set "G4_RUNTIME_PATH="
set "G4_PATH_PROBE="
set "G4_PATH_FOLDER="
set "G4_PATH_STRIPPED="
exit /b 0

rem Queues one folder for the front of PATH unless PATH already holds it.
:AddFolder
set "G4_PATH_FOLDER=%~1"
set "G4_PATH_PROBE=;%PATH%;"
rem The folder name cannot sit inside a %%var:old=new%% pattern directly, so it is expanded a second time by call.
call set "G4_PATH_STRIPPED=%%G4_PATH_PROBE:;%G4_PATH_FOLDER%;=%%"
if /i not "%G4_PATH_STRIPPED%"=="%G4_PATH_PROBE%" exit /b 0
set "G4_RUNTIME_PATH=%G4_RUNTIME_PATH%%G4_PATH_FOLDER%;"
exit /b 0

rem Queues the newest build-tools version folder (the last one in name order; the sandbox ships a single version).
:AddLatestBuildTools
set "G4_BUILD_TOOLS="
for /d %%V in ("%~1\*") do set "G4_BUILD_TOOLS=%%~fV"
if defined G4_BUILD_TOOLS call :AddFolder "%G4_BUILD_TOOLS%"
set "G4_BUILD_TOOLS="
exit /b 0
