param(
    [string]$SourceDir='D:\vivado_project\homework_5total\homework_5total.srcs\sources_1\new',
    [string]$IvlRoot='D:\msys2\ucrt64'
)
$ErrorActionPreference='Stop'
$build=Join-Path (Split-Path -Parent $PSScriptRoot) 'Build'
Push-Location -LiteralPath $build
try {
    $app=[IO.File]::ReadAllBytes((Join-Path $build 'hello.bin'))
    $lines=for($i=0;$i -lt $app.Length;$i+=4) { [BitConverter]::ToUInt32($app,$i).ToString("x8") }
    Set-Content -LiteralPath 'hello.hex' -Value $lines -Encoding ascii
    $files=foreach($file in @('decoder.v','IF.v','ID.v','ex.v','MA.v','load_extend.v','csr.v','mmio.v','tlb.v','timer.v','Controller.v')){Join-Path $SourceDir $file}
    $lib=(Join-Path $IvlRoot 'lib/ivl').Replace('\','/')
    Set-Content -LiteralPath 'rtl.conf' -Encoding ascii -Value @("basedir:$lib",'generation:2012','root:os_tb','out:os_tb.vvp')
    & "$lib/ivl.exe" -C 'rtl.conf' -C "$lib/vvp.conf" -- @files (Join-Path $PSScriptRoot 'rtl_smoke.sv')
    if($LASTEXITCODE -ne 0){throw 'RTL compile failed'}
    & "$IvlRoot/bin/vvp.exe" -M $lib -m system -m v2005_math -m v2009 'os_tb.vvp'
    if($LASTEXITCODE -ne 0){throw 'RTL simulation failed'}
} finally {Pop-Location}
