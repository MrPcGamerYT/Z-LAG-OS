# ==============================================================================
# Z-LAG OS - Strong Windows Defender removal (defender-disable only)
# ------------------------------------------------------------------------------
# Runs ONLY when the user picks "remove Defender". Attempts every safe in-session
# method to disable Defender on Windows 10 and Windows 11, then verifies what
# actually happened and records it for the setup report.
#
# IMPORTANT - Tamper Protection:
#   On a fresh Windows 11 install Tamper Protection is ON by default. While it is
#   on, Windows blocks every Defender service/registry change (the kernel driver
#   WdFilter.sys rejects them - you get "Access is denied"). No script can defeat
#   that on a fully-patched machine. The user must turn Tamper Protection OFF first
#   (Windows Security > Virus & threat protection > Manage settings > Tamper
#   Protection = Off) - then this script removes Defender completely and cleanly.
#   When it is off, every step below succeeds. When it is on, we do everything we
#   can and report exactly what Windows still protects.
# ==============================================================================

$ErrorActionPreference = 'SilentlyContinue'
$zlag = 'HKLM:\SOFTWARE\Z-LAG-OS'
if (-not (Test-Path $zlag)) { New-Item -Path $zlag -Force | Out-Null }

# Collect what worked so the setup report can state it precisely.
$status = [ordered]@{}

function Set-ZLagStatus {
    param([string]$Key, $Value)
    $status[$Key] = $Value
    New-ItemProperty -Path $zlag -Name "DefenderStatus_$Key" -Value ([string]$Value) -PropertyType String -Force | Out-Null
}
function Invoke-ZLagTry {
    param([scriptblock]$Action)
    try { return & $Action } catch { return $null }
}

# ---- 0. Where are we? -------------------------------------------------------
$mp = Invoke-ZLagTry { Get-MpComputerStatus -ErrorAction Stop }
$tamper = if ($mp) { $mp.IsTamperProtected } else { $null }
Set-ZLagStatus 'TamperProtection' (if ($null -eq $tamper) { 'unknown' } elseif ($tamper) { 'on' } else { 'off' })

# ---- 1. Defender preferences: disable every feature we can ----------------
Invoke-ZLagTry {
    Set-MpPreference -DisableRealtimeMonitoring $true -DisableBehaviorMonitoring $true `
        -DisableBlockAtFirstSeen $true -DisableIOAVProtection $true -DisablePrivacyMode $true `
        -DisableScriptScanning $true -DisableArchiveScanning $true -DisableIntrusionPreventionSystem $true `
        -DisableAntiSpyware $true -DisableAntiVirus $true `
        -EnableControlledFolderAccess Disabled -EnableNetworkProtection Disabled -Force -ErrorAction Stop
    Set-ZLagStatus 'MpPreference' 'set'
}
# Also try to drop Tamper Protection itself. This only works inside Defender for
# Endpoint troubleshooting mode; harmless to attempt on consumer machines.
Invoke-ZLagTry { Set-MpPreference -DisableTamperProtection $true -ErrorAction Stop; Set-ZLagStatus 'DisableTamperProtection' 'attempted' }

# ---- 2. Stop + disable every Defender service ------------------------------
# User-mode first, then the kernel drivers. Each attempt is independent so one
# block (Tamper Protection) does not stop the others.
$services = @(
    'WinDefend', 'WdNisSvc', 'Sense', 'SecurityHealthService', 'wscsvc',
    'MsSense', 'SenseIR', 'WdNisDrv', 'Wdfilter'
)
foreach ($svc in $services) {
    $stopped = Invoke-ZLagTry { Stop-Service $svc -Force -ErrorAction Stop; $true }
    Set-ZLagStatus "stop-$svc" (if ($stopped) { 'stopped' } else { 'blocked' })
    $disabled = Invoke-ZLagTry { Set-Service $svc -StartupType Disabled -ErrorAction Stop; $true }
    if (-not $disabled) {
        $disabled = Invoke-ZLagTry {
            Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$svc" -Name Start -Value 4 -Type DWord -Force -ErrorAction Stop
            $true
        }
    }
    Set-ZLagStatus "disable-$svc" (if ($disabled) { 'disabled' } else { 'blocked' })
}

# ---- 3. Registry: Tamper Protection off + DisableAntiSpyware policies ------
Invoke-ZLagTry {
    New-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Defender\Features' -Name TamperProtection -Value 4 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    Set-ZLagStatus 'reg-TamperProtection' '4'
}
Invoke-ZLagTry {
    New-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows Defender\Features' -Name TamperProtectionSource -Value 2 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
}
Invoke-ZLagTry {
    foreach ($p in @('DisableAntiSpyware', 'DisableAntiVirus')) {
        New-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender' -Name $p -Value 1 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    }
    foreach ($p in @('DisableRealtimeMonitoring', 'DisableBehaviorMonitoring', 'DisableOnAccessProtection', 'DisableScanOnRealtimeEnable')) {
        New-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection' -Name $p -Value 1 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    }
    Set-ZLagStatus 'policies' 'set'
}

# ---- 4. Scheduled tasks ----------------------------------------------------
Invoke-ZLagTry {
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskPath -like '\Microsoft\Windows\Windows Defender\*' -or $_.TaskName -match 'Windows Defender' } |
        Disable-ScheduledTask -ErrorAction SilentlyContinue
    Set-ZLagStatus 'tasks' 'disabled'
}

# ---- 5. Verify -------------------------------------------------------------
$winDefend = $null
Invoke-ZLagTry { $winDefend = Get-Service WinDefend -ErrorAction Stop }
$engineRunning = [bool](Get-Process MsMpEng -ErrorAction SilentlyContinue)
Set-ZLagStatus 'WinDefend' (if ($winDefend) { "$($winDefend.Status)/$($winDefend.StartType)" } else { 'absent' })
Set-ZLagStatus 'EngineRunning' $engineRunning
# "off" only when the engine is not running and the service is not Running.
$off = (-not $engineRunning) -and ($null -eq $winDefend -or $winDefend.Status -ne 'Running')
Set-ZLagStatus 'DefenderOff' $off

foreach ($k in $status.Keys) { Write-Output ('[DEFENDER] {0} = {1}' -f $k, $status[$k]) }
if ($off) { Write-Output '[DEFENDER] Defender is fully disabled.' }
else { Write-Output '[DEFENDER] Defender is NOT fully disabled - Tamper Protection is likely still protecting it.' }
exit 0
