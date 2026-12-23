# Windows CI: the Z LAG Dock compiles with the built-in .NET Framework compiler,
# starts, and exits cleanly on request.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dir = Join-Path $env:TEMP ('zlagdock-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $dir | Out-Null
$exe = Join-Path $dir 'ZLagDock.exe'
Add-Type -TypeDefinition (Get-Content -LiteralPath (Join-Path $root 'src/Executables/zlag_dock.cs') -Raw) `
    -ReferencedAssemblies System.Windows.Forms, System.Drawing -OutputAssembly $exe -OutputType WindowsApplication
$dock = Start-Process -FilePath $exe -ArgumentList '--dock', '--glass' -PassThru
Start-Sleep -Seconds 2
if ($dock.HasExited) {
    Get-Content (Join-Path $env:TEMP 'zlagdock.log') -ErrorAction SilentlyContinue
    throw 'Z LAG Dock exited early'
}
Start-Process -FilePath $exe -ArgumentList '--stop' -Wait
if (-not $dock.WaitForExit(10000)) { $dock.Kill(); throw 'Z LAG Dock ignored --stop' }
Write-Host 'PASS: Z LAG Dock compiles, runs and stops.'
