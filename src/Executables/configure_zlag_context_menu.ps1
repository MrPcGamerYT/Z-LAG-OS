# ==============================================================================
# Z-LAG OS - Desktop context toolbox + classic sound backend
# ------------------------------------------------------------------------------
# Removes the old visible Start Menu "Classic Sound Manager" folder and the old
# standalone Sound Manager desktop submenu. Replaces them with one top-positioned
# "Z LAG" submenu on desktop/folder backgrounds. The first commands are RAM
# Trim / Clean and Temp Clean, followed by a small set of useful maintenance and
# native classic-sound tools.
# ==============================================================================

$ErrorActionPreference = 'Continue'
$logDir = Join-Path $env:ProgramData 'Z-LAG-OS'
$installDir = Join-Path $env:SystemRoot 'Z-LAG-OS'
New-Item -Path $logDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
New-Item -Path $installDir -ItemType Directory -Force -ErrorAction SilentlyContinue | Out-Null
$logFile = Join-Path $logDir 'context_menu.log'

function Write-ZLagLog {
    param([Parameter(Mandatory = $true)][string]$Message)
    $line = '[Z-LAG-MENU] ' + $Message
    Write-Output $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
    Write-ZLagLog 'ERROR: Administrator privileges are required.'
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

function Set-ZLagRegistryValue {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Name,
        [Parameter(Mandatory = $true)][AllowEmptyString()]$Value,
        [Parameter(Mandatory = $true)][ValidateSet('String', 'ExpandString', 'DWord')][string]$Type
    )

    # -Force on an existing key would erase its values (and the installer choices).
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force -ErrorAction SilentlyContinue | Out-Null }
    if ($Name -eq '') {
        # Registry providers represent a key's unnamed/default value via Set-Item.
        Set-Item -Path $Path -Value ([Environment]::ExpandEnvironmentVariables([string]$Value)) -Force -ErrorAction SilentlyContinue
    } else {
        New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction SilentlyContinue | Out-Null
    }
}

function Get-ZLagRegistryDefault {
    param([Parameter(Mandatory = $true)][string]$Path)
    $key = Get-Item -LiteralPath $Path -ErrorAction Stop
    try { return $key.GetValue('') } finally { $key.Close() }
}

function Remove-ZLagRegistryDefault {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $key = Get-Item -LiteralPath $Path -ErrorAction Stop
    try {
        $writable = $key.OpenSubKey('', $true)
        if ($writable) {
            try { $writable.DeleteValue('', $false) } finally { $writable.Close() }
        }
    } finally { $key.Close() }
}

# ------------------------------------------------------------------------------
# 1. Remove every artifact created by the previous visible Classic Sound menu.
# ------------------------------------------------------------------------------
Write-ZLagLog 'Removing the old Classic Sound Start Menu and context-menu entries...'
$commandStore = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\CommandStore\shell'
$legacyCommandIds = @(
    'ZLAG.Sound.Playback',
    'ZLAG.Sound.Recording',
    'ZLAG.Sound.Sounds',
    'ZLAG.Sound.Communications',
    'ZLAG.Sound.Mixer',
    'ZLAG.Tools.RamTrim',
    'ZLAG.Tools.TempClean',
    'ZLAG.Tools.RecycleBin',
    'ZLAG.Tools.FlushDns',
    'ZLAG.Tools.RestartExplorer',
    'ZLAG.Tools.Sound',
    'ZLAG.Tools.Mixer',
    # Previous releases used display labels as CommandStore verb names. Remove
    # those malformed entries when upgrading to stable, space-free verb IDs.
    'Z LAG TOOLBOX GAME BOOST',
    'Z LAG TOOLBOX RAM TRIM',
    'Z LAG TOOLBOX STANDBY CLEAR',
    'Z LAG TOOLBOX TEMP CLEAN',
    'Z LAG TOOLBOX RECYCLE BIN',
    'Z LAG TOOLBOX FLUSH DNS',
    'Z LAG TOOLBOX PING TEST',
    'Z LAG TOOLBOX MAX FPS POWER',
    'Z LAG TOOLBOX SYSTEM INFO',
    'Z LAG TOOLBOX RESTART EXPLORER',
    'Z LAG TOOLBOX SOUND MANAGER',
    'Z LAG TOOLBOX VOLUME MIXER'
)
Remove-Item -Path 'HKLM:\SOFTWARE\Classes\DesktopBackground\Shell\ZLAG.ClassicSound' -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -Path 'HKLM:\SOFTWARE\Classes\Directory\Background\shell\ZLAG.ClassicSound' -Recurse -Force -ErrorAction SilentlyContinue
foreach ($id in $legacyCommandIds) {
    Remove-Item -Path (Join-Path $commandStore $id) -Recurse -Force -ErrorAction SilentlyContinue
}

# The old task created this all-user folder. Also remove per-user copies in case
# a previous version or manual repair copied the links into individual profiles.
$startMenuRoots = @(
    (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Z-LAG OS'),
    (Join-Path $env:SystemDrive 'Users\Default\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Z-LAG OS')
)
Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ErrorAction SilentlyContinue |
    ForEach-Object {
        $profilePath = (Get-ItemProperty -Path $_.PSPath -Name ProfileImagePath -ErrorAction SilentlyContinue).ProfileImagePath
        if ($profilePath) {
            $profilePath = [Environment]::ExpandEnvironmentVariables($profilePath)
            $startMenuRoots += (Join-Path $profilePath 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Z-LAG OS')
        }
    }
foreach ($startMenuRoot in ($startMenuRoots | Select-Object -Unique)) {
    Remove-Item -LiteralPath $startMenuRoot -Recurse -Force -ErrorAction SilentlyContinue
}

# ------------------------------------------------------------------------------
# 2. Keep the classic native sound backend without adding visible Start entries.
# ------------------------------------------------------------------------------
Write-ZLagLog 'Keeping the native classic sound backend enabled...'
foreach ($service in @('AudioEndpointBuilder', 'Audiosrv')) {
    & sc.exe config $service start= auto 2>$null | Out-Null
    Start-Service -Name $service -ErrorAction SilentlyContinue
}
foreach ($path in @(
    'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\MTCUVC',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows NT\CurrentVersion\MTCUVC'
)) {
    Set-ZLagRegistryValue -Path $path -Name 'EnableMtcUvc' -Value 0 -Type DWord
}
Set-ZLagRegistryValue -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer' -Name 'HideSCAVolume' -Value 0 -Type DWord

# ------------------------------------------------------------------------------
# 3. Install the action script in a stable, visible read/execute location.
# ------------------------------------------------------------------------------
$toolSource = Join-Path $PSScriptRoot 'zlag_context_tools.ps1'
$toolDestination = Join-Path $installDir 'zlag_context_tools.ps1'
if (-not (Test-Path -LiteralPath $toolSource -PathType Leaf)) {
    Write-ZLagLog ('ERROR: context action script is missing: ' + $toolSource)
    exit 2
}
if (-not (Set-ZLagRuntimeAccess -Path $installDir)) {
    Write-ZLagLog ('ERROR: Could not normalize runtime folder access: ' + $installDir)
    exit 3
}
Copy-Item -LiteralPath $toolSource -Destination $toolDestination -Force -ErrorAction Stop
Remove-Item -LiteralPath (Join-Path $logDir 'zlag_context_tools.ps1') -Force -ErrorAction SilentlyContinue
if (-not (Set-ZLagRuntimeAccess -Path $installDir)) {
    Write-ZLagLog ('ERROR: Could not apply normal runtime folder access: ' + $installDir)
    exit 3
}

$powerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
function New-ZLagToolCommand {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)][string]$Icon
    )

    $entryRoot = Join-Path $commandStore $Id
    Remove-Item -LiteralPath $entryRoot -Recurse -Force -ErrorAction SilentlyContinue
    # The key name is the verb; MUIVerb/default provide the user-facing label.
    # Keep the verb space-free for Shell versions that parse SubCommands strictly.
    Set-ZLagRegistryValue -Path $entryRoot -Name '' -Value $Label -Type String
    Set-ZLagRegistryValue -Path $entryRoot -Name 'MUIVerb' -Value $Label -Type String
    Set-ZLagRegistryValue -Path $entryRoot -Name 'Icon' -Value $Icon -Type ExpandString
    $command = '"' + $powerShell + '" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "' + $toolDestination + '" -Action ' + $Action
    Set-ZLagRegistryValue -Path (Join-Path $entryRoot 'command') -Name '' -Value $command -Type String
}

# SubCommands preserves this exact order. GAME BOOST is intentionally first -
# it is the one-click "make my PC game-ready right now" action - followed by
# the memory/cleanup tools, network tools, and the classic sound tools.
# Every action works identically on Windows 10 and Windows 11.
$toolEntries = @(
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.GameBoost'; Label = 'GAME BOOST (One-Click)'; Action = 'GameBoost'; Icon = '%SystemRoot%\System32\imageres.dll,-101' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.RamTrim'; Label = 'RAM Trim / Clean'; Action = 'RamTrim'; Icon = '%SystemRoot%\System32\taskmgr.exe' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.StandbyClear'; Label = 'Clear Standby Memory'; Action = 'StandbyClear'; Icon = '%SystemRoot%\System32\taskmgr.exe' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.TempClean'; Label = 'Temp Clean'; Action = 'TempClean'; Icon = '%SystemRoot%\System32\cleanmgr.exe' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.RecycleBin'; Label = 'Recycle Bin Clean'; Action = 'RecycleBin'; Icon = '%SystemRoot%\System32\imageres.dll,-55' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.FlushDns'; Label = 'Flush DNS Cache'; Action = 'FlushDns'; Icon = '%SystemRoot%\System32\ipconfig.exe' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.PingTest'; Label = 'Ping / Latency Test'; Action = 'PingTest'; Icon = '%SystemRoot%\System32\netshell.dll,-1' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.PowerMaxFps'; Label = 'Activate Max FPS Power Plan'; Action = 'PowerMaxFps'; Icon = '%SystemRoot%\System32\powercpl.dll,-1' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.SystemInfo'; Label = 'System Info (Gamer View)'; Action = 'SystemInfo'; Icon = '%SystemRoot%\System32\imageres.dll,-27' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.RestartExplorer'; Label = 'Restart Explorer'; Action = 'RestartExplorer'; Icon = '%SystemRoot%\explorer.exe' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.SoundManager'; Label = 'Sound Manager (Classic)'; Action = 'SoundManager'; Icon = '%SystemRoot%\System32\mmsys.cpl' },
    [pscustomobject]@{ Id = 'ZLAG.Toolbox.VolumeMixer'; Label = 'Volume Mixer (Classic)'; Action = 'VolumeMixer'; Icon = '%SystemRoot%\System32\sndvol.exe' }
)
foreach ($entry in $toolEntries) {
    New-ZLagToolCommand -Id $entry.Id -Label $entry.Label -Action $entry.Action -Icon $entry.Icon
}

# ------------------------------------------------------------------------------
# 4. Add one first-position "Z LAG TOOLBOX" submenu to desktop/folder backgrounds.
# ------------------------------------------------------------------------------
Write-ZLagLog 'Creating the first-position Z LAG TOOLBOX context submenu...'
$subCommands = ($toolEntries | ForEach-Object { $_.Id }) -join ';'
$menuKeyName = 'ZLAG.Toolbox'
$backgroundShellRoots = @(
    'HKLM:\SOFTWARE\Classes\DesktopBackground\Shell',
    'HKLM:\SOFTWARE\Classes\Directory\Background\shell'
)

# Delete every key name used by previous builds, including the internal-looking
# 00_ZLAG.Tools / 00_ZLAG.TOOLBOX names reported by users.
$oldMenuNames = @(
    'ZLAG.Tools', '00_ZLAG.Tools', 'ZLAG.Toolbox', 'ZLAG.TOOLBOX',
    '00_ZLAG.Toolbox', '00_ZLAG.TOOLBOX', 'Z LAG', 'Z LAG TOOLBOX'
)
foreach ($shellRoot in $backgroundShellRoots) {
    foreach ($oldName in $oldMenuNames) {
        Remove-Item -LiteralPath (Join-Path $shellRoot $oldName) -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Microsoft's SubCommands contract requires an unset parent default. MUIVerb
# supplies the visible label; a non-empty default can make Explorer treat this
# as a command instead of opening the cascading menu.
foreach ($shellRoot in $backgroundShellRoots) {
    $menuRoot = Join-Path $shellRoot $menuKeyName
    Remove-ZLagRegistryDefault -Path $menuRoot
    Set-ZLagRegistryValue -Path $menuRoot -Name 'MUIVerb' -Value 'Z LAG TOOLBOX' -Type String
    Set-ZLagRegistryValue -Path $menuRoot -Name 'Icon' -Value '%SystemRoot%\System32\taskmgr.exe' -Type ExpandString
    Set-ZLagRegistryValue -Path $menuRoot -Name 'Position' -Value 'Top' -Type String
    Set-ZLagRegistryValue -Path $menuRoot -Name 'SubCommands' -Value $subCommands -Type String
}

function Assert-ZLagMenuRegistration {
    param(
        [Parameter(Mandatory = $true)][string]$ShellRoot,
        [Parameter(Mandatory = $true)][string]$MenuKey,
        [Parameter(Mandatory = $true)][string]$ExpectedSubCommands,
        [Parameter(Mandatory = $true)][object[]]$Entries
    )

    $menuRoot = Join-Path $ShellRoot $MenuKey
    if (-not (Test-Path -LiteralPath $menuRoot)) { throw 'missing menu key: ' + $menuRoot }
    $properties = Get-ItemProperty -LiteralPath $menuRoot -ErrorAction Stop
    if ($properties.MUIVerb -ne 'Z LAG TOOLBOX') { throw 'wrong menu label: ' + $menuRoot }
    if ($properties.SubCommands -ne $ExpectedSubCommands) { throw 'wrong SubCommands value: ' + $menuRoot }
    $default = Get-ZLagRegistryDefault -Path $menuRoot
    if ($null -ne $default -and [string]$default -ne '') { throw 'parent default must be unset: ' + $menuRoot }

    foreach ($entry in $Entries) {
        $entryRoot = Join-Path $commandStore $entry.Id
        if (-not (Test-Path -LiteralPath $entryRoot)) { throw 'missing command verb: ' + $entry.Id }
        $entryProperties = Get-ItemProperty -LiteralPath $entryRoot -ErrorAction Stop
        if ($entryProperties.MUIVerb -ne $entry.Label) { throw 'wrong command label: ' + $entry.Id }
        if ([string](Get-ZLagRegistryDefault -Path $entryRoot) -ne $entry.Label) { throw 'wrong default label: ' + $entry.Id }
        $commandRoot = Join-Path $entryRoot 'command'
        $command = [string](Get-ZLagRegistryDefault -Path $commandRoot)
        if ($command -notlike '*zlag_context_tools.ps1*') { throw 'command does not target the installed action script: ' + $entry.Id }
        if ($command -notmatch ([regex]::Escape('-Action ' + $entry.Action + '$'))) { throw 'wrong command action: ' + $entry.Id }
    }
}

$marker = 'HKLM:\SOFTWARE\Z-LAG-OS'
try {
    foreach ($shellRoot in $backgroundShellRoots) {
        Assert-ZLagMenuRegistration -ShellRoot $shellRoot -MenuKey $menuKeyName -ExpectedSubCommands $subCommands -Entries $toolEntries
    }
    if (-not (Test-Path -LiteralPath $toolDestination -PathType Leaf)) { throw 'installed action script is missing: ' + $toolDestination }
} catch {
    Write-ZLagLog ('ERROR: menu registration verification failed: ' + $_.Exception.Message)
    Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenu' -Value 0 -Type DWord
    Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenuStatus' -Value 'FAILED' -Type String
    exit 1
}

Set-ZLagRegistryValue -Path $marker -Name 'ClassicSoundManager' -Value 1 -Type DWord
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenu' -Value 1 -Type DWord
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenuStatus' -Value 'OK' -Type String
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenuDate' -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Type String

Write-ZLagLog 'Z LAG TOOLBOX context menu registered and verified on desktop and folder backgrounds.'
exit 0
