# Install the mandatory Z LAG Dock and its Explorer integration using the v7 per-user NSIS setup.
# FxTaskbar/FxExplorer are internal mandatory markers, not optional installer choices.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'zlag_choices.ps1')

$logDir = Join-Path $env:ProgramData 'Z-LAG-OS'
if (-not (Test-Path -LiteralPath $logDir)) {
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
}
$logFile = Join-Path $logDir 'dock_install.log'

function Write-DockLog {
    param([string]$Message)
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $Message
    Write-Host $line
    Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8
}

if (-not (Test-Path -LiteralPath $ZLagKey)) {
    New-Item -LiteralPath $ZLagKey -Force | Out-Null
}
# Re-enable the mandatory markers when upgrading from an older optional-effects playbook.
foreach ($marker in 'FxTaskbar', 'FxExplorer') {
    Set-ItemProperty -LiteralPath $ZLagKey -Name $marker -Value 1 -Type DWord -Force
}
Set-ItemProperty -LiteralPath $ZLagKey -Name 'FxInstalled' -Value 0 -Type DWord -Force
Set-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallStatus' -Value 'FAILED' -Type String -Force
Remove-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallError' -ErrorAction SilentlyContinue

function Invoke-DockDownload {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    & "$env:SystemRoot\System32\curl.exe" -sSfL --connect-timeout 30 --max-time 600 `
        --retry 4 --retry-delay 3 -o $Destination $Url
    if ($LASTEXITCODE -ne 0) { throw "download of $Url failed (curl $LASTEXITCODE)" }
    if (-not (Test-Path -LiteralPath $Destination) -or (Get-Item -LiteralPath $Destination).Length -eq 0) {
        throw "download of $Url was empty"
    }
}

$work = Join-Path $env:TEMP ('zlag-dock-' + [guid]::NewGuid())
$exitCode = 1
try {
    Write-DockLog 'Z LAG Dock and Explorer integration are mandatory; installing them now.'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    # Resolve the stable release through GitHub, but accept only the inspected v7 line. The public
    # release page is a fallback for unauthenticated API rate limits; it has the same v7 restriction.
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $release = $null
    try {
        $release = Invoke-RestMethod `
            -Uri 'https://api.github.com/repos/MrPcGamerYT/ZLagDock/releases/latest' `
            -Headers @{ 'User-Agent' = 'Z-LAG-OS-dock-installer'; Accept = 'application/vnd.github+json' } `
            -TimeoutSec 60
    } catch {
        Write-DockLog ("GitHub API unavailable ({0}); using the public release page" -f $_.Exception.Message)
    }
    if ($release) {
        $tag = [string]$release.tag_name
        if ($release.draft -or $release.prerelease -or $tag -notmatch '^v7\.\d+\.\d+$') {
            throw "expected a stable ZLagDock v7 release, got '$tag'"
        }
        $expectedVersion = $tag.Substring(1)
        $asset = $release.assets | Where-Object { $_.name -eq 'ZLagDockSetup.exe' } | Select-Object -First 1
        if (-not $asset -or [string]::IsNullOrWhiteSpace([string]$asset.browser_download_url)) {
            throw "release $tag has no ZLagDockSetup.exe asset"
        }
    } else {
        $latestPage = Join-Path $work 'zlag-latest.html'
        Invoke-DockDownload -Url 'https://github.com/MrPcGamerYT/ZLagDock/releases/latest' -Destination $latestPage
        $releaseHtml = Get-Content -LiteralPath $latestPage -Raw
        if ($releaseHtml -notmatch 'releases/tag/(v7\.\d+\.\d+)') {
            throw 'could not resolve a stable ZLagDock v7 release from the public page'
        }
        $tag = $Matches[1]
        $expectedVersion = $tag.Substring(1)
        $asset = [pscustomobject]@{
            name = 'ZLagDockSetup.exe'
            browser_download_url = "https://github.com/MrPcGamerYT/ZLagDock/releases/download/$tag/ZLagDockSetup.exe"
            size = $null
        }
        Write-DockLog "resolved $tag from the public release page"
    }

    $setup = Join-Path $work $asset.name
    $checksum = Join-Path $work ($asset.name + '.sha256')
    Invoke-DockDownload -Url $asset.browser_download_url -Destination $setup
    Invoke-DockDownload -Url ($asset.browser_download_url + '.sha256') -Destination $checksum

    if ($null -ne $asset.size -and [long](Get-Item -LiteralPath $setup).Length -ne [long]$asset.size) {
        throw 'the setup download was cut short'
    }
    $expectedHash = ((Get-Content -LiteralPath $checksum -Raw).Trim() -split '\s+')[0].ToLowerInvariant()
    if ($expectedHash -notmatch '^[0-9a-f]{64}$') {
        throw 'the setup SHA-256 file is invalid'
    }
    $actualHash = (Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $expectedHash) {
        throw "SHA256 mismatch for $($asset.name): expected $expectedHash, got $actualHash"
    }
    Write-DockLog "verified $($asset.name) ($expectedVersion), SHA-256 $actualHash"
    $setupVersion = [string](Get-Item -LiteralPath $setup).VersionInfo.FileVersion
    if ($setupVersion -and $setupVersion -ne $expectedVersion -and -not $setupVersion.StartsWith($expectedVersion + '.')) {
        throw "setup file version '$setupVersion' does not match release '$expectedVersion'"
    }

    # /S is the silent NSIS install. /R starts the installed dock; /ARGS selects its autostart
    # behavior. The regression tests record whether the dock is hosted in Explorer or standalone.
    # A bounded wait is essential: a shell restart can leave a setup or dock process alive even
    # when the installer itself has finished its file/registry work.
    Write-DockLog 'running the verified setup silently (/S /R /ARGS --autostart)'
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $setup
    $startInfo.Arguments = '/S /R /ARGS --autostart'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $run = [System.Diagnostics.Process]::Start($startInfo)
    $setupExited = $run.WaitForExit(120000)
    if (-not $setupExited) {
        $processState = @(Get-Process -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessName -match 'ZLagDock|explorer|Setup' } |
            ForEach-Object { "$($_.ProcessName)($($_.Id))" }) -join ', '
        Write-DockLog "setup wait timed out; related processes: $processState"
        try { Stop-Process -Id $run.Id -Force -ErrorAction SilentlyContinue } catch { }
        throw 'the setup did not exit within 120 seconds'
    }
    $setupExitCode = $run.ExitCode
    Write-DockLog "setup process $($run.Id) ($($run.GetType().FullName)) exited; HasExited=$($run.HasExited); code=$setupExitCode"
    if ($null -eq $setupExitCode) { throw 'the setup exit code is unavailable' }
    if ($setupExitCode -notin @(0, 1641, 3010)) {
        throw "the setup returned $setupExitCode"
    }

    # NSIS can return before all of its per-user registration is visible. Do not treat its exit
    # code alone as proof: require the registered version, executable, shim and uninstaller.
    $uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Z LAG Dock'
    $installed = $null
    $installDir = $null
    Write-DockLog 'checking the per-user installation registration'
    $deadline = (Get-Date).AddSeconds(90)
    while ((Get-Date) -lt $deadline) {
        $installed = Get-ItemProperty -LiteralPath $uninstallKey -ErrorAction SilentlyContinue
        if ($installed) {
            $location = ([string]$installed.InstallLocation).Trim('"').TrimEnd('\')
            if ($location -and (Test-Path -LiteralPath $location)) { $installDir = $location }
            if ($installDir -and [string]$installed.DisplayVersion -eq $expectedVersion) { break }
        }
        Start-Sleep -Milliseconds 500
    }
    Write-DockLog "registration poll finished: version=$(if ($installed) { [string]$installed.DisplayVersion } else { 'missing' }); directory=$installDir"
    if (-not $installed -or [string]$installed.DisplayVersion -ne $expectedVersion) {
        $actualVersion = if ($installed) { [string]$installed.DisplayVersion } else { 'missing' }
        throw "installation registration is missing or has version '$actualVersion' (expected '$expectedVersion')"
    }
    if (-not $installDir) { throw 'the registered Z LAG Dock install directory does not exist' }

    $exe = Join-Path $installDir 'ZLagDock.exe'
    $uninstaller = Join-Path $installDir 'uninstall.exe'
    $shims = @(Get-ChildItem -LiteralPath $installDir -Filter 'ZLagDockShim*.dll' -ErrorAction SilentlyContinue)
    if (-not (Test-Path -LiteralPath $exe)) { throw 'ZLagDock.exe was not installed' }
    if ($shims.Count -eq 0) { throw 'the Explorer proxy shim was not installed' }
    if (-not (Test-Path -LiteralPath $uninstaller)) { throw 'the Z LAG Dock uninstaller was not installed' }
    $fileVersion = [string](Get-Item -LiteralPath $exe).VersionInfo.FileVersion
    if ($fileVersion -ne $expectedVersion -and -not $fileVersion.StartsWith($expectedVersion + '.')) {
        throw "installed executable reports version '$fileVersion' instead of '$expectedVersion'"
    }

    $runValue = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' `
        -Name 'Z LAG Dock' -ErrorAction SilentlyContinue
    $runText = if ($runValue) { [string]$runValue.PSObject.Properties['Z LAG Dock'].Value } else { 'missing' }
    Write-DockLog "installed $expectedVersion at $installDir; Run='$runText'; setup exit=$setupExitCode"

    Set-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallStatus' -Value 'OK' -Type String -Force
    Set-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallVersion' -Value $expectedVersion -Type String -Force
    Set-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallDate' -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Type String -Force
    Set-ItemProperty -LiteralPath $ZLagKey -Name 'FxInstalled' -Value 1 -Type DWord -Force
    Remove-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallError' -ErrorAction SilentlyContinue
    Write-DockLog 'Z LAG Dock installation verified'
    $exitCode = 0
} catch {
    $message = $_.Exception.Message
    if ($message -match 'curl 6|Could not resolve|Name or service not known|No such host') {
        $message += " Check this PC's internet connection and DNS, then rerun the playbook."
    }
    Write-DockLog ('ERROR: ' + $message)
    Set-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallStatus' -Value 'FAILED' -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallError' -Value $message -Type String -Force -ErrorAction SilentlyContinue
    Set-ItemProperty -LiteralPath $ZLagKey -Name 'FxInstalled' -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
} finally {
    if (Test-Path -LiteralPath $work) {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit $exitCode
