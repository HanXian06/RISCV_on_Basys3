@echo off
cd /d "%~dp0"
python -B build.py
if errorlevel 1 pause
