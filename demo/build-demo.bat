@echo off
REM ===========================================================================
REM  Build the demo host program.
REM
REM  Produces expertdemo.exe next to this script.
REM
REM  Notes:
REM
REM  1) -WG builds a GUI-subsystem exe. Without it the exe is a console
REM     program and Windows pops up a black window behind the form on every
REM     double-click. --seed still works from a command line because the
REM     program attaches to the parent console at runtime (see ConOut).
REM
REM  2) -Fu paths are absolute. Relative ones depend on the compiler's
REM     working directory and break as soon as the project is moved.
REM
REM  The FPC and Lazarus locations below are auto-detected. Override them
REM  with the environment variables FPC_EXE and LAZ_DIR if your install
REM  lives somewhere else.
REM ===========================================================================
setlocal enabledelayedexpansion
cd /d "%~dp0"

REM ---------- locate the compiler ----------
if not "%FPC_EXE%"=="" (
  set "FPC=%FPC_EXE%"
) else (
  set "FPC="
  for %%D in (E D C) do (
    if "!FPC!"=="" (
      if exist "%%D:\lazarus\fpc\3.2.2\bin\i386-win32\fpc.exe" (
        set "FPC=%%D:\lazarus\fpc\3.2.2\bin\i386-win32\fpc.exe"
      )
    )
  )
  if "!FPC!"=="" (
    for /f "delims=" %%P in ('where fpc 2^>nul') do (
      if "!FPC!"=="" set "FPC=%%P"
    )
  )
)

if not exist "%FPC%" (
  echo.
  echo [FAILED] Cannot find the Free Pascal compiler.
  echo.
  echo   Set FPC_EXE to the full path of fpc.exe, for example:
  echo     set FPC_EXE=C:\lazarus\fpc\3.2.2\bin\i386-win32\fpc.exe
  echo.
  endlocal
  exit /b 1
)

REM ---------- locate the Lazarus LCL units ----------
if not "%LAZ_DIR%"=="" (
  set "LAZ=%LAZ_DIR%"
) else (
  set "LAZ="
  for %%D in (E D C) do (
    if "!LAZ!"=="" (
      if exist "%%D:\lazarus\lcl\units\i386-win32" (
        set "LAZ=%%D:\lazarus"
      )
    )
  )
)

if not exist "%LAZ%\lcl\units\i386-win32" (
  echo.
  echo [FAILED] Cannot find the Lazarus LCL units.
  echo.
  echo   Set LAZ_DIR to the Lazarus root, for example:
  echo     set LAZ_DIR=C:\lazarus
  echo.
  endlocal
  exit /b 1
)

REM ---------- build ----------
if not exist "%~dp0..\lib" mkdir "%~dp0..\lib"
if not exist "%~dp0..\lib\demo" mkdir "%~dp0..\lib\demo"

set "SRCDIR=%~dp0..\src"
set "LOGFILE=%~dp0build.log"
set "FLAGS=-Mobjfpc -Sh -FcUTF8 -vew -O- -WG"
set "FLAGS=%FLAGS% -Fu%SRCDIR%"
set "FLAGS=%FLAGS% -Fu%~dp0"
set "FLAGS=%FLAGS% -Fu%LAZ%\lcl\units\i386-win32"
set "FLAGS=%FLAGS% -Fu%LAZ%\lcl\units\i386-win32\win32"
set "FLAGS=%FLAGS% -Fu%LAZ%\components\lazutils\lib\i386-win32"
set "FLAGS=%FLAGS% -Fu%LAZ%\packager\units\i386-win32"
set "FLAGS=%FLAGS% -FU%~dp0..\lib\demo"

echo Compiler: %FPC%
echo Lazarus : %LAZ%
echo Building  expertdemo.exe ...
echo.

"%FPC%" %FLAGS% -oexpertdemo.exe "%~dp0expertdemo.lpr" > "%LOGFILE%" 2>&1

findstr /i /c:"Fatal:" /c:"Error:" "%LOGFILE%" >nul 2>&1
if not errorlevel 1 (
  echo ---- errors ----
  findstr /i /c:"Fatal:" /c:"Error:" "%LOGFILE%"
  echo.
  echo [FAILED] See errors above. Full log kept at build.log
  endlocal
  exit /b 1
)

findstr /i "lines compiled" "%LOGFILE%"
del /q "%LOGFILE%" 2>nul

if exist "%~dp0expertdemo.exe" (
  echo.
  echo [done] %~dp0expertdemo.exe
  endlocal
) else (
  echo.
  echo [FAILED] expertdemo.exe was not produced
  endlocal
  exit /b 1
)
