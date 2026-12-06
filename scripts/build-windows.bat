@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 65001 >nul 2>&1
title Osmium - Build Windows

set "SCRIPT_DIR=%~dp0"
set "REPO_ROOT=%SCRIPT_DIR%.."
pushd "%REPO_ROOT%" >nul 2>&1 || goto :no_repo

:MENU
cls
echo(
echo  ============================================================
echo    Osmium - Windows build
echo  ============================================================
echo(
echo    [1]  x64    installer + portable ZIP   (recommended)
echo    [2]  ARM64  installer + portable ZIP
echo    [3]  x64    skip native engine rebuild (faster)
echo    [4]  ARM64  skip native engine rebuild (faster)
echo(
echo    [0]  Exit
echo(
set "CHOICE="
set /p "CHOICE=Select [0-4]: "

if "%CHOICE%"=="0" goto :end
if "%CHOICE%"=="1" set "ARCH=x64"   & set "SKIP="  & goto :build
if "%CHOICE%"=="2" set "ARCH=arm64" & set "SKIP="  & goto :build
if "%CHOICE%"=="3" set "ARCH=x64"   & set "SKIP=1" & goto :build
if "%CHOICE%"=="4" set "ARCH=arm64" & set "SKIP=1" & goto :build
echo  Invalid selection.
timeout /t 2 >nul
goto :MENU

:build
cls
echo  Building Windows %ARCH% ...
echo(
set "ARGS=-Arch %ARCH% -Portable -TagWithCommit"
if defined SKIP set "ARGS=%ARGS% -SkipNative"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%build-installer.ps1" %ARGS%
set "RC=%ERRORLEVEL%"
echo(
if "%RC%"=="0" (
  echo  [OK] Build finished.
) else (
  echo  [FAILED] Build exited with code %RC%.
)
echo(
echo  Artifacts: %REPO_ROOT%\Osmium.Installer\installer
echo(
set "OPEN="
set /p "OPEN=Open artifact folder? [Y/n]: "
if /i not "%OPEN%"=="n" start "" explorer.exe "%REPO_ROOT%\Osmium.Installer\installer"
goto :MENU

:no_repo
echo  Cannot locate the repository root: %REPO_ROOT%
pause
exit /b 1

:end
popd >nul 2>&1
exit /b 0
