# Downloads the latest Z LAG Dock release (github.com/MrPcGamerYT/ZLagDock),
# checks its SHA-256 and runs its installer with the choices made in AME Wizard.
# Runs as the signed-in user, elevated.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'zlag_choices.ps1')

$dock = Test-ZLagChoice 'FxTaskbar'
$explorer = Test-ZLagChoice 'FxExplorer'
$remove = Join-Path $env:ProgramFiles 'Z LAG\Dock\Remove Z LAG Dock.cmd'
Remove-ItemProperty -LiteralPath $ZLagKey -Name 'FxInstalled' -ErrorAction SilentlyContinue
if (-not ($dock -or $explorer)) {
    # Both left unticked on a reinstall: take an earlier dock away.
    if (Test-Path -LiteralPath $remove) { cmd.exe /c "`"$remove`" < nul" | Out-Null }
    exit 0
}

$release = 'https://github.com/MrPcGamerYT/ZLagDock/releases/latest/download'
$work = Join-Path $env:TEMP ('zlag-dock-' + [guid]::NewGuid())
try {
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    foreach ($name in 'ZLagDock.zip', 'ZLagDock.zip.sha256') {
        & "$env:SystemRoot\System32\curl.exe" -sSfL --connect-timeout 30 --max-time 600 --retry 4 --retry-delay 3 `
            -o (Join-Path $work $name) "$release/$name"
        if ($LASTEXITCODE -ne 0) { throw "download of $name failed (curl $LASTEXITCODE)" }
    }
    $zip = Join-Path $work 'ZLagDock.zip'
    $expected = ((Get-Content -LiteralPath "$zip.sha256" -Raw).Trim() -split '\s+')[0]
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $expected) { throw 'the download does not match its SHA-256' }
    $files = Join-Path $work 'files'
    Expand-Archive -LiteralPath $zip -DestinationPath $files -Force

    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $files 'install.ps1')`"")
    if (-not $dock) { $arguments += '-NoDock' }
    if (-not $explorer) { $arguments += '-NoExplorer' }
    $run = Start-Process powershell.exe -ArgumentList $arguments -Wait -PassThru -NoNewWindow
    if ($run.ExitCode -ne 0) { throw "its installer returned $($run.ExitCode)" }
    Write-Output '[Z-LAG] Z LAG Dock installed'
} catch {
    Write-Output ('[Z-LAG] Z LAG Dock was not installed: ' + $_.Exception.Message)
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
