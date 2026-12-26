# Test VM only: install the playbook on a fresh Windows, restart and check it.
# Never run this on your own PC.
param([switch]$Setup)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$home_ = 'C:\zlagvm'
$results = Join-Path $home_ 'results'

function Log([string]$Text) {
    Add-Content (Join-Path $results 'progress.log') ('{0:HH:mm:ss}  {1}' -f (Get-Date), $Text)
}
function Check([string]$Name, [scriptblock]$Test) {
    try { $value = & $Test } catch { $value = "ERROR: $_" }
    Log ('CHECK {0} = {1}' -f $Name, (($value | Out-String).Trim() -replace '\r?\n', '; '))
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
    Check 'dockStartedByItself' { [bool](Get-Process ZLagDock -ErrorAction SilentlyContinue) }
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
    Check 'dockTask' { (Get-ScheduledTask -TaskName 'Z-LAG Dock').State }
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
& '$home_\repo\tests\visual_test.ps1' *> '$results\behaviour.log'
Set-Content '$home_\behaviour.done' 1
"@
    Register-Logon 'ZLagBehaviour' "$home_\behaviour.ps1" 'Limited'
    Start-ScheduledTask -TaskName 'ZLagBehaviour'
    for ($i = 0; $i -lt 120 -and -not (Test-Path "$home_\behaviour.done"); $i++) { Start-Sleep -Seconds 10 }
    Log "behaviour checks finished: $(Test-Path "$home_\behaviour.done")"
    Get-Content "$results\behaviour.log" -ErrorAction SilentlyContinue | Where-Object { $_ -match '::|rror' } |
        Select-Object -First 25 | ForEach-Object { Log $_ }

    $remove = "$env:ProgramFiles\Z LAG\Dock\Remove Z LAG Dock.cmd"
    Check 'uninstall' {
        if (-not (Test-Path $remove)) { return 'no removal script' }
        Start-ScheduledTask -TaskName 'Z-LAG Dock'; Start-Sleep 8
        cmd.exe /c "`"$remove`" < nul" | Out-Null
        Start-Sleep 8
        Add-Type -Namespace Vm -Name Win -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern System.IntPtr FindWindow(string c, string t); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr w);'
        "process=$([bool](Get-Process ZLagDock -ErrorAction SilentlyContinue)) task=$([bool](Get-ScheduledTask -TaskName 'Z-LAG Dock' -ErrorAction SilentlyContinue)) " +
        "taskbarVisible=$([Vm.Win]::IsWindowVisible([Vm.Win]::FindWindow('Shell_TrayWnd', $null)))"
    }
    Log 'DONE'
    Start-Sleep -Seconds 5
    & robocopy.exe $results \\host.lan\Data /E /R:3 /W:5 | Out-Null
}
