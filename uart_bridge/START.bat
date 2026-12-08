@echo off
chcp 65001 >nul
cd /d "%~dp0"
python -B -m riscv_bridge %*
if errorlevel 1 pause
