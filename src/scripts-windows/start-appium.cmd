@echo off
rem Starts the Appium server from the sandbox for G4 Android sessions, on Appium's default address and port
rem (0.0.0.0:4723); arguments are passed to Appium, for example --port 4724.
rem APPIUM_HOME keeps the installed drivers (UiAutomator2) inside the sandbox instead of the user profile.
rem The UiAutomator2 driver needs the Android SDK (adb, apksigner, aapt2). The launcher uses the sandbox's bundled SDK
rem (android\ at the sandbox root) unless ANDROID_HOME or ANDROID_SDK_ROOT already names another SDK.
setlocal

set "SCRIPT_DIR=%~dp0"
set "APPIUM_MAIN=%SCRIPT_DIR%runtime\nodejs\node_modules\appium\index.js"

if not exist "%APPIUM_MAIN%" (
    echo [ERROR] Appium was not found at "%APPIUM_MAIN%".
    echo [ERROR] This sandbox was published without Appium.
    exit /b 1
)

set "APPIUM_HOME=%SCRIPT_DIR%appium-home"
set "APPIUM_PACKAGE=%SCRIPT_DIR%runtime\nodejs\node_modules\appium"

rem Appium links its own package into every installed extension (node_modules\appium) and records each extension's
rem installPath in its manifest. Both are absolute paths, so re-create the links for this sandbox folder and drop the
rem cached manifest, which Appium rebuilds from appium-home on start. This keeps a moved or copied sandbox working.
for /d %%E in ("%APPIUM_HOME%\node_modules\*") do (
    if exist "%%E\node_modules\" (
        rmdir "%%E\node_modules\appium" 2>nul
        mklink /J "%%E\node_modules\appium" "%APPIUM_PACKAGE%" >nul 2>nul
    )
)
del /q "%APPIUM_HOME%\node_modules\.cache\appium\extensions.yaml" 2>nul

if not defined JAVA_HOME if exist "%SCRIPT_DIR%runtime\jdk\bin\java.exe" set "JAVA_HOME=%SCRIPT_DIR%runtime\jdk"
if not defined ANDROID_HOME if defined ANDROID_SDK_ROOT set "ANDROID_HOME=%ANDROID_SDK_ROOT%"
if not defined ANDROID_HOME if exist "%SCRIPT_DIR%android\platform-tools\adb.exe" set "ANDROID_HOME=%SCRIPT_DIR%android"
if not defined ANDROID_HOME (
    echo [WARNING] No Android SDK was found in "%SCRIPT_DIR%android", and ANDROID_HOME and ANDROID_SDK_ROOT are not set.
    echo [WARNING] Appium starts, but Android sessions need the Android SDK.
)
if defined ANDROID_HOME if not defined ANDROID_SDK_ROOT set "ANDROID_SDK_ROOT=%ANDROID_HOME%"

"%SCRIPT_DIR%runtime\nodejs\node.exe" "%APPIUM_MAIN%" %*
exit /b %ERRORLEVEL%
