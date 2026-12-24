# Compiles Z LAG Dock with the C# compiler that ships with Windows.
param([string]$Output = (Join-Path $PSScriptRoot 'ZLagDock.exe'))
$ErrorActionPreference = 'Stop'
$options = New-Object System.CodeDom.Compiler.CompilerParameters
foreach ($reference in 'System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll', 'System.Xml.dll') {
    [void]$options.ReferencedAssemblies.Add($reference)
}
$options.GenerateExecutable = $true
$options.OutputAssembly = $Output
$options.CompilerOptions = '/target:winexe /optimize /win32icon:"' + (Join-Path $PSScriptRoot 'assets\zlogo.ico') + '"'
$sources = [string[]]@((Join-Path $PSScriptRoot 'src\zlag_dock.cs'), (Join-Path $PSScriptRoot 'src\zlag_tray.cs'), (Join-Path $PSScriptRoot 'src\zlag_notify.cs'), (Join-Path $PSScriptRoot 'src\zlag_start.cs'), (Join-Path $PSScriptRoot 'src\zlag_settings.cs'))
$result = (New-Object Microsoft.CSharp.CSharpCodeProvider).CompileAssemblyFromFile($options, $sources)
if ($result.Errors.HasErrors) {
    throw (($result.Errors | ForEach-Object { '{0}({1}): {2}' -f (Split-Path -Leaf $_.FileName), $_.Line, $_.ErrorText }) -join "`n")
}
