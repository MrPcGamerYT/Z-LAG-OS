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

    # Use the registry API directly: provider error suppression could otherwise
    # leave a success marker behind after a failed menu write.
    $kind = [Microsoft.Win32.RegistryValueKind]$Type
    $expected = $Value
    if ($Name -eq '' -and $Type -ne 'DWord') {
        $expected = [Environment]::ExpandEnvironmentVariables([string]$Value)
    }
    if ($Type -eq 'DWord') { $expected = [int]$Value }

    $key = $null
    try {
        if (-not $Path.StartsWith('HKLM:\', [System.StringComparison]::OrdinalIgnoreCase)) {
            throw 'Only HKLM registry paths are supported: ' + $Path
        }
        $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($Path.Substring(6))
        if ($null -eq $key) { throw 'CreateSubKey returned null' }
        $key.SetValue($Name, $expected, $kind)
        $actualKind = $key.GetValueKind($Name)
        if ($actualKind -ne $kind) { throw 'registry type read-back was ' + $actualKind }
        $actual = $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($Type -eq 'DWord') {
            if ([int]$actual -ne [int]$expected) { throw 'registry value read-back did not match' }
        } elseif ([string]$actual -cne [string]$expected) {
            throw 'registry value read-back did not match'
        }
    } catch {
        throw 'Could not write ' + $Path + ' value ' + $Name + ': ' + $_.Exception.Message
    } finally {
        if ($null -ne $key) { $key.Close() }
    }
}

function Get-ZLagRegistryDefault {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not $Path.StartsWith('HKLM:\', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Only HKLM registry paths are supported: ' + $Path
    }
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path.Substring(6), $false)
    if ($null -eq $key) { throw 'Registry key could not be opened: ' + $Path }
    try { $value = $key.GetValue('') } finally { $key.Close() }
    return $value
}

function Remove-ZLagRegistryDefault {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    if (-not $Path.StartsWith('HKLM:\', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Only HKLM registry paths are supported: ' + $Path
    }
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path.Substring(6), $true)
    if ($null -eq $key) { throw 'Registry key could not be opened for writing: ' + $Path }
    try {
        $key.DeleteValue('', $false)
        if ($key.GetValueNames() -contains '') { throw 'default value still exists' }
    } finally { $key.Close() }
}

function Remove-ZLagRegistryKey {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        if (Test-Path -LiteralPath $Path) { throw 'Registry key still exists: ' + $Path }
    }
}

# Clear any success marker from an earlier run before doing any work.
$marker = 'HKLM:\SOFTWARE\Z-LAG-OS'
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenu' -Value 0 -Type DWord
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenuStatus' -Value 'RUNNING' -Type String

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
Remove-ZLagRegistryKey -Path 'HKLM:\SOFTWARE\Classes\DesktopBackground\Shell\ZLAG.ClassicSound'
Remove-ZLagRegistryKey -Path 'HKLM:\SOFTWARE\Classes\Directory\Background\shell\ZLAG.ClassicSound'
foreach ($id in $legacyCommandIds) {
    Remove-ZLagRegistryKey -Path (Join-Path $commandStore $id)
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
    Remove-ZLagRegistryKey -Path $entryRoot
    # The key name is the verb; MUIVerb/default provide the user-facing label.
    # Keep the verb space-free for Shell versions that parse SubCommands strictly.
    Set-ZLagRegistryValue -Path $entryRoot -Name '' -Value $Label -Type String
    Set-ZLagRegistryValue -Path $entryRoot -Name 'MUIVerb' -Value $Label -Type String
    Set-ZLagRegistryValue -Path $entryRoot -Name 'Icon' -Value $Icon -Type ExpandString
    # These verbs are used only from background menus (zero selected items).
    # Explicit selection metadata prevents Explorer from filtering the cascade.
    Set-ZLagRegistryValue -Path $entryRoot -Name 'MultiSelectModel' -Value 'Player' -Type String
    Set-ZLagRegistryValue -Path $entryRoot -Name 'ImpliedSelectionModel' -Value 1 -Type DWord
    # Command arguments containing spaces must be quoted as well as the file path.
    $command = '"' + $powerShell + '" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "' + $toolDestination + '" -Action "' + $Action + '"'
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
# Directory\Background covers both the desktop and folder backgrounds. Adding
# DesktopBackground as a second parent makes Explorer show the toolbox twice.
$backgroundShellRoots = @(
    'HKLM:\SOFTWARE\Classes\Directory\Background\shell'
)
$legacyDesktopShellRoot = 'HKLM:\SOFTWARE\Classes\DesktopBackground\Shell'
$cleanupShellRoots = @($legacyDesktopShellRoot) + $backgroundShellRoots

# Delete every key name used by previous builds, including the internal-looking
# 00_ZLAG.Tools / 00_ZLAG.TOOLBOX names reported by users.
$oldMenuNames = @(
    'ZLAG.Tools', '00_ZLAG.Tools', 'ZLAG.Toolbox', 'ZLAG.TOOLBOX',
    '00_ZLAG.Toolbox', '00_ZLAG.TOOLBOX', 'Z LAG', 'Z LAG TOOLBOX'
)
foreach ($shellRoot in $cleanupShellRoots) {
    foreach ($oldName in $oldMenuNames) {
        Remove-ZLagRegistryKey -Path (Join-Path $shellRoot $oldName)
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
    Set-ZLagRegistryValue -Path $menuRoot -Name 'MultiSelectModel' -Value 'Player' -Type String
    Set-ZLagRegistryValue -Path $menuRoot -Name 'ImpliedSelectionModel' -Value 1 -Type DWord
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
    if ($properties.MultiSelectModel -ne 'Player') { throw 'wrong parent selection model: ' + $menuRoot }
    if ([int]$properties.ImpliedSelectionModel -ne 1) { throw 'parent is not marked for background menus: ' + $menuRoot }
    if (-not $menuRoot.StartsWith('HKLM:\', [System.StringComparison]::OrdinalIgnoreCase)) {
        throw 'Only HKLM registry paths are supported: ' + $menuRoot
    }
    $menuRegistryKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($menuRoot.Substring(6), $false)
    if ($null -eq $menuRegistryKey) { throw 'Registry key could not be opened: ' + $menuRoot }
    try {
        if ($menuRegistryKey.GetValueNames() -contains '') { throw 'parent default must be unset: ' + $menuRoot }
    } finally { $menuRegistryKey.Close() }

    foreach ($entry in $Entries) {
        $entryRoot = Join-Path $commandStore $entry.Id
        if (-not (Test-Path -LiteralPath $entryRoot)) { throw 'missing command verb: ' + $entry.Id }
        $entryProperties = Get-ItemProperty -LiteralPath $entryRoot -ErrorAction Stop
        if ($entryProperties.MUIVerb -ne $entry.Label) { throw 'wrong command label: ' + $entry.Id }
        if ([string](Get-ZLagRegistryDefault -Path $entryRoot) -ne $entry.Label) { throw 'wrong default label: ' + $entry.Id }
        if ($entryProperties.MultiSelectModel -ne 'Player') { throw 'wrong command selection model: ' + $entry.Id }
        if ([int]$entryProperties.ImpliedSelectionModel -ne 1) { throw 'command is not marked for background menus: ' + $entry.Id }
        $commandRoot = Join-Path $entryRoot 'command'
        $command = [string](Get-ZLagRegistryDefault -Path $commandRoot)
        $expectedCommand = '"' + $powerShell + '" -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "' + $toolDestination + '" -Action "' + $entry.Action + '"'
        if ($command -cne $expectedCommand) { throw 'wrong command line for ' + $entry.Id + ': ' + $command }
    }
}

try {
    foreach ($shellRoot in $backgroundShellRoots) {
        Assert-ZLagMenuRegistration -ShellRoot $shellRoot -MenuKey $menuKeyName -ExpectedSubCommands $subCommands -Entries $toolEntries
        foreach ($id in $legacyCommandIds) {
            if (Test-Path -LiteralPath (Join-Path $commandStore $id)) { throw 'stale command verb remains: ' + $id }
        }
        foreach ($oldName in $oldMenuNames) {
            if ($oldName -ne $menuKeyName -and (Test-Path -LiteralPath (Join-Path $shellRoot $oldName))) {
                throw 'stale menu key remains: ' + $oldName
            }
        }
    }
    if (Test-Path -LiteralPath (Join-Path $legacyDesktopShellRoot $menuKeyName)) {
        throw 'legacy desktop-only parent remains: ' + $legacyDesktopShellRoot
    }
    if (-not (Test-Path -LiteralPath $toolDestination -PathType Leaf)) { throw 'installed action script is missing: ' + $toolDestination }
    Add-Type -Namespace ZLag -Name ContextMenuNative -MemberDefinition @'
        [System.Runtime.InteropServices.DllImport("shell32.dll")]
        public static extern void SHChangeNotify(uint eventId, uint flags, System.IntPtr item1, System.IntPtr item2);
'@
    # SHCNE_ASSOCCHANGED: ask Explorer to invalidate its Shell registry cache.
    [ZLag.ContextMenuNative]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
} catch {
    Write-ZLagLog ('ERROR: menu registration verification failed: ' + $_.Exception.Message + ' STACK: ' + $_.ScriptStackTrace)
    Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenu' -Value 0 -Type DWord
    Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenuStatus' -Value 'FAILED' -Type String
    exit 1
}

Set-ZLagRegistryValue -Path $marker -Name 'ClassicSoundManager' -Value 1 -Type DWord
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenu' -Value 1 -Type DWord
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenuStatus' -Value 'OK' -Type String
Set-ZLagRegistryValue -Path $marker -Name 'ZLagContextMenuDate' -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Type String

Write-ZLagLog 'Z LAG TOOLBOX context menu registered and verified on desktop and folder backgrounds.'
