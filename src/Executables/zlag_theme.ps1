# ==============================================================================
# Z-LAG OS - Neon blue/purple theme, plus our own Z LAG Dock (install_dock.ps1) for
# the two effects the user can tick in the installer.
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

# ---------------- 1. Accent colour (#5A3CFF) ----------------
$dwm = 'HKCU:\Software\Microsoft\Windows\DWM'
Set-ThemeValue $dwm 'AccentColor' 0xFFFF3C5A            # ABGR
Set-ThemeValue $dwm 'AccentColorInactive' 0xFF40141E    # ABGR, deep navy
Set-ThemeValue $dwm 'ColorizationColor' 0xC45A3CFF      # ARGB
Set-ThemeValue $dwm 'ColorPrevalence' 1                 # accent on title bars and borders
$accent = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'
[byte[]]$palette = @(
    0xB8,0xA6,0xFF,0, 0x9A,0x80,0xFF,0, 0x7D,0x5C,0xFF,0, 0x5A,0x3C,0xFF,0,
    0x4A,0x2F,0xE0,0, 0x3A,0x23,0xB8,0, 0x28,0x18,0x85,0, 0x00,0xB7,0xFF,0)
Set-ThemeValue $accent 'AccentPalette' $palette 'Binary'
Set-ThemeValue $accent 'AccentColorMenu' 0xFFFF3C5A
Set-ThemeValue $accent 'StartColorMenu' 0xFFE02F4A
$personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
Set-ThemeValue $personalize 'ColorPrevalence' 1         # accent on Start and taskbar
Set-ThemeValue 'HKCU:\Control Panel\Desktop' 'AutoColorization' 0

# ---------------- 2. Sounds, drive icon, logo ----------------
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

# ---------------- 3. One-click theme in Settings > Personalization > Themes ----
$cursors = '%SystemRoot%\Cursors\ElegantDark'
$theme = @"
[Theme]
DisplayName=Z LAG Neon

[Control Panel\Desktop]
Wallpaper=%SystemRoot%\Web\Wallpaper\Z-LAG_WALLPAPER\Z-LAG_Desktop.jpg
WallpaperStyle=10
TileWallpaper=0

[Control Panel\Cursors]
Arrow=$cursors\pointer.cur
Help=$cursors\help.cur
AppStarting=$cursors\work.ani
Wait=$cursors\busy.ani
Crosshair=$cursors\cross.cur
IBeam=$cursors\text.cur
NWPen=$cursors\handwriting.cur
No=$cursors\unavailiable.cur
SizeNS=$cursors\vert.cur
SizeWE=$cursors\horz.cur
SizeNWSE=$cursors\dgn1.cur
SizeNESW=$cursors\dgn2.cur
SizeAll=$cursors\move.cur
UpArrow=$cursors\alternate.cur
Hand=$cursors\link.cur

[VisualStyles]
Path=%SystemRoot%\resources\themes\Aero\Aero.msstyles
ColorStyle=NormalColor
Size=NormalSize
AutoColorization=0
ColorizationColor=0XC45A3CFF
SystemMode=Dark
AppMode=Dark

[MasterThemeSelector]
MTSM=DABJDKT
"@
Set-Content -LiteralPath (Join-Path $env:SystemRoot 'Resources\Themes\ZLAG-Neon.theme') -Value $theme -Encoding Unicode

# ---------------- 4. Z LAG Dock (its own repository) ----------------
# Also installs the neon folder icons of the File Explorer look.
& (Join-Path $PSScriptRoot 'install_dock.ps1')
exit 0
