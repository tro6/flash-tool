@echo off
setlocal EnableExtensions
title Jio STB JMSB200A - end-to-end menu

set "REPO=%~dp0"
set "BASH="
set "SCRIPT=%REPO%scripts\jio_stb_menu.sh"

rem --- Big APK/zips are fetched on demand by the menu (GitHub release) ------

if not exist "%SCRIPT%" (
    echo.
    echo [!] scripts\jio_stb_menu.sh is missing next to this launcher.
    echo.
    pause
    exit /b 1
)

rem --- locate a real Git Bash (avoid the WSL stub in System32) -------------
if exist "%ProgramFiles%\Git\bin\bash.exe" set "BASH=%ProgramFiles%\Git\bin\bash.exe"
if not defined BASH if exist "%ProgramFiles(x86)%\Git\bin\bash.exe" set "BASH=%ProgramFiles(x86)%\Git\bin\bash.exe"
if not defined BASH if exist "%LOCALAPPDATA%\Programs\Git\bin\bash.exe" set "BASH=%LOCALAPPDATA%\Programs\Git\bin\bash.exe"
if not defined BASH if exist "%ProgramW6432%\Git\bin\bash.exe" set "BASH=%ProgramW6432%\Git\bin\bash.exe"

if not defined BASH (
    for /f "delims=" %%I in ('where bash 2^>nul ^| findstr /i /v "\\Windows\\System32\\"') do (
        if not defined BASH set "BASH=%%I"
    )
)

if not defined BASH (
    echo.
    echo [!] Git Bash was not found.
    echo     Install Git for Windows ^(https://git-scm.com/download/win^),
    echo     or run scripts\jio_stb_menu.sh from WSL / Linux.
    echo.
    pause
    exit /b 1
)

"%BASH%" "%SCRIPT%" %*
set "RC=%ERRORLEVEL%"

echo.
if not "%RC%"=="0" echo [i] exit code %RC%
pause
endlocal & exit /b %RC%
