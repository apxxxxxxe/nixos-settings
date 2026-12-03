@echo off
REM Re-apply the declarative WinGet configuration to this VM.
REM The elevated (admin) process cannot see the per-user Z: mapping,
REM so copy the files to a local temp directory first, then elevate.

set "SRC=%~dp0"
set "DST=%TEMP%\nixos-provision"

if exist "%DST%" rmdir /s /q "%DST%"
mkdir "%DST%"
copy /y "%SRC%provision.ps1" "%DST%\" >nul
copy /y "%SRC%winget-config.yaml" "%DST%\" >nul

powershell -NoProfile -Command "Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-NoExit','-File','%DST%\provision.ps1'"
