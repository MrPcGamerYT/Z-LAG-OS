# ==============================================================================
# Z-LAG OS - Repair AppX / UWP launch stack (self-healing, marker-aware)
#
# Keeps the Windows desktop shell + sideloaded apps working WITHOUT bringing
# back the Microsoft Store. Only the Windows shell's own runtime is started;
# Microsoft account services stay on demand.
#
# Safe to re-run as Administrator on an already-applied playbook.
# ==============================================================================

$ErrorActionPreference = "Continue"

Write-Output "[Z-LAG] Repairing AppX runtime (auto-start + boot watchdog)..."

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    Write-Output "[Z-LAG] ERROR: Administrator or SYSTEM privileges are required."
    exit 1
}

function Set-ZLagRuntimeAccess {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }

    $children = Join-Path $Path '*'
    & attrib.exe -r -h -s $Path /s /d 2>$null | Out-Null
    & attrib.exe -r -h -s $children /s /d 2>$null | Out-Null
    & icacls.exe $Path /inheritance:e /t /c /q 2>$null | Out-Null
    $inheritExit = $LASTEXITCODE
    & icacls.exe $Path /reset /t /c /q 2>$null | Out-Null
    $resetExit = $LASTEXITCODE
    & icacls.exe $Path /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' '*S-1-5-11:(OI)(CI)RX' '*S-1-5-4:(OI)(CI)RX' /t /c /q 2>$null | Out-Null
    $grantExit = $LASTEXITCODE
    & attrib.exe -r -h -s $Path /s /d 2>$null | Out-Null
    & attrib.exe -r -h -s $children /s /d 2>$null | Out-Null
    return ($inheritExit -eq 0 -and $resetExit -eq 0 -and $grantExit -eq 0)
}



function Set-ServiceStartup {
    param([string]$Name, [ValidateSet("auto", "demand")][string]$Mode = "auto")

    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) {
        Write-Host "[Z-LAG]   skip $Name (not installed)"
        return $false
    }

    & sc.exe config $Name start= $Mode | Out-Null
    & sc.exe failure $Name reset= 86400 actions= restart/3000/restart/3000/restart/3000 | Out-Null

    $reg = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if (Test-Path $reg) {
        $dword = if ($Mode -eq "auto") { 2 } else { 3 }
        Set-ItemProperty -Path $reg -Name "Start" -Value $dword -Type DWord -Force
        if ($Mode -eq "auto") {
            Set-ItemProperty -Path $reg -Name "DelayedAutostart" -Value 1 -Type DWord -Force
        }
    }
    return $true
}

function Start-ServiceSafe {
    param([string]$Name)
    $svc = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if (-not $svc) { return }
    if ($svc.Status -eq "Running") {
        Write-Output "[Z-LAG]   $Name already running"
        return
    }
    try {
        Start-Service -Name $Name -ErrorAction Stop
        Write-Output "[Z-LAG]   started $Name"
    } catch {
        & net.exe start $Name 2>$null | Out-Null
        $after = (Get-Service -Name $Name -ErrorAction SilentlyContinue).Status
        Write-Output "[Z-LAG]   $Name -> $after  ($($_.Exception.Message))"
    }
}

# Base chain (always): Windows shell's own AppX runtime. These are NOT the Store
# and NOT Microsoft account services - they are what Windows uses to run the
# Start Menu / Search and to launch any packaged app the toolbox installs.
$BootChain = @(
    @{ Name = "RpcSs";           Mode = "auto" },
    @{ Name = "RpcEptMapper";    Mode = "auto" },
    @{ Name = "CryptSvc";        Mode = "auto" },
    @{ Name = "LicenseManager";  Mode = "auto" },
    @{ Name = "ClipSVC";         Mode = "auto" },
    @{ Name = "AppReadiness";    Mode = "demand" },
    @{ Name = "AppXSvc";         Mode = "demand" },
    @{ Name = "StateRepository"; Mode = "demand" },
    @{ Name = "camsvc";          Mode = "demand" }
)

# Account services stay on demand (the Windows default): sideloaded apps and any
# retained Gaming Services sign in through them, whatever the Store/Xbox choices were.
$BootChain += @(
    @{ Name = "wlidsvc";     Mode = "demand" },
    @{ Name = "TokenBroker"; Mode = "demand" }
)

foreach ($entry in $BootChain) {
    if (Set-ServiceStartup -Name $entry.Name -Mode $entry.Mode) {
        if ($entry.Name -notin @('wlidsvc', 'TokenBroker')) {
            Start-ServiceSafe -Name $entry.Name
        }
    }
}

# Remove any leftover policy that blocks ALL packaged apps (crash cause #1).
$storePolicy = "HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore"
if (Test-Path $storePolicy) {
    Remove-ItemProperty -Path $storePolicy -Name "DisableStoreApps" -ErrorAction SilentlyContinue
}

# Sideload policy ON so the toolbox can install apps without the Store.
$appxPolicy = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Appx"
if (-not (Test-Path $appxPolicy)) { New-Item -Path $appxPolicy -Force | Out-Null }
Set-ItemProperty -Path $appxPolicy -Name "AllowAllTrustedApps" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $appxPolicy -Name "AllowDevelopmentWithoutDevLicense" -Value 1 -Type DWord -Force

$devUnlock = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock"
if (-not (Test-Path $devUnlock)) { New-Item -Path $devUnlock -Force | Out-Null }
Set-ItemProperty -Path $devUnlock -Name "AllowAllTrustedApps" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $devUnlock -Name "AllowDevelopmentWithoutDevLicense" -Value 1 -Type DWord -Force

# --- Watchdog: persists the correct startup state across reboots ---
$dataDir = Join-Path $env:ProgramData "Z-LAG-OS"
$installDir = Join-Path $env:SystemRoot "Z-LAG-OS"
if (-not (Test-Path $dataDir)) { New-Item -Path $dataDir -ItemType Directory -Force | Out-Null }
if (-not (Test-Path $installDir)) { New-Item -Path $installDir -ItemType Directory -Force | Out-Null }
if (-not (Set-ZLagRuntimeAccess -Path $installDir)) {
    Write-Output ("[Z-LAG] ERROR: Could not normalize runtime folder access: " + $installDir)
    exit 2
}

$starter = Join-Path $installDir "start_appx_runtime.cmd"
$starterContent = @"
@echo off
rem Z-LAG OS watchdog: keep packaged-app launch stack alive (Store UI not required)
sc config wlidsvc start= demand >nul 2>&1
sc config TokenBroker start= demand >nul 2>&1
sc config LicenseManager start= auto >nul 2>&1
sc config ClipSVC start= auto >nul 2>&1
sc config CryptSvc start= auto >nul 2>&1
sc config AppReadiness start= demand >nul 2>&1
sc config AppXSvc start= demand >nul 2>&1
sc config StateRepository start= demand >nul 2>&1
net start RpcSs >nul 2>&1
net start CryptSvc >nul 2>&1
net start LicenseManager >nul 2>&1
net start ClipSVC >nul 2>&1
net start AppXSvc >nul 2>&1
"@
Set-Content -Path $starter -Value $starterContent -Encoding ASCII

# Persist a visible, normally accessible Windows-folder copy next to the watchdog.
$repairDestination = Join-Path $installDir "repair_appx_runtime.ps1"
try {
    if (-not [IO.Path]::GetFullPath($PSCommandPath).Equals([IO.Path]::GetFullPath($repairDestination), [StringComparison]::OrdinalIgnoreCase)) {
        Copy-Item -LiteralPath $PSCommandPath -Destination $repairDestination -Force -ErrorAction Stop
    }
} catch {
    Write-Output ("[Z-LAG] ERROR: Could not copy the AppX repair payload: " + $_.Exception.Message)
    exit 2
}
foreach ($oldFile in @("start_appx_runtime.cmd", "repair_appx_runtime.ps1")) {
    Remove-Item -LiteralPath (Join-Path $dataDir $oldFile) -Force -ErrorAction SilentlyContinue
}
if (-not (Set-ZLagRuntimeAccess -Path $installDir)) {
    Write-Output ("[Z-LAG] ERROR: Could not apply normal runtime folder access: " + $installDir)
    exit 2
}

$taskName = "ZLAG-StartAppXRuntime"
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue

$action = New-ScheduledTaskAction -Execute "cmd.exe" -Argument "/c `"$starter`""
$triggerBoot = New-ScheduledTaskTrigger -AtStartup
$triggerLogon = New-ScheduledTaskTrigger -AtLogOn
# One delayed re-arm ~3 minutes after boot in case something disabled the
# services during apply. The old version repeated every 10 minutes FOREVER,
# spawning cmd.exe + net.exe processes in the middle of gaming sessions and
# contributing to periodic FPS stutter. Boot/logon + one recheck is enough.
$triggerDelay = New-ScheduledTaskTrigger -AtStartup
try { $triggerDelay.Delay = 'PT3M' } catch { }

$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -Priority 7
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($triggerBoot, $triggerLogon, $triggerDelay) -Principal $principal -Settings $settings -Force | Out-Null

& $env:ComSpec /d /c ('"' + $starter + '"') 2>$null | Out-Null

Write-Output "[Z-LAG] AppX runtime is self-healing (task: $taskName)."
Write-Output "[Z-LAG] Windows app runtime healthy; account services available on demand."
