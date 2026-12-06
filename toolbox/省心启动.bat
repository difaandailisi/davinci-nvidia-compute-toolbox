@echo off
chcp 65001 >nul
cd /d "%~dp0"
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo Requesting administrator privileges...
  powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs" >nul 2>&1
  exit /b
)
title DaVinci GPU Playback Toolbox - Quick Mode (auto cleanup after success)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0quick.ps1"
exit /b
