@echo off
REM ===========================================================================
REM  Build check for the expert/team module.
REM
REM  Compiles the 6 core units one by one. All must succeed for the module
REM  to be considered portable -- any "Can't find unit" means a missing
REM  dependency that has to be copied over from the source tree.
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
if not exist "%~dp0lib" mkdir "%~dp0lib"
if not exist "%~dp0lib\chk" mkdir "%~dp0lib\chk"

set "SRCDIR=%~dp0src"
set "FLAGS=-Mobjfpc -Sh -FcUTF8 -vew -O-"
set "FLAGS=%FLAGS% -Fu%SRCDIR%"
set "FLAGS=%FLAGS% -Fu%LAZ%\lcl\units\i386-win32"
set "FLAGS=%FLAGS% -Fu%LAZ%\lcl\units\i386-win32\win32"
set "FLAGS=%FLAGS% -Fu%LAZ%\components\lazutils\lib\i386-win32"
set "FLAGS=%FLAGS% -Fu%LAZ%\packager\units\i386-win32"
set "FLAGS=%FLAGS% -FU%~dp0lib\chk"

echo Compiler: %FPC%
echo Lazarus : %LAZ%

set "BAD=0"
set "LOGFILE=%~dp0build.log"

for %%u in (wxexpert wxteamrun wxteamflow wxflowstore wxflowview wxexpdlg) do (
  echo.
  echo === %%u ===
  "%FPC%" %FLAGS% "%~dp0src\%%u.pas" > "%LOGFILE%" 2>&1
  findstr /i /c:"Fatal:" /c:"Error:" "%LOGFILE%" >nul 2>&1
  if errorlevel 1 (
    echo   OK
  ) else (
    echo   FAILED
    findstr /i /c:"Fatal:" /c:"Error:" "%LOGFILE%"
    set "BAD=1"
  )
)

del /q "%LOGFILE%" 2>nul

echo.
if "%BAD%"=="0" (
  echo RESULT: all 6 core units compiled
  endlocal
) else (
  echo RESULT: FAILED - see errors above
  endlocal
  exit /b 1
)
