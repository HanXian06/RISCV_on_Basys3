@echo off
setlocal
pushd "%~dp0.." || exit /b 1
python -B -X utf8 Computer/main.py --port COM6 --baud 1000000 --gap-ms 2
if errorlevel 1 pause
popd
endlocal
