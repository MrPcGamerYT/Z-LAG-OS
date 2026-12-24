# Builds ZLagDockSetup.exe: the whole dock in one file.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
./build.ps1
$payload = Join-Path $PSScriptRoot 'payload.zip'
Remove-Item $payload -ErrorAction SilentlyContinue
Compress-Archive -Path ZLagDock.exe, assets, install.ps1, build.ps1, dock_policy.ps1, src -DestinationPath $payload
$options = New-Object System.CodeDom.Compiler.CompilerParameters
foreach ($reference in 'System.dll', 'System.Windows.Forms.dll', 'System.IO.Compression.dll', 'System.IO.Compression.FileSystem.dll') {
    [void]$options.ReferencedAssemblies.Add($reference)
}
$options.GenerateExecutable = $true
$options.OutputAssembly = Join-Path $PSScriptRoot 'ZLagDockSetup.exe'
$options.CompilerOptions = '/target:winexe /optimize /win32manifest:"{0}" /resource:"{1}",payload.zip' -f (Join-Path $PSScriptRoot 'setup\setup.manifest'), $payload
$options.CompilerOptions += ' /win32icon:"{0}"' -f (Join-Path $PSScriptRoot 'assets\zlogo.ico')
$result = (New-Object Microsoft.CSharp.CSharpCodeProvider).CompileAssemblyFromFile($options, [string[]]@(Join-Path $PSScriptRoot 'setup\setup.cs'))
if ($result.Errors.HasErrors) { throw (($result.Errors | ForEach-Object { $_.ErrorText }) -join "`n") }
Remove-Item $payload
