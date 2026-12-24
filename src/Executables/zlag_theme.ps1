# ==============================================================================
# Z-LAG OS - Neon blue/purple theme, plus our own Z LAG Dock (zlag_dock.cs) for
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
$fxTaskbar = Test-ZLagChoice 'FxTaskbar'
$fxExplorer = Test-ZLagChoice 'FxExplorer'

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

# Neon folder icons are part of the File Explorer look.
$shellIcons = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Shell Icons'
foreach ($index in '3', '4') {   # closed and open folder
    if ($fxExplorer) { Set-ThemeValue $shellIcons $index (Join-Path $media 'folder.ico') 'String' }
    else { Remove-ItemProperty -LiteralPath $shellIcons -Name $index -Force -ErrorAction SilentlyContinue }
}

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

# ---------------- 4. Z LAG Dock (our own tool) ----------------
$toolDir = Join-Path $env:ProgramFiles 'Z LAG\Dock'
$tool = Join-Path $toolDir 'ZLagDock.exe'
$startMenu = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$toolLink = Join-Path $startMenu 'Z LAG Dock.lnk'
$undoLink = Join-Path $startMenu 'Remove Z LAG Dock.lnk'
$taskName = 'Z-LAG Dock'
$appKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ZLagDock'   # older builds
# Built into Control Panel, not listed as an app.
$panelId = '{6F0B7C2E-3A44-4E0B-9C7D-5A1C0E8B2F31}'
$panelClass = "HKLM:\SOFTWARE\Classes\CLSID\$panelId"
$panelItem = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\ControlPanel\NameSpace\$panelId"

# Start clean, so unticking an effect on a reinstall removes it.
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath $tool) {
    Start-Process -FilePath $tool -ArgumentList '--stop' -Wait
    Start-Sleep -Seconds 2
    Stop-Process -Name ZLagDock -Force -ErrorAction SilentlyContinue
    Start-Process -FilePath $tool -ArgumentList '--restore' -Wait
    & (Join-Path $PSScriptRoot 'dock_policy.ps1') -Remove
}
Remove-Item -LiteralPath $toolLink, $undoLink -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $toolDir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $appKey, $panelClass, $panelItem -Recurse -Force -ErrorAction SilentlyContinue
Remove-ItemProperty -LiteralPath $ZLagKey -Name 'FxInstalled' -ErrorAction SilentlyContinue

$toolArguments = @()
if ($fxTaskbar) { $toolArguments += '--dock' }
if ($fxExplorer) { $toolArguments += '--glass' }

if ($toolArguments) {
    try {
        New-Item -ItemType Directory -Path $toolDir -Force | Out-Null
        & (Join-Path $PSScriptRoot 'build_dock.ps1') -Output $tool
        Copy-Item -LiteralPath (Join-Path $assets 'zlogo.png') -Destination $toolDir -Force
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'dock_policy.ps1') -Destination $toolDir -Force

        # Part of Windows from the user's point of view: it starts at every
        # sign-in for every user, without elevation and with no time limit.
        $action = New-ScheduledTaskAction -Execute $tool -Argument ($toolArguments -join ' ')
        $trigger = New-ScheduledTaskTrigger -AtLogOn
        $principal = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -Priority 4
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal `
            -Settings $settings -Force -ErrorAction Stop | Out-Null

        $undo = Join-Path $toolDir 'Remove Z LAG Dock.cmd'
        Set-Content -LiteralPath $undo -Encoding Ascii -Value @(
            '@echo off',
            'net session >nul 2>&1 || (powershell -NoProfile -Command "Start-Process -Verb RunAs -FilePath ''%~f0''" & exit /b)',
            ('schtasks /delete /tn "' + $taskName + '" /f >nul 2>&1'),
            '"%~dp0ZLagDock.exe" --stop',
            'timeout /t 2 /nobreak >nul',
            'taskkill /f /im ZLagDock.exe >nul 2>&1',
            '"%~dp0ZLagDock.exe" --restore',
            "reg delete `"$($shellIcons -replace '^HKLM:', 'HKLM')`" /v 3 /f >nul 2>&1",
            "reg delete `"$($shellIcons -replace '^HKLM:', 'HKLM')`" /v 4 /f >nul 2>&1",
            ('reg delete "' + ($panelClass -replace '^HKLM:', 'HKLM') + '" /f >nul 2>&1'),
            ('reg delete "' + ($panelItem -replace '^HKLM:', 'HKLM') + '" /f >nul 2>&1'),
            'powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0dock_policy.ps1" -Remove',
            'echo Z LAG Dock removed. The Windows taskbar is back.',
            'timeout /t 3 >nul 2>&1',
            'cd /d "%SystemRoot%"',
            'start "" /min cmd /c "ping -n 3 127.0.0.1 >nul & rd /s /q "%~dp0.""')

        Set-ThemeValue $panelClass '(default)' 'Z LAG Dock' 'String'
        Set-ThemeValue $panelClass 'InfoTip' 'Taskbar, Start menu, notifications and File Explorer look' 'String'
        Set-ThemeValue $panelClass 'System.ControlPanel.Category' '1' 'String'   # Appearance and Personalization
        Set-ThemeValue "$panelClass\DefaultIcon" '(default)' "$tool,0" 'String'
        Set-ThemeValue "$panelClass\Shell\Open\Command" '(default)' ('"' + $tool + '" --settings') 'String'
        Set-ThemeValue $panelItem '(default)' 'Z LAG Dock' 'String'
        Set-ThemeValue $ZLagKey 'FxInstalled' 1
        if ($fxTaskbar) { & (Join-Path $PSScriptRoot 'dock_policy.ps1') }

        Start-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue   # no sign-out needed
    } catch {
        Write-Output ('[Z-LAG] Z LAG Dock was not installed: ' + $_.Exception.Message)
    }
}
exit 0
