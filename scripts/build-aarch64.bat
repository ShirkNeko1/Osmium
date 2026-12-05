@echo off
setlocal EnableExtensions EnableDelayedExpansion
chcp 65001 >nul 2>&1
title Osmium - Build Android arm64 (aarch64)

set "SCRIPT_DIR=%~dp0"
set "REPO_ROOT=%SCRIPT_DIR%.."
pushd "%REPO_ROOT%" >nul 2>&1 || goto :no_repo

:MENU
cls
echo(
echo  ============================================================
echo    Osmium - Android arm64 / aarch64 build
echo  ============================================================
echo(
echo    [1]  Release APK (arm64-v8a)  - recommended
echo    [2]  Release APK + App Bundle (.aab)
echo    [3]  Debug APK (arm64-v8a)
echo(
echo    [0]  Exit
echo(
echo  Note: uses mobile\android\key.properties for signing when present.
echo(
set "CHOICE="
set /p "CHOICE=Select [0-3]: "

if "%CHOICE%"=="0" goto :end
if "%CHOICE%"=="1" set "ARGS=-SplitPerAbi" & goto :build
if "%CHOICE%"=="2" set "ARGS=-SplitPerAbi -AppBundle" & goto :build
if "%CHOICE%"=="3" set "ARGS=-SplitPerAbi -DebugBuild" & goto :build
echo  Invalid selection.
timeout /t 2 >nul
goto :MENU

:build
cls
echo  Building Android arm64 (aarch64) ...
echo(
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%build-android-arm64.ps1" %ARGS%
set "RC=%ERRORLEVEL%"
echo(
if "%RC%"=="0" (
  echo  [OK] Build finished.
) else (
  echo  [FAILED] Build exited with code %RC%.
)
echo(
echo  Artifacts: %REPO_ROOT%\mobile\build\output
echo(
set "OPEN="
set /p "OPEN=Open artifact folder? [Y/n]: "
if /i not "%OPEN%"=="n" start "" explorer.exe "%REPO_ROOT%\mobile\build\output"
goto :MENU

:no_repo
echo  Cannot locate the repository root: %REPO_ROOT%
pause
exit /b 1

:end
popd >nul 2>&1
exit /b 0
