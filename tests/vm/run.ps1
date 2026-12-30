# Test VM only: install the playbook on a fresh Windows, restart and check it.
# Never run this on your own PC.
param([switch]$Setup)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$home_ = 'C:\zlagvm'
$results = Join-Path $home_ 'results'
$debloatVerifier = Join-Path $home_ 'repo/tests/vm/verify_debloat.ps1'

function Log([string]$Text) {
    Add-Content (Join-Path $results 'progress.log') ('{0:HH:mm:ss}  {1}' -f (Get-Date), $Text)
}
function Check([string]$Name, [scriptblock]$Test) {
    try { $value = & $Test } catch { $value = "ERROR: $_" }
    Log ('CHECK {0} = {1}' -f $Name, (($value | Out-String).Trim() -replace '\r?\n', '; '))
}
function Get-MixedRealityInventory {
    $installed = @(Get-AppxPackage -AllUsers -PackageTypeFilter Bundle,Main,Framework -Name '*MixedReality.Portal*' -ErrorAction SilentlyContinue)
    $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
        Where-Object { $_.PackageName -like '*MixedReality.Portal*' })
    $identities = @($installed | ForEach-Object { $_.PackageFullName }) +
        @($provisioned | ForEach-Object { $_.PackageName })
    [pscustomobject]@{
        InstalledCount = $installed.Count
        ProvisionedCount = $provisioned.Count
        Identities = $identities
    }
}
function Register-Logon([string]$Name, [string]$Script, [string]$Level, [switch]$AtLogon) {
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File $Script"
    $principal = New-ScheduledTaskPrincipal -UserId "$env:COMPUTERNAME\Docker" -LogonType Interactive -RunLevel $Level
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
    $task = @{ TaskName = $Name; Action = $action; Principal = $principal; Settings = $settings; Force = $true }
    if ($AtLogon) { $task.Trigger = New-ScheduledTaskTrigger -AtLogOn }
    Register-ScheduledTask @task | Out-Null
}

if ($Setup) {
    New-Item -ItemType Directory -Path $results -Force | Out-Null
    Copy-Item C:\OEM\* $home_ -Recurse -Force
    Register-Logon 'ZLagVmTest' "$home_\run.ps1" 'Highest' -AtLogon
    Register-Logon 'ZLagVmSync' "$home_\sync.ps1" 'Highest' -AtLogon
    Log 'setup: test registered, restarting in two minutes'
    & shutdown.exe /r /t 120
    return
}

$stageFile = Join-Path $home_ 'stage'
$stage = if (Test-Path $stageFile) { [int](Get-Content $stageFile) } else { 1 }
Start-ScheduledTask -TaskName 'ZLagVmSync'

function Snapshot([string]$Label) {
    $os = Get-CimInstance Win32_OperatingSystem
    Log ('{0}: {1} build {2}; processes {3}; running services {4}; used RAM {5} MB' -f $Label, $os.Caption, $os.BuildNumber,
        @(Get-Process).Count, @(Get-Service | Where-Object Status -eq 'Running').Count,
        [int](($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1024))
}

if ($stage -eq 1) {
    Start-Sleep -Seconds 90
    Snapshot 'before'
    # Save the actual package identities before the playbook changes the image.
    # This makes a later absence check meaningful instead of passing on an app
    # that was never installed in the VM.
    $mixedRealityBefore = Get-MixedRealityInventory
    Set-Content (Join-Path $results 'mixed-reality-before.txt') (
        "installed=$($mixedRealityBefore.InstalledCount) provisioned=$($mixedRealityBefore.ProvisionedCount)"
    )
    Check 'mixedRealityBefore' {
        "installed=$($mixedRealityBefore.InstalledCount) provisioned=$($mixedRealityBefore.ProvisionedCount) " +
            ($mixedRealityBefore.Identities -join ' ')
    }
    & $debloatVerifier -Baseline -Results $results -RepoRoot "$home_\repo"
    if ($LASTEXITCODE -ne 0) { Log "CHECK debloatBaseline = FAIL: verifier exit $LASTEXITCODE" }
    # Baseline: which of these errors does untouched Windows already log?
    Check 'serviceFailuresBefore' {
        $e = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 7000, 7001, 7023, 7031, 7034; StartTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime } -ErrorAction SilentlyContinue
        if ($e) { ($e | ForEach-Object { ($_.Message -split '\r?\n')[0] } | Sort-Object -Unique | Select-Object -First 15) -join ' | ' } else { 'none' }
    }
    Get-Service | Select-Object Name, Status, StartType | Export-Csv "$results\services-before.csv" -NoTypeInformation
    try {
        Add-MpPreference -ExclusionPath $home_ -ErrorAction Stop
        Set-MpPreference -DisableRealtimeMonitoring $true -ErrorAction Stop
    } catch { Log "defender preference: $_" }
    try {
        [Net.ServicePointManager]::SecurityProtocol = 'Tls12'
        for ($i = 0; $i -lt 10 -and -not (Test-Connection github.com -Count 1 -Quiet) -and $i -lt 3; $i++) { Start-Sleep 10 }
        Invoke-WebRequest -UseBasicParsing -OutFile "$home_\cli.zip" `
            -Uri 'https://github.com/Ameliorated-LLC/trusted-uninstaller-cli/releases/download/0.8.4/CLI-Standalone.zip'
        Expand-Archive "$home_\cli.zip" "$home_\cli" -Force
        $exe = Get-ChildItem "$home_\cli" -Recurse -Filter 'TrustedUninstaller.CLI.exe' | Select-Object -First 1
        $playbook = Join-Path $exe.DirectoryName 'playbook'
        Copy-Item "$home_\repo\src" $playbook -Recurse -Force
        # The command line cannot show AME Wizard's preparation screens.
        $conf = [IO.File]::ReadAllText("$playbook\playbook.conf") -replace '(?s)<Requirements>.*?</Requirements>', ''
        [IO.File]::WriteAllText("$playbook\playbook.conf", $conf)
        $options = @((Get-Content "$home_\options.txt" -Raw).Trim() -split '\s+')
        Log "playbook starting with: $options"
        Set-Content $stageFile 2
        $run = Start-Process $exe.FullName -ArgumentList (@("`"$playbook`"") + $options) -WorkingDirectory $exe.DirectoryName `
            -RedirectStandardOutput "$results\cli.log" -RedirectStandardError "$results\cli-errors.log" -PassThru
        $deadline = (Get-Date).AddMinutes(100)
        while (-not $run.HasExited -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 60
            Log ('playbook: ' + (Get-Content "$results\cli.log" -Tail 1))
        }
        if ($run.HasExited) { Log "playbook finished, exit code $($run.ExitCode)" } else { Log 'CHECK playbookFinished = False (100 minute limit)' }
        Get-ChildItem $exe.DirectoryName -Recurse -Include '*.log', '*.txt' -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\Logs\\' } |
            ForEach-Object { Copy-Item $_.FullName "$results\ame-$($_.Name)" -Force }
    } catch { Log "CHECK playbookStarted = ERROR: $_" }
    Set-Content $stageFile 2
    Log 'restarting after the playbook'
    & shutdown.exe /r /f /t 45
    return
}

if ($stage -eq 2) {
    Set-Content $stageFile 3
    Log 'signed in after the restart'
    Start-Sleep -Seconds 180
    Snapshot 'after'
    $marker = Get-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' -ErrorAction SilentlyContinue
    Check 'markers' { ($marker.PSObject.Properties | Where-Object { $_.Name -notlike 'PS*' } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ' }

    # Verify the security-specific policies independently of the generic
    # notification choice. The remove VM uses notifications-off; keep uses
    # notifications-keep in the workflow matrix.
    $vmOptions = @((Get-Content "$home_\options.txt" -Raw).Trim() -split '\s+')
    $msRemove = $vmOptions -contains 'ms-remove'
    $mixedRealityAfter = Get-MixedRealityInventory
    $mixedRealityBeforeText = ''
    $mixedRealityBeforeFile = Join-Path $results 'mixed-reality-before.txt'
    if (Test-Path -LiteralPath $mixedRealityBeforeFile) {
        $mixedRealityBeforeText = Get-Content -LiteralPath $mixedRealityBeforeFile -Raw
    }
    Check 'mixedRealityRemoval' {
        if (-not $msRemove) { 'SKIPPED: ms-remove not selected' }
        elseif ($mixedRealityAfter.InstalledCount -gt 0 -or $mixedRealityAfter.ProvisionedCount -gt 0) {
            'FAIL: ' + ($mixedRealityAfter.Identities -join '; ')
        }
        elseif ($mixedRealityBeforeText -notmatch 'installed=[1-9]|provisioned=[1-9]') {
            'SKIPPED: no Mixed Reality package in the before inventory'
        }
        else {
            'PASS: installed=0 provisioned=0; before=' + $mixedRealityBeforeText.Trim()
        }
    }
    $defenderRemoved = $vmOptions -contains 'defender-disable'
    $securityNotificationPolicies = @(
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications'; Name = 'DisableNotifications'; Removed = '1'; Suppressed = '1' },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender Security Center\Notifications'; Name = 'DisableEnhancedNotifications'; Removed = '1'; Suppressed = '1' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows Defender Security Center\Notifications'; Name = 'DisableNotifications'; Removed = '1'; Suppressed = '1' },
        @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows Defender Security Center\Notifications'; Name = 'DisableEnhancedNotifications'; Removed = '1'; Suppressed = '1' },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\UX Configuration'; Name = 'Notification_Suppress'; Removed = '1'; Suppressed = '1' },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\UX Configuration'; Name = 'SuppressRebootNotification'; Removed = '1'; Suppressed = '1' },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Reporting'; Name = 'DisableEnhancedNotifications'; Removed = '1'; Suppressed = '1' },
        @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Advanced Threat Protection'; Name = 'ShowAlertWindow'; Removed = '0'; Suppressed = '0' }
    )
    $securityNotificationRows = @()
    $securityNotificationFailures = @()
    foreach ($policy in $securityNotificationPolicies) {
        $value = $null
        if (Test-Path -LiteralPath $policy.Path) {
            $item = Get-ItemProperty -LiteralPath $policy.Path -ErrorAction SilentlyContinue
            if ($null -ne $item) {
                $property = $item.PSObject.Properties[$policy.Name]
                if ($null -ne $property) { $value = $property.Value }
            }
        }
        $actual = if ($null -eq $value) { 'absent' } else { [string]$value }
        $securityNotificationRows += "$($policy.Name)=$actual"
        $expected = if ($defenderRemoved) { $policy.Removed } else { $null }
        if (($defenderRemoved -and $actual -ne $expected) -or (-not $defenderRemoved -and $actual -eq $policy.Suppressed)) {
            $securityNotificationFailures += "$($policy.Path)\$($policy.Name)=$actual"
        }
    }
    Check 'securityNotificationPolicies' {
        if ($securityNotificationFailures.Count -gt 0) { 'FAIL: ' + ($securityNotificationFailures -join '; ') }
        else { 'PASS: ' + ($securityNotificationRows -join ' ') }
    }
    Check 'dockStandaloneProcess' { [bool](Get-Process ZLagDock -ErrorAction SilentlyContinue) }
    Check 'dockRegistration' {
        $r = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Z LAG Dock' -ErrorAction SilentlyContinue
        if (-not $r) { 'missing' } else { "version=$($r.DisplayVersion) location=$($r.InstallLocation) uninstall=$($r.UninstallString)" }
    }
    Check 'dockFiles' {
        $r = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Z LAG Dock' -ErrorAction SilentlyContinue
        $location = if ($r) { ([string]$r.InstallLocation).Trim('"').TrimEnd('\') } else { '' }
        if (-not $location) { 'missing' } else {
            "exe=$(Test-Path -LiteralPath (Join-Path $location 'ZLagDock.exe')) shim=$(@(Get-ChildItem -LiteralPath $location -Filter 'ZLagDockShim*.dll' -ErrorAction SilentlyContinue).Count) uninstaller=$(Test-Path -LiteralPath (Join-Path $location 'uninstall.exe'))"
        }
    }
    Check 'dockRunAndShim' {
        $run = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Z LAG Dock' -ErrorAction SilentlyContinue
        $sso = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\ShellServiceObjects\{7C3A9E52-4D6B-4F1A-9E8D-2B5C6A7D8E9F}'
        $com = 'HKCU:\Software\Classes\CLSID\{7C3A9E52-4D6B-4F1A-9E8D-2B5C6A7D8E9F}\InprocServer32'
        $runText = if ($run) { [string]$run.PSObject.Properties['Z LAG Dock'].Value } else { 'missing' }
        "run=$runText shellService=$(Test-Path -LiteralPath $sso) com=$(Test-Path -LiteralPath $com)"
    }
    Check 'dockError' { if (Test-Path "$env:TEMP\zlagdock.log") { Get-Content "$env:TEMP\zlagdock.log" -Raw } else { 'none' } }
    Check 'explorerRunning' { [bool](Get-Process explorer -ErrorAction SilentlyContinue) }
    Check 'network' { (New-Object Net.Sockets.TcpClient('github.com', 443)).Connected }
    Check 'edgeRemoved' { -not (Test-Path "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe") }
    Check 'services' {
        ('Audiosrv', 'AudioEndpointBuilder', 'Dhcp', 'Dnscache', 'NlaSvc', 'Schedule', 'EventLog', 'BFE', 'mpssvc', 'WinDefend',
            'CryptSvc', 'Themes', 'UserManager', 'ProfSvc', 'WpnService', 'Spooler', 'wuauserv', 'BITS', 'InstallService', 'AppXSvc',
            'ClipSVC', 'bthserv', 'WlanSvc', 'WSearch', 'VSS' | ForEach-Object {
                $s = Get-Service $_ -ErrorAction SilentlyContinue
                if ($s) { "$_=$($s.Status)/$($s.StartType)" } else { "$_=absent" }
            }) -join ' '
    }
    Check 'apps' {
        ('WindowsStore', 'WindowsCalculator', 'Windows.Photos', 'WindowsNotepad', 'XboxGamingOverlay', 'GamingServices', 'MicrosoftTeams',
            'Copilot', 'ShellExperienceHost', 'StartMenuExperienceHost', 'SecHealthUI' | ForEach-Object {
                "$_=$([bool](Get-AppxPackage -Name "*$_*"))"
            }) -join ' '
    }
    Check 'runtimes' {
        "vc64=$(Test-Path "$env:SystemRoot\System32\vcruntime140.dll") vc86=$(Test-Path "$env:SystemRoot\SysWOW64\vcruntime140.dll") " +
        "directx=$(Test-Path "$env:SystemRoot\System32\d3dx9_43.dll") dotnet10=$([bool](Get-Item "$env:ProgramFiles\dotnet\shared\Microsoft.WindowsDesktop.App\10.*"))"
    }
    Check 'defenderTraces' {
        $id = '{09A47860-11B0-4DA5-AFA5-26D86198A780}'
        "menuBlocked=$([bool](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked').$id) " +
        "securityApp=$([bool](Get-AppxPackage -AllUsers *SecHealthUI*))"
    }
    Check 'gamingPackages' { (Get-AppxPackage -AllUsers | Where-Object { $_.Name -match 'Xbox|Gaming' }).Name -join ' ' }
    Check 'toolbox' { [bool](Get-ChildItem "$env:PUBLIC\Desktop", "$env:USERPROFILE\Desktop" -Filter '*Toolbox*') }
    Check 'dockTask' {
        $name = 'Z LAG Dock ({0})' -f $env:USERNAME
        $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        if (-not $task) { $task = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'Z LAG Dock (*)' } | Select-Object -First 1 }
        if ($task) { "$($task.TaskName)=$($task.State)" } else { 'missing' }
    }
    Check 'playbookErrors' {
        $lines = Get-ChildItem "$env:ProgramData\AME\Logs", "$home_\cli" -Recurse -Include 'Log.yml', 'Output.txt' -ErrorAction SilentlyContinue |
            ForEach-Object { Copy-Item $_.FullName "$results\ame-$($_.Directory.Name)-$($_.Name)" -Force; Select-String -LiteralPath $_.FullName -Pattern 'error|exception|failed' -Context 0, 2 }
        if ($lines) { ($lines | Select-Object -First 12 | Out-String) } else { 'none' }
    }
    Check 'defenderService' { (Get-Service WinDefend).Status; (Get-MpComputerStatus).IsTamperProtected }
    Check 'defenderDisableStatus' {
        $m = Get-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' -ErrorAction SilentlyContinue
        ($m.PSObject.Properties | Where-Object { $_.Name -like 'DefenderStatus_*' } | ForEach-Object { "$($_.Name.Substring(15))=$($_.Value)" }) -join ' '
    }
    Check 'settingsOpens' { Start-Process 'ms-settings:'; Start-Sleep 12; [bool](Get-Process SystemSettings -ErrorAction SilentlyContinue) }
    Get-Process SystemSettings -ErrorAction SilentlyContinue | Stop-Process -Force
    Check 'startMenuProcess' { [bool](Get-Process StartMenuExperienceHost -ErrorAction SilentlyContinue) }
    Check 'crashes' {
        $e = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime } -ErrorAction SilentlyContinue
        if ($e) { ($e | ForEach-Object { ($_.Message -split '\r?\n')[0] } | Sort-Object -Unique) -join ' | ' } else { 'none' }
    }
    Check 'serviceFailures' {
        $e = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 7000, 7001, 7023, 7031, 7034; StartTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime } -ErrorAction SilentlyContinue
        if ($e) { ($e | ForEach-Object { ($_.Message -split '\r?\n')[0] } | Sort-Object -Unique | Select-Object -First 15) -join ' | ' } else { 'none' }
    }
    Check 'setupReport' {
        $report = Get-ChildItem "$env:USERPROFILE\Desktop", "$env:PUBLIC\Desktop" -Filter '*.txt' -ErrorAction SilentlyContinue |
            Where-Object { (Get-Content $_.FullName -TotalCount 1) -like 'Z LAG OS - Setup Report*' } | Select-Object -First 1
        if ($report) { Copy-Item $report.FullName "$results\setup-report.txt" -Force; (Get-Content $report.FullName) -join "`n" } else { 'missing' }
    }
    Get-Service | Select-Object Name, Status, StartType | Export-Csv "$results\services-after.csv" -NoTypeInformation

    # The mouse-driven checks run without elevation, like a normal desktop session.
    Set-Content "$home_\behaviour.ps1" @"
`$env:ZLAG_VM = '$results'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$home_\repo\tests\visual_test.ps1' *> '$results\behaviour.log'
`$code = `$LASTEXITCODE
Set-Content '$home_\behaviour.exit' `$code
Set-Content '$home_\behaviour.done' 1
"@
    Register-Logon 'ZLagBehaviour' "$home_\behaviour.ps1" 'Limited'
    Start-ScheduledTask -TaskName 'ZLagBehaviour'
    for ($i = 0; $i -lt 120 -and -not (Test-Path "$home_\behaviour.done"); $i++) { Start-Sleep -Seconds 10 }
    Log "behaviour checks finished: $(Test-Path "$home_\behaviour.done")"
    Get-Content "$results\behaviour.log" -ErrorAction SilentlyContinue | Where-Object { $_ -match '::|rror' } |
        Select-Object -First 25 | ForEach-Object { Log $_ }
    $dockExit = -1
    if (Test-Path "$home_\behaviour.exit") { $dockExit = [int](Get-Content "$home_\behaviour.exit" -Raw) }
    Check 'dockIntegration' {
        if ($dockExit -eq 0) { 'PASS' } else { "FAIL: visual test exit $dockExit" }
    }

    Check 'dockUninstall' {
        $registration = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Z LAG Dock' -ErrorAction SilentlyContinue
        if (-not $registration -or -not $registration.UninstallString) { return 'FAIL: no v7 uninstall registration' }
        $uninstall = [string]$registration.UninstallString.Trim('"')
        if (-not (Test-Path -LiteralPath $uninstall)) { return "FAIL: uninstaller missing: $uninstall" }
        $location = ([string]$registration.InstallLocation).Trim('"').TrimEnd('\')
        $exe = Join-Path $location 'ZLagDock.exe'
        $run = Start-Process -FilePath $uninstall -ArgumentList '/S' -Wait -PassThru
        $deadline = (Get-Date).AddSeconds(60)
        do {
            $stillRegistration = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Z LAG Dock' -ErrorAction SilentlyContinue
            $stillTask = Get-ScheduledTask -TaskName "Z LAG Dock ($env:USERNAME)" -ErrorAction SilentlyContinue
            if (-not $stillTask) { $stillTask = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'Z LAG Dock (*)' } | Select-Object -First 1 }
            $stillExe = Test-Path -LiteralPath $exe
            if (-not $stillRegistration -and -not $stillTask -and -not $stillExe) { break }
            Start-Sleep -Seconds 2
        } while ((Get-Date) -lt $deadline)
        Add-Type -Namespace Vm -Name Win -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern System.IntPtr FindWindow(string c, string t); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr w);'
        $taskbarVisible = [Vm.Win]::IsWindowVisible([Vm.Win]::FindWindow('Shell_TrayWnd', $null))
        $dockWindow = [Vm.Win]::FindWindow('Z LAG Dock-notify', $null)
        $process = [bool](Get-Process ZLagDock -ErrorAction SilentlyContinue)
        if ($run.ExitCode -eq 0 -and -not $stillRegistration -and -not $stillTask -and -not $stillExe -and -not $process -and $dockWindow -eq [IntPtr]::Zero -and $taskbarVisible) {
            'PASS: v7 files, registration, task, process and shell restored'
        } else {
            "FAIL: exit=$($run.ExitCode) registered=$([bool]$stillRegistration) task=$([bool]$stillTask) exe=$stillExe process=$process dockWindow=$dockWindow taskbarVisible=$taskbarVisible"
        }
    }
    & $debloatVerifier -Results $results -RepoRoot "$home_\repo" -Options $vmOptions
    if ($LASTEXITCODE -ne 0) { Log "CHECK debloatVerifier = FAIL: exit $LASTEXITCODE" }

    # Start input and foreground inspection must use the same limited interactive
    # context as visual_test.ps1. An elevated scheduled task can have its Start
    # keystrokes blocked by the shell, even though its inventory checks need admin.
    $captureWrapper = Join-Path $home_ 'capture-start-menu.ps1'
    $captureExit = Join-Path $home_ 'capture.exit'
    $captureDone = Join-Path $home_ 'capture.done'
    Remove-Item $captureExit, $captureDone -Force -ErrorAction SilentlyContinue
    Set-Content $captureWrapper @"
`$code = 1
try {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File '$debloatVerifier' -CaptureOnly -Results '$results' -RepoRoot '$home_\repo' *> '$results\capture.log'
    `$code = `$LASTEXITCODE
} catch { `$code = 1 }
Set-Content '$captureExit' `$code
Set-Content '$captureDone' 1
"@
    $captureStarted = $false
    try {
        Register-Logon 'ZLagStartCapture' $captureWrapper 'Limited'
        Start-ScheduledTask -TaskName 'ZLagStartCapture'
        $captureStarted = $true
    } catch { Log "CHECK debloatVerifier = FAIL: $($_.Exception.Message)" }
    if ($captureStarted) {
        for ($i = 0; $i -lt 120 -and -not (Test-Path $captureDone); $i++) { Start-Sleep -Seconds 10 }
    }
    Log "Start capture finished: $(Test-Path $captureDone)"
    if (Test-Path $captureExit) {
        $captureExitCode = [int](Get-Content $captureExit -Raw)
        if ($captureExitCode -ne 0) { Log "CHECK debloatVerifier = FAIL: capture exit $captureExitCode" }
    } else {
        Log 'CHECK debloatVerifier = FAIL: capture task did not finish'
    }
    Start-Sleep -Seconds 5
    & robocopy.exe $results \\host.lan\Data /E /R:3 /W:5 | Out-Null
    Log 'DONE'
}
