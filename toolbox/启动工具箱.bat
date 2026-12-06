@echo off
chcp 65001 >nul
title DaVinci GPU Playback Toolbox - Zako VDD works too, but one virtual display driver is REQUIRED
cd /d "%~dp0"
echo PREREQ: ONLY for 2-GPU PCs = AMD/Intel display card + headless NVIDIA compute GPU. Single GPU = NOT supported.
echo VDD: MTT VDD or Sunshine's Zako both work, but at least one virtual display driver is REQUIRED.
echo EMERGENCY: Ctrl+Shift+Alt+Q kills Resolve and restores physical screen.

net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting administrator privileges...
    powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
    exit /b
)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0menu.ps1"
if %errorlevel% neq 0 (
    echo.
    echo [WARN] Script exited with code %errorlevel%.
)
echo.
pause
