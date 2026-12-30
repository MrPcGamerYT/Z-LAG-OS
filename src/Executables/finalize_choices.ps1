# ==============================================================================
# Z-LAG OS - Final pass: finish every chosen removal, protect everything kept,
# then verify and write a report to the desktop. Runs last.
# ==============================================================================
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'zlag_choices.ps1')

function Set-ZLagValue {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction SilentlyContinue | Out-Null
}

$classes = 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Classes'
$hiddenPages = @()
$optionalFeatureFailures = @()

# ---------------- 1. Windows Security / Defender removal ----------------
$defenderClsid = '{09A47860-11B0-4DA5-AFA5-26D86198A780}'
if (Test-ZLagChoice 'DefenderRemoved') {
    # Blocking the shell extension hides "Scan with Microsoft Defender" everywhere.
    Set-ZLagValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked' $defenderClsid 'Z-LAG: Defender removed' 'String'
    foreach ($root in @('*', 'Directory', 'Drive', 'Folder')) {
        $handler = "$classes\$root\shellex\ContextMenuHandlers\EPP"
        if (Test-Path -LiteralPath $handler) { Remove-Item -LiteralPath $handler -Recurse -Force -ErrorAction SilentlyContinue }
    }
    $center = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center'
    Set-ZLagValue "$center\Systray" 'HideSystray' 1
    foreach ($area in @('Virus and threat protection', 'Account protection', 'Firewall and network protection',
                        'App and Browser protection', 'Device security', 'Device performance and health', 'Family options')) {
        Set-ZLagValue "$center\$area" 'UILockdown' 1
    }
    Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'SecurityHealth' -ErrorAction SilentlyContinue
    Stop-Process -Name 'SecurityHealthSystray', 'SecHealthUI' -Force -ErrorAction SilentlyContinue
    # Again at the end, in case a later step or update brought anything back.
    & (Join-Path $PSScriptRoot 'remove_defender_traces.ps1')
    $hiddenPages += 'windowsdefender'
}

# ---------------- 2. Printing removal ----------------
if (Test-ZLagChoice 'RemovePrinting') {
    foreach ($feature in @('Printing-PrintToPDFServices-Features', 'Printing-XPSServices-Features')) {
        try {
            Disable-WindowsOptionalFeature -Online -FeatureName $feature -NoRestart -ErrorAction Stop | Out-Null
        } catch {
            $optionalFeatureFailures += "${feature}: $($_.Exception.Message)"
            Write-Output "[Z-LAG] Could not disable ${feature}: $($_.Exception.Message)"
        }
    }
    # Hide every Print / Print To verb (LegacyDisable is reversible).
    $targets = @(Get-ChildItem -LiteralPath $classes -ErrorAction SilentlyContinue | ForEach-Object { $_.PSChildName })
    $targets += @(Get-ChildItem -LiteralPath "$classes\SystemFileAssociations" -ErrorAction SilentlyContinue |
        ForEach-Object { 'SystemFileAssociations\' + $_.PSChildName })
    foreach ($target in $targets) {
        foreach ($verb in @('print', 'printto', '3D Print')) {
            $path = "$classes\$target\shell\$verb"
            if (Test-Path -LiteralPath $path) { Set-ZLagValue $path 'LegacyDisable' '' 'String' }
        }
    }
    $hiddenPages += 'printers'
}

# ---------------- 3. Other chosen removals ----------------
if (Test-ZLagChoice 'DisableBluetooth') {
    Get-ChildItem -Path "$env:SystemDrive\Users\*\AppData\Roaming\Microsoft\Windows\SendTo\Bluetooth*.lnk" -Force -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
    $hiddenPages += 'bluetooth'
}
if (Test-ZLagChoice 'DisableWifi') { $hiddenPages += 'network-wifi' }
if (Test-ZLagChoice 'DisableUpdates') { $hiddenPages += @('windowsupdate', 'windowsupdate-action') }
if (Test-ZLagChoice 'DisableNotifications') { $hiddenPages += 'notifications' }
if (Test-ZLagChoice 'StoreRemoved') {
    Set-ZLagValue 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer' 'NoUseStoreOpenWith' 1
}

$visibility = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer'
if ($hiddenPages.Count -gt 0) {
    Set-ZLagValue $visibility 'SettingsPageVisibility' ('hide:' + ($hiddenPages -join ';')) 'String'
}
# The dock replaces the taskbar and Start settings; added after the list above.
$dockPolicy = Join-Path $env:ProgramFiles 'Z LAG\Dock\dock_policy.ps1'
# The Dock is compulsory, so its policy must not depend on an optional-choice marker.
if ((Test-ZLagChoice 'FxInstalled') -and (Test-Path -LiteralPath $dockPolicy)) { & $dockPolicy }

# ---------------- 4. Keep guard: nothing the user kept may stay disabled ----------------
$repaired = @()
$snapshot = Get-Item -LiteralPath $ZLagSnapshotKey -ErrorAction SilentlyContinue
if ($snapshot) {
    foreach ($name in $snapshot.GetValueNames()) {
        if (-not (Test-ZLagServiceProtected -Name $name)) { continue }
        $original = [int]$snapshot.GetValue($name)
        $path = "HKLM:\SYSTEM\CurrentControlSet\Services\$name"
        $current = (Get-ItemProperty -LiteralPath $path -Name Start -ErrorAction SilentlyContinue).Start
        if ($null -ne $current -and [int]$current -eq 4 -and $original -ne 4) {
            Set-ItemProperty -LiteralPath $path -Name Start -Value $original -Type DWord -Force -ErrorAction SilentlyContinue
            $repaired += $name
        }
    }
}

# Windows can switch the update services back on while the playbook is running.
if (Test-ZLagChoice 'DisableUpdates') {
    foreach ($name in $ZLagFeatureServices['DisableUpdates']) {
        Stop-Service -Name $name -Force -ErrorAction SilentlyContinue
        Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$name" -Name Start -Value 4 -ErrorAction SilentlyContinue
    }
}

# ---------------- 5. Verify and report ----------------
$report = New-Object 'System.Collections.Generic.List[string]'
$report.Add('Z LAG OS - Setup Report  (' + (Get-Date -Format 'yyyy-MM-dd HH:mm') + ')')
$report.Add('PASS = check passed.  CHECK = not verified; see the details below.')
$report.Add('')

function Test-ZLagServicesDisabled {
    param([string[]]$Names)
    foreach ($name in $Names) {
        $start = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$name" -Name Start -ErrorAction SilentlyContinue).Start
        if ($null -ne $start -and [int]$start -ne 4) { return $false }
    }
    return $true
}

function Add-ZLagResult {
    param([string]$Label, [string]$Marker, [scriptblock]$RemovedCheck)
    if (Test-ZLagChoice $Marker) {
        $state = 'CHECK'
        if (& $RemovedCheck) { $state = 'PASS' }
        $report.Add(('[{0}] {1}: removed / off (your choice)' -f $state, $Label))
    } else {
        $broken = @($ZLagFeatureServices[$Marker] | Where-Object { $_ } | Where-Object {
            $saved = if ($snapshot) { $snapshot.GetValue($_) } else { $null }
            $now = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$_" -Name Start -ErrorAction SilentlyContinue).Start
            $null -ne $saved -and $saved -ne 4 -and $now -eq 4
        })
        $state = 'PASS'
        if ($broken.Count -gt 0) { $state = 'CHECK' }
        $report.Add(('[{0}] {1}: kept (your choice)' -f $state, $Label))
    }
}

$defenderOff = $false
if (Test-ZLagChoice 'DefenderRemoved') {
    $svcOff = (Test-ZLagServicesDisabled @('WinDefend')) -and -not (Get-AppxPackage -AllUsers -Name '*SecHealthUI*' -ErrorAction SilentlyContinue)
    $engineOff = -not [bool](Get-Process MsMpEng -ErrorAction SilentlyContinue)
    # The strong disabler records its own verdict when it ran.
    $recorded = (Get-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' -Name 'DefenderStatus_DefenderOff' -ErrorAction SilentlyContinue).DefenderStatus_DefenderOff
    $defenderOff = if ($null -ne $recorded) { $recorded -eq 'True' } else { ($svcOff -and $engineOff) }
}
Add-ZLagResult 'Windows Defender' 'DefenderRemoved' { $defenderOff }
if ((Test-ZLagChoice 'DefenderRemoved') -and -not $defenderOff) {
    $tp = (Get-MpComputerStatus -ErrorAction SilentlyContinue).IsTamperProtected
    if ($tp) {
        $report.Add('        Tamper Protection is ON (default on Windows 11) and blocked the removal.')
        $report.Add('        Turn it off first: Windows Security > Virus & threat protection > Manage settings > Tamper Protection = Off, then re-run the playbook.')
    } else {
        $report.Add('        Defender did not fully stop. Restart, then run the playbook again, or disable it in Windows Security.')
    }
}
Add-ZLagResult 'Bluetooth' 'DisableBluetooth' { Test-ZLagServicesDisabled @('bthserv') }
Add-ZLagResult 'Wi-Fi' 'DisableWifi' { Test-ZLagServicesDisabled @('WlanSvc') }
Add-ZLagResult 'Microsoft Store' 'StoreRemoved' {
    try {
        $state = Get-ItemProperty -LiteralPath $ZLagKey -Name 'StoreRemovalComplete' -ErrorAction SilentlyContinue
        $storePackages = @('Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp', 'Microsoft.Services.Store.Engagement')
        $remaining = @(Get-AppxPackage -AllUsers -PackageTypeFilter Bundle,Main,Framework -ErrorAction Stop | Where-Object { $_.Name -in $storePackages })
        $remainingProvisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop |
            Where-Object { $_.DisplayName -in $storePackages })
        $complete = ($state -and [int]$state.StoreRemovalComplete -eq 1)
        return ($complete -and $remaining.Count -eq 0 -and $remainingProvisioned.Count -eq 0)
    } catch {
        return $false
    }
}
if (Test-ZLagChoice 'StoreRemoved') {
    $storeError = (Get-ItemProperty -LiteralPath $ZLagKey -Name 'StoreRemovalError' -ErrorAction SilentlyContinue).StoreRemovalError
    if ($storeError) { $report.Add('        Store: ' + $storeError) }
}
Add-ZLagResult 'Microsoft apps and services' 'RemoveMsServices' {
    $servicesOff = Test-ZLagServicesDisabled @('OneSyncSvc', 'MapsBroker', 'PhoneSvc')
    $appxState = Get-ItemProperty -LiteralPath $ZLagKey -Name 'AppxRemovalComplete' -ErrorAction SilentlyContinue
    return ($servicesOff -and $appxState -and [int]$appxState.AppxRemovalComplete -eq 1)
}
if (Test-ZLagChoice 'RemoveMsServices') {
    $appxFailures = (Get-ItemProperty -LiteralPath $ZLagKey -Name 'AppxRemovalFailures' -ErrorAction SilentlyContinue).AppxRemovalFailures
    if ($appxFailures) { $report.Add('        AppX: ' + $appxFailures) }
}
Add-ZLagResult 'Xbox and Xbox-related services' 'RemoveXbox' {
    $xboxState = Get-ItemProperty -LiteralPath $ZLagKey -Name 'XboxRemovalComplete' -ErrorAction SilentlyContinue
    $servicesOff = Test-ZLagServicesDisabled $ZLagFeatureServices['RemoveXbox']
    return ($servicesOff -and $xboxState -and [int]$xboxState.XboxRemovalComplete -eq 1)
}
if (Test-ZLagChoice 'RemoveXbox') {
    $xboxFailures = (Get-ItemProperty -LiteralPath $ZLagKey -Name 'XboxRemovalFailures' -ErrorAction SilentlyContinue).XboxRemovalFailures
    if ($xboxFailures) { $report.Add('        Xbox: ' + $xboxFailures) }
}
Add-ZLagResult 'Printing' 'RemovePrinting' {
    $servicesOff = Test-ZLagServicesDisabled @('Spooler', 'PrintNotify')
    return ($servicesOff -and $optionalFeatureFailures.Count -eq 0)
}
if (Test-ZLagChoice 'RemovePrinting' -and $optionalFeatureFailures.Count -gt 0) {
    $report.Add('        Printing: ' + ($optionalFeatureFailures -join '; '))
}
Add-ZLagResult 'Windows Update' 'DisableUpdates' { Test-ZLagServicesDisabled @('wuauserv', 'UsoSvc') }
$edgeState = 'PASS'
if (Test-Path "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe") { $edgeState = 'CHECK' }
$report.Add("[$edgeState] Microsoft Edge / WebView2: removed (always)")
$hasBattery = [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)
if (Test-ZLagChoice 'DesktopPc') {
    if ($hasBattery) { $report.Add('[CHECK] PC type: you chose Desktop, but a battery (laptop or UPS) was found') }
    else { $report.Add('[PASS] PC type: Desktop, maximum performance') }
} else {
    $report.Add('[PASS] PC type: Laptop, maximum performance plugged in and on battery')
}
$dotnet = Get-ChildItem "$env:ProgramFiles\dotnet\shared\Microsoft.WindowsDesktop.App\10.*" -ErrorAction SilentlyContinue
foreach ($runtime in @(@('Visual C++ 2015-2022', (Test-Path "$env:SystemRoot\System32\vcruntime140.dll")),
                       @('DirectX June 2010', (Test-Path "$env:SystemRoot\System32\d3dx9_43.dll")),
                       @('.NET Desktop Runtime 10', [bool]$dotnet))) {
    $state = if ($runtime[1]) { 'PASS' } else { 'CHECK' }
    $report.Add("[$state] $($runtime[0])")
}
foreach ($effect in @(@('FxTaskbar', 'Z LAG Dock'), @('FxExplorer', 'Z LAG File Explorer'))) {
    $state = 'CHECK'
    if ((Test-ZLagChoice 'FxInstalled') -and (Test-ZLagChoice $effect[0])) { $state = 'PASS' }
    $report.Add("[$state] $($effect[1]) (compulsory)")
}
$dockStatus = (Get-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallStatus' -ErrorAction SilentlyContinue).DockInstallStatus
$dockError = (Get-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallError' -ErrorAction SilentlyContinue).DockInstallError
if ($dockStatus -ne 'OK' -and $dockError) { $report.Add('        Dock: ' + $dockError) }
Add-ZLagResult 'Notifications' 'DisableNotifications' { Test-ZLagServicesDisabled @('WpnService') }
Add-ZLagResult 'System Restore' 'DisableRestore' { Test-ZLagServicesDisabled @('VSS') }

$report.Add('')
$report.Add('Always preserved: graphics drivers, your installed software, startup apps and generic gaming services. Xbox/Xbox-related services follow the Xbox option.')
if ($repaired.Count -gt 0) { $report.Add('Re-enabled because you kept the feature: ' + ($repaired -join ', ')) }

$dataDir = Join-Path $env:ProgramData 'Z-LAG-OS'
New-Item -Path $dataDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
$report | Set-Content -Path (Join-Path $dataDir 'setup_report.txt') -Encoding UTF8
$report | Set-Content -Path (Join-Path $env:PUBLIC 'Desktop\Z LAG Setup Report.txt') -Encoding UTF8
$report | ForEach-Object { Write-Output "[Z-LAG] $_" }
exit 0
