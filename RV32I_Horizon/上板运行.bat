@echo off
cd /d "%~dp0"
python -B run.py --board
if errorlevel 1 pause
