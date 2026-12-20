@echo off
setlocal
pushd "%~dp0"
python -B -X utf8 -u check.py COM6
popd
pause
endlocal
