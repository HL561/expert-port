@echo off
rem ===========================================================================
rem  Reset the demo to a clean state.
rem
rem  Deletes the runtime data (.wzxp) and logs, then re-seeds the example
rem  experts and team. Use this when you have been poking at the UI and
rem  want the shipped example back.
rem
rem  Keeps: expertdemo.exe, source, ..\src, ..\skills
rem  Wipes: .wzxp\  logs\
rem ===========================================================================
setlocal
cd /d "%~dp0"

if not exist expertdemo.exe (
  echo [ERROR] expertdemo.exe not found. Run build-demo.bat first.
  exit /b 1
)

echo Removing runtime data ...
if exist .wzxp rmdir /s /q .wzxp
if exist logs rmdir /s /q logs

echo Re-seeding example data ...
expertdemo.exe --seed
if errorlevel 1 (
  echo [ERROR] seeding failed
  exit /b 1
)

echo.
echo Done. Run expertdemo.exe to open the UI.
