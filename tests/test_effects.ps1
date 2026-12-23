# Windows CI: the pinned effect downloads verify, and the Explorer blur DLL
# registers and unregisters. Changes only the throwaway runner.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

& python (Join-Path $root '.github/scripts/fetch_effects.py')
if ($LASTEXITCODE -ne 0) { throw 'Fetching the pinned effects failed' }
$dll = Get-ChildItem (Join-Path $root 'src/Executables/Z_LAG_Effects/ExplorerBlurMica') -Recurse -Filter 'ExplorerBlurMica.dll' | Select-Object -First 1
foreach ($arguments in @(@('/s'), @('/s', '/u'))) {
    $result = Start-Process regsvr32.exe -ArgumentList ($arguments + ('"' + $dll.FullName + '"')) -Wait -PassThru
    if ($result.ExitCode -ne 0) { throw "regsvr32 $arguments failed with $($result.ExitCode)" }
}
Write-Host 'PASS: effect downloads and Explorer blur DLL work on this Windows runner.'
