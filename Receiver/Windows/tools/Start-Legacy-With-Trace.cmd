@echo off
REM
REM  Start-Legacy-With-Trace.cmd
REM  LogCast
REM
REM  Purpose: starts the .NET 6 legacy build with tracing switched on, so a failure on
REM  Windows 7 still produces a log to read.
REM
REM  Copyright (c) 2024 Rain Tan - see LICENSE for the MIT terms.
REM  SPDX-License-Identifier: MIT
REM

setlocal EnableExtensions DisableDelayedExpansion
cd /d "%~dp0"
if errorlevel 1 goto packageDirectoryFailed
if not exist "CastLogger.LegacyWin7.exe" (
  echo ERROR: CastLogger.LegacyWin7.exe is missing from "%~dp0".
  echo Copy this script beside CastLogger.LegacyWin7.exe before running it.
  pause
  exit /b 2
)
set "castloggerLegacyExe=%~dp0CastLogger.LegacyWin7.exe"
set "castloggerTraceRoot=%LOCALAPPDATA%\CastLogger\Startup"
if not defined LOCALAPPDATA set "castloggerTraceRoot=%TEMP%\CastLogger\Startup"
if not exist "%castloggerTraceRoot%" mkdir "%castloggerTraceRoot%" >nul 2>&1
if exist "%castloggerTraceRoot%" goto selectRunDirectory
if not defined TEMP goto logDirectoryFailed
set "castloggerTraceRoot=%TEMP%\CastLogger\Startup"
if not exist "%castloggerTraceRoot%" mkdir "%castloggerTraceRoot%" >nul 2>&1
if not exist "%castloggerTraceRoot%" goto logDirectoryFailed

:selectRunDirectory
rem A new directory keeps previous launch evidence intact. No date parsing is used.
set "castloggerRunDirectory=%castloggerTraceRoot%\run-%RANDOM%-%RANDOM%"
if exist "%castloggerRunDirectory%" goto selectRunDirectory
mkdir "%castloggerRunDirectory%" >nul 2>&1
if not exist "%castloggerRunDirectory%" goto logDirectoryFailed

> "%castloggerRunDirectory%\system.txt" echo CastLogger Windows 7 launch diagnostics
>> "%castloggerRunDirectory%\system.txt" echo Log created: %DATE% %TIME%
>> "%castloggerRunDirectory%\system.txt" echo Executable: "%castloggerLegacyExe%"
>> "%castloggerRunDirectory%\system.txt" echo Script: "%~f0"
ver >> "%castloggerRunDirectory%\system.txt"
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v ProductName >> "%castloggerRunDirectory%\system.txt" 2>&1
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CurrentVersion >> "%castloggerRunDirectory%\system.txt" 2>&1
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CurrentBuildNumber >> "%castloggerRunDirectory%\system.txt" 2>&1
reg query "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion" /v CSDVersion >> "%castloggerRunDirectory%\system.txt" 2>&1
reg query "HKLM\SYSTEM\CurrentControlSet\Control\Windows" /v CSDVersion >> "%castloggerRunDirectory%\system.txt" 2>&1
rem WMIC can write Unicode text, so keep its output in a separate file.
wmic os get Caption,Version,ServicePackMajorVersion,ServicePackMinorVersion,OSArchitecture /value > "%castloggerRunDirectory%\os-wmi.txt" 2>&1
>> "%castloggerRunDirectory%\system.txt" echo OS WMI query exit code: %ERRORLEVEL%
>> "%castloggerRunDirectory%\system.txt" echo Process architecture: %PROCESSOR_ARCHITECTURE%
>> "%castloggerRunDirectory%\system.txt" echo Native architecture if running under WOW64: %PROCESSOR_ARCHITEW6432%
certutil -hashfile "%castloggerLegacyExe%" SHA256 > "%castloggerRunDirectory%\exe-sha256.txt" 2>&1
>> "%castloggerRunDirectory%\system.txt" echo Executable checksum command exit code: %ERRORLEVEL%

set "COREHOST_TRACE=1"
set "COREHOST_TRACEFILE=%castloggerRunDirectory%\corehost-startup.log"
set "COREHOST_TRACE_VERBOSITY=4"
set "CASTLOGGER_STARTUP_DIRECTORY=%castloggerRunDirectory%"
echo Starting CastLogger with startup tracing.
echo If a Windows crash dialog appears, close it so this script can finish collecting logs.
>> "%castloggerRunDirectory%\system.txt" echo Launch started: %DATE% %TIME%
rem CMD waits for a GUI executable when it is invoked directly from a batch file.
"%castloggerLegacyExe%" > "%castloggerRunDirectory%\application-output.txt" 2>&1
set "castloggerExitCode=%ERRORLEVEL%"
>> "%castloggerRunDirectory%\system.txt" echo Launch ended: %DATE% %TIME%
>> "%castloggerRunDirectory%\system.txt" echo Application exit code: %castloggerExitCode%

rem These providers report both managed failures and native Windows loader crashes.
rem Use the newest 40 entries from the last hour; no administrator changes are made.
wevtutil qe Application /q:"*[System[(Provider[@Name='.NET Runtime'] or Provider[@Name='Application Error'] or Provider[@Name='Windows Error Reporting']) and TimeCreated[timediff(@SystemTime) <= 3600000]]]" /c:40 /rd:true /f:text > "%castloggerRunDirectory%\crash-events.txt" 2>&1
>> "%castloggerRunDirectory%\system.txt" echo Application event query exit code: %ERRORLEVEL%
>> "%castloggerRunDirectory%\system.txt" echo Event query: newest 40 .NET Runtime, Application Error, or Windows Error Reporting events from the last hour.
if not exist "%COREHOST_TRACEFILE%" >> "%castloggerRunDirectory%\system.txt" echo No .NET host trace was created. A native loader failure may occur before host tracing starts.
>> "%castloggerRunDirectory%\system.txt" echo Collection ended: %DATE% %TIME%

echo.
echo Application exit code: %castloggerExitCode%
echo Diagnostics saved in:
echo "%castloggerRunDirectory%"
echo The managed startup report is startup-managed.log, when available.
echo Send the files from this run folder, along with the exact Windows error text.
pause
exit /b %castloggerExitCode%

:packageDirectoryFailed
echo ERROR: Cannot open the package directory "%~dp0".
pause
exit /b 2

:logDirectoryFailed
echo ERROR: Cannot create a diagnostic folder under "%castloggerTraceRoot%".
echo Check that the current Windows user can write to LOCALAPPDATA or TEMP.
pause
exit /b 3
