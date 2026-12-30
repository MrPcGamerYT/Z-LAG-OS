# CI only: exercise the dock installer's public release-page fallback without
# depending on GitHub's unauthenticated rate limit. Never run this on your PC.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This test only runs on a GitHub Actions runner' }

$root = Split-Path -Parent $PSScriptRoot
$exec = Join-Path $root 'src/Executables'
$original = Join-Path $exec 'install_dock.ps1'
$temporary = Join-Path $exec 'install_dock_fallback_test.ps1'
$logFile = Join-Path $env:ProgramData 'Z-LAG-OS\dock_install.log'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Z LAG Dock'
$choiceKey = 'HKLM:\SOFTWARE\Z-LAG-OS'
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$apiUrl = 'https://api.github.com/repos/MrPcGamerYT/ZLagDock/releases/latest'
$temporaryCreated = $false
$originalHash = (Get-FileHash -LiteralPath $original -Algorithm SHA256).Hash
$choiceBefore = @{}
$choicesChanged = $false
$logBefore = if (Test-Path -LiteralPath $logFile) { [IO.File]::ReadAllText($logFile) } else { '' }

function Remove-TestDock {
    $registration = Get-ItemProperty -LiteralPath $uninstallKey -ErrorAction SilentlyContinue
    $defaultLocation = Join-Path $env:LOCALAPPDATA 'Z LAG Dock'
    $location = if ($registration) { ([string]$registration.InstallLocation).Trim('"').TrimEnd('\') } else { $defaultLocation }
    $uninstall = if ($registration) { [string]$registration.UninstallString.Trim('"') } else { Join-Path $location 'uninstall.exe' }
    if (-not (Test-Path -LiteralPath $uninstall)) {
        if ($registration -or (Test-Path -LiteralPath $defaultLocation)) { throw "uninstaller missing: $uninstall" }
        return
    }
    Get-Process ZLagDock -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $uninstall
    $startInfo.Arguments = '/S'
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $run = [System.Diagnostics.Process]::Start($startInfo)
    if (-not $run.WaitForExit(120000)) { throw 'dock uninstaller did not exit within 120 seconds' }
    $uninstallExitCode = $run.ExitCode
    if ($null -eq $uninstallExitCode) { throw 'dock uninstaller exit code is unavailable' }
    if ($uninstallExitCode -notin @(0, 1641, 3010)) { throw "dock uninstaller returned $uninstallExitCode" }
    $deadline = (Get-Date).AddSeconds(60)
    do {
        $stillRegistration = Get-ItemProperty -LiteralPath $uninstallKey -ErrorAction SilentlyContinue
        $stillTask = Get-ScheduledTask -ErrorAction SilentlyContinue |
            Where-Object { $_.TaskName -like 'Z LAG Dock (*)' } | Select-Object -First 1
        $stillExe = Test-Path -LiteralPath (Join-Path $location 'ZLagDock.exe')
        $stillProcess = @(Get-Process ZLagDock -ErrorAction SilentlyContinue).Count -gt 0
        if (-not $stillRegistration -and -not $stillTask -and -not $stillExe -and -not $stillProcess) { return }
        Start-Sleep -Seconds 2
    } while ((Get-Date) -lt $deadline)
    throw 'dock files, registration, task, or process survived test cleanup'
}

if (Get-ItemProperty -LiteralPath $uninstallKey -ErrorAction SilentlyContinue) {
    throw 'run this test only after the visual test has uninstalled the dock'
}

$testError = $null
try {
    $text = [IO.File]::ReadAllText($original)
    if (-not $text.Contains($apiUrl)) { throw 'could not locate the GitHub API URL in install_dock.ps1' }
    # Only the test copy is changed. Connection refusal deterministically enters the catch fallback.
    $text = $text.Replace($apiUrl, 'http://127.0.0.1:9/zlag-api-unavailable')
    [IO.File]::WriteAllText($temporary, $text)
    $temporaryCreated = $true

    New-Item -Path $choiceKey -Force | Out-Null
    # Simulate an old playbook with both optional markers disabled. The mandatory
    # installer must turn them back on; the test restores the original values later.
    foreach ($marker in 'FxTaskbar', 'FxExplorer') {
        $property = Get-ItemProperty -LiteralPath $choiceKey -Name $marker -ErrorAction SilentlyContinue
        $choiceBefore[$marker] = if ($property) { $property.$marker } else { $null }
        Set-ItemProperty -LiteralPath $choiceKey -Name $marker -Value 0 -Type DWord -Force
        $choicesChanged = $true
    }

    & $windowsPowerShell -NoProfile -ExecutionPolicy Bypass -File $temporary
    $setupExit = $LASTEXITCODE
    $allLog = if (Test-Path -LiteralPath $logFile) { [IO.File]::ReadAllText($logFile) } else { '' }
    if (-not $allLog.StartsWith($logBefore)) { throw 'installer log was unexpectedly replaced' }
    # Only evidence appended by this run can satisfy the fallback assertions.
    $logText = $allLog.Substring($logBefore.Length)
    $registration = Get-ItemProperty -LiteralPath $uninstallKey -ErrorAction SilentlyContinue
    $version = if ($registration) { [string]$registration.DisplayVersion } else { '' }
    $location = if ($registration) { ([string]$registration.InstallLocation).Trim('"').TrimEnd('\') } else { '' }
    $exe = if ($location) { Join-Path $location 'ZLagDock.exe' } else { '' }
    $shimCount = if ($location) {
        @(Get-ChildItem -LiteralPath $location -Filter 'ZLagDockShim*.dll' -ErrorAction SilentlyContinue).Count
    } else { 0 }
    $status = (Get-ItemProperty -LiteralPath $choiceKey -Name 'DockInstallStatus' -ErrorAction SilentlyContinue).DockInstallStatus
    $mandatoryMarkersOk = $true
    foreach ($marker in 'FxTaskbar', 'FxExplorer') {
        $after = (Get-ItemProperty -LiteralPath $choiceKey -Name $marker).$marker
        if ([string]$after -ne '1') { $mandatoryMarkersOk = $false }
    }
    $checks = @(
        @{ Name = 'exit'; Value = ($setupExit -eq 0) },
        @{ Name = 'apiFallback'; Value = ($logText -match 'GitHub API unavailable') },
        @{ Name = 'publicPage'; Value = ($logText -match 'resolved v7\.\d+\.\d+') },
        @{ Name = 'sha256'; Value = ($logText -match 'verified ZLagDockSetup.exe .*SHA-256 [0-9a-f]{64}') },
        @{ Name = 'silentExit'; Value = ($logText -match 'setup process .*code=0') },
        @{ Name = 'registration'; Value = ($version -match '^7\.\d+\.\d+$') },
        @{ Name = 'files'; Value = ($exe -and (Test-Path -LiteralPath $exe) -and $shimCount -gt 0 -and (Test-Path -LiteralPath (Join-Path $location 'uninstall.exe'))) },
        @{ Name = 'status'; Value = ($status -eq 'OK') },
        @{ Name = 'mandatoryMarkers'; Value = $mandatoryMarkersOk }
    )
    $summary = ($checks | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' '
    Write-Host ("::notice title=dockFallback::{0}" -f $summary)
    $failed = @($checks | Where-Object { -not $_.Value })
    if ($failed.Count -gt 0) {
        throw ("fallback checks failed: " + (($failed | ForEach-Object Name) -join ', '))
    }
} catch {
    $testError = $_
} finally {
    if ($temporaryCreated) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    if ($choicesChanged) {
        foreach ($marker in 'FxTaskbar', 'FxExplorer') {
            $value = $choiceBefore[$marker]
            if ($null -eq $value) {
                Remove-ItemProperty -LiteralPath $choiceKey -Name $marker -ErrorAction SilentlyContinue
            } else {
                Set-ItemProperty -LiteralPath $choiceKey -Name $marker -Value $value -Type DWord -Force
            }
        }
    }
    try { Remove-TestDock } catch {
        if (-not $testError) { $testError = $_ }
        Write-Host "::error::dock fallback cleanup failed: $($_.Exception.Message)"
    }
}

if ((Get-FileHash -LiteralPath $original -Algorithm SHA256).Hash -ne $originalHash) {
    Write-Host '::error::the production dock installer was unexpectedly modified'
    exit 1
}
if (Test-Path -LiteralPath $temporary) {
    Write-Host '::error::the disposable installer copy was not removed'
    exit 1
}

if ($testError) {
    Write-Host "::error::dock fallback test failed: $($testError.Exception.Message)"
    if (Test-Path -LiteralPath $logFile) {
        Write-Host (Get-Content -LiteralPath $logFile -Tail 35)
    }
    exit 1
}
Write-Host '::notice title=dockFallback::public release page installed and cleaned up successfully'
exit 0
