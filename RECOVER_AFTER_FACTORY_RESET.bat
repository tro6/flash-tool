@echo off
setlocal EnableExtensions
title Jio STB - factory reset recovery

set "REPO=%~dp0"
set "BASH="
set "SCRIPT=%REPO%scripts\recover_after_factory_reset.sh"

if not exist "%SCRIPT%" (
    echo.
    echo [!] scripts\recover_after_factory_reset.sh is missing.
    echo.
    pause
    exit /b 1
)

if exist "%ProgramFiles%\Git\bin\bash.exe" set "BASH=%ProgramFiles%\Git\bin\bash.exe"
if not defined BASH if exist "%ProgramFiles(x86)%\Git\bin\bash.exe" set "BASH=%ProgramFiles(x86)%\Git\bin\bash.exe"
if not defined BASH if exist "%LOCALAPPDATA%\Programs\Git\bin\bash.exe" set "BASH=%LOCALAPPDATA%\Programs\Git\bin\bash.exe"
if not defined BASH if exist "%ProgramW6432%\Git\bin\bash.exe" set "BASH=%ProgramW6432%\Git\bin\bash.exe"
if not defined BASH for /f "delims=" %%I in ('where bash 2^>nul ^| findstr /i /v "\Windows\System32\"') do if not defined BASH set "BASH=%%I"

if not defined BASH (
    echo.
    echo [!] Git Bash was not found. Install Git for Windows or run the script from WSL/Linux.
    echo.
    pause
    exit /b 1
)

set "MSYS_NO_PATHCONV=1"
"%BASH%" "%SCRIPT%" %*
set "RC=%ERRORLEVEL%"
echo.
if not "%RC%"=="0" echo [i] recovery exited with code %RC%
pause
endlocal & exit /b %RC%
