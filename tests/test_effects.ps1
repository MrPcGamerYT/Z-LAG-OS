# Windows CI: the Windows 10 taskbar helper compiles and runs, and the pinned
# Explorer blur DLL registers and unregisters. Changes only the throwaway runner.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

$exe = Join-Path $env:TEMP 'ZLagTaskbar.exe'
Add-Type -TypeDefinition (Get-Content -LiteralPath (Join-Path $root 'src/Executables/zlag_taskbar.cs') -Raw) `
    -OutputAssembly $exe -OutputType WindowsApplication
$helper = Start-Process -FilePath $exe -PassThru
Start-Sleep -Seconds 2
if ($helper.HasExited) { throw 'The taskbar helper exited early' }
Stop-Process -Id $helper.Id -Force

& python (Join-Path $root '.github/scripts/fetch_effects.py')
if ($LASTEXITCODE -ne 0) { throw 'Fetching the pinned effects failed' }
$dll = Get-ChildItem (Join-Path $root 'src/Executables/Z_LAG_Effects/ExplorerBlurMica') -Recurse -Filter 'ExplorerBlurMica.dll' | Select-Object -First 1
foreach ($arguments in @(@('/s'), @('/s', '/u'))) {
    $result = Start-Process regsvr32.exe -ArgumentList ($arguments + ('"' + $dll.FullName + '"')) -Wait -PassThru
    if ($result.ExitCode -ne 0) { throw "regsvr32 $arguments failed with $($result.ExitCode)" }
}
Write-Host 'PASS: taskbar helper and Explorer blur DLL work on this Windows runner.'
