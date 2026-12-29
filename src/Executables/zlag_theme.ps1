# ==============================================================================
# Z-LAG OS - dark black appearance and Z LAG icons, plus the mandatory Z LAG Dock (install_dock.ps1).
# The Dock and File Explorer appearance are compulsory; there are no tick options for them.
# Runs as the signed-in user, elevated, after all other tweaks.
# ==============================================================================
$ErrorActionPreference = 'Continue'
. (Join-Path $PSScriptRoot 'zlag_choices.ps1')

function Set-ThemeValue {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction SilentlyContinue | Out-Null
}

$assets = Join-Path $PSScriptRoot 'Z_LAG_Theme'

# ---------------- 1. Dark black accent ----------------
$dwm = 'HKCU:\Software\Microsoft\Windows\DWM'
Set-ThemeValue $dwm 'AccentColor' 0xFF202020            # ABGR: neutral dark grey
Set-ThemeValue $dwm 'AccentColorInactive' 0xFF101010    # ABGR: near black
Set-ThemeValue $dwm 'ColorizationColor' 0xC4202020      # ARGB
Set-ThemeValue $dwm 'ColorPrevalence' 0                 # do not force coloured chrome
$accent = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'
[byte[]]$palette = @(
    0xB0,0xB0,0xB0,0, 0x98,0x98,0x98,0, 0x80,0x80,0x80,0, 0x68,0x68,0x68,0,
    0x50,0x50,0x50,0, 0x38,0x38,0x38,0, 0x20,0x20,0x20,0, 0x10,0x10,0x10,0)
Set-ThemeValue $accent 'AccentPalette' $palette 'Binary'
Set-ThemeValue $accent 'AccentColorMenu' 0xFF202020
Set-ThemeValue $accent 'StartColorMenu' 0xFF181818
$personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
Set-ThemeValue $personalize 'ColorPrevalence' 0         # dark Start and taskbar
Set-ThemeValue $personalize 'AppsUseLightTheme' 0
Set-ThemeValue $personalize 'SystemUsesLightTheme' 0
Set-ThemeValue 'HKCU:\Control Panel\Desktop' 'AutoColorization' 0

# The previous release used dark mode and the Z LAG wallpaper, not a Neon .theme.
# Remove the old file so an upgraded installation cannot keep selecting it.
Remove-Item -LiteralPath (Join-Path $env:SystemRoot 'Resources\Themes\ZLAG-Neon.theme') -Force -ErrorAction SilentlyContinue

# ---------------- 2. Sounds, folder and drive icons, logo ----------------
$media = Join-Path $env:SystemRoot 'Media\Z-LAG'
New-Item -ItemType Directory -Path $media -Force | Out-Null
Copy-Item -Path (Join-Path $assets '*') -Destination $media -Force
$events = @{ 'Notification.Default' = 'notify.wav'; 'DeviceConnect' = 'connect.wav'; 'DeviceDisconnect' = 'disconnect.wav' }
foreach ($event in $events.Keys) {
    Set-ThemeValue "HKCU:\AppEvents\Schemes\Apps\.Default\$event\.Current" '(default)' (Join-Path $media $events[$event]) 'String'
}
$letter = $env:SystemDrive.TrimEnd(':')
Set-ThemeValue "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\DriveIcons\$letter\DefaultIcon" '(default)' (Join-Path $media 'drive.ico') 'String'
# Shown by Windows 10 in System information; Windows 11 Settings does not show it.
Set-ThemeValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation' 'Logo' (Join-Path $media 'logo.bmp') 'String'

# ---------------- 3. Mandatory Z LAG File Explorer appearance ----------------
# Apply the icons before downloading the Dock so a network failure cannot skip
# this compulsory feature. This changes folder icons only, not taskbar behaviour.
$shellIcons = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Shell Icons'
foreach ($index in '3', '4') {   # closed and open folder
    Set-ThemeValue $shellIcons $index (Join-Path $media 'folder.ico') 'String'
}

# ---------------- 4. Mandatory Z LAG Dock (its own repository) ----------------
& (Join-Path $PSScriptRoot 'install_dock.ps1')
$dockStatus = (Get-ItemProperty -LiteralPath $ZLagKey -Name 'DockInstallStatus' -ErrorAction SilentlyContinue).DockInstallStatus
if ($dockStatus -ne 'OK') { exit 1 }
exit 0
