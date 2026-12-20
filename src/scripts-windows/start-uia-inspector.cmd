@echo off
setlocal
call "%~dp0add-runtime.cmd"
cd /d "%~dp0bot-utilities\accessibility-insights-win-x64"
AccessibilityInsights.exe