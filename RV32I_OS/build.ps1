$ErrorActionPreference = 'Stop'
& python (Join-Path $PSScriptRoot 'Tools/build.py') @args
exit $LASTEXITCODE
