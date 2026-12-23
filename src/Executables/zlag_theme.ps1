# ==============================================================================
# Z-LAG OS - Neon blue/purple theme (built-in Windows settings only), plus the
# two optional third-party effects the user can tick in the installer.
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
# The optional blur effects need Windows transparency; otherwise it stays off.
if ($fxTaskbar -or $fxExplorer) { Set-ThemeValue $personalize 'EnableTransparency' 1 }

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

# ---------------- 4. Optional third-party effects (pinned downloads) ----------
$fxRoot = Join-Path $env:ProgramFiles 'Z LAG\Effects'
$blurDir = Join-Path $fxRoot 'ExplorerBlurMica'
$barDir = Join-Path $env:LOCALAPPDATA 'Z-LAG\TranslucentTB'
$dockDir = Join-Path $fxRoot 'TaskbarX'
$barLink = Join-Path ([Environment]::GetFolderPath('Startup')) 'Z LAG Taskbar.lnk'

# Uses the copy packaged inside the playbook; a build without it downloads the
# same release and accepts it only if the SHA-256 matches.
function Install-ZLagEffect {
    param([string]$Name, [string]$Url, [string]$Sha256, [string]$Destination)
    $zip = Join-Path $env:TEMP ('zlag-fx-' + [guid]::NewGuid().ToString('N') + '.zip')
    try {
        New-Item -ItemType Directory -Path $Destination -Force | Out-Null
        $bundled = Join-Path $PSScriptRoot "Z_LAG_Effects\$Name"
        if (Test-Path -LiteralPath $bundled) {
            Copy-Item -Path (Join-Path $bundled '*') -Destination $Destination -Recurse -Force -ErrorAction Stop
        } else {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            (New-Object Net.WebClient).DownloadFile($Url, $zip)
            if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $Sha256) { throw 'SHA-256 mismatch' }
            Expand-Archive -LiteralPath $zip -DestinationPath $Destination -Force
        }
        return $true
    } catch {
        Write-Output ('[Z-LAG] Skipped optional effect: ' + $_.Exception.Message)
        return $false
    } finally {
        Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    }
}

# TranslucentTB needs Microsoft's Visual C++ runtime, which a fresh PC may lack.
# The installer does nothing if the same or a newer version is already there.
function Install-ZLagVcRuntime {
    $setup = Join-Path $env:TEMP 'zlag-vc_redist.x64.exe'
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        (New-Object Net.WebClient).DownloadFile('https://aka.ms/vs/17/release/vc_redist.x64.exe', $setup)
        $signature = Get-AuthenticodeSignature -LiteralPath $setup
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
            throw 'the download is not signed by Microsoft'
        }
        Start-Process -FilePath $setup -ArgumentList '/install', '/quiet', '/norestart' -Wait
    } catch {
        Write-Output ('[Z-LAG] Visual C++ runtime not installed: ' + $_.Exception.Message)
    } finally {
        Remove-Item -LiteralPath $setup -Force -ErrorAction SilentlyContinue
    }
}

function New-ZLagStartupLink {
    param([string]$Target, [string]$Arguments)
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($barLink)
    $link.TargetPath = $Target
    $link.Arguments = $Arguments
    $link.WorkingDirectory = Split-Path -Parent $Target
    $link.Save()
}

# Start clean, so unticking an effect on a reinstall removes it.
$oldDll = Get-ChildItem -LiteralPath $blurDir -Recurse -Filter 'ExplorerBlurMica.dll' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($oldDll) {
    Start-Process regsvr32.exe -ArgumentList '/s', '/u', ('"' + $oldDll.FullName + '"') -Wait
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}
Stop-Process -Name TranslucentTB, TaskbarX -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $barLink -Force -ErrorAction SilentlyContinue
Remove-ItemProperty -LiteralPath $ZLagKey -Name 'FxTaskbarInstalled' -ErrorAction SilentlyContinue
foreach ($dir in @($blurDir, $barDir, $dockDir)) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

$is64 = $env:PROCESSOR_ARCHITECTURE -eq 'AMD64'
$isWin11 = [Environment]::OSVersion.Version.Build -ge 22000

if ($fxExplorer -and $is64) {
    if (Install-ZLagEffect 'ExplorerBlurMica' 'https://github.com/Maplespe/ExplorerBlurMica/releases/download/2.1.0/Release_x64.zip' '71f678c2356a11a18f9b1e3935d64e035c4f3db71ecf76ff3d27878694f358d5' $blurDir) {
        $dll = Get-ChildItem -LiteralPath $blurDir -Recurse -Filter 'ExplorerBlurMica.dll' | Select-Object -First 1
        if ($dll) {
            # Windows 10 gets plain blur: acrylic there makes window dragging lag.
            $effect = if ($isWin11) { 'effect=1' } else { 'effect=0' }
            $config = @('[config]', $effect, 'clearAddress=true', 'clearBarBg=true', 'clearWinUIBg=true', 'showLine=true',
                        '[light]', 'r=220', 'g=215', 'b=255', 'a=160', '[dark]', 'r=20', 'g=10', 'b=60', 'a=140')
            Set-Content -LiteralPath (Join-Path $dll.DirectoryName 'config.ini') -Value $config -Encoding Ascii
            Start-Process regsvr32.exe -ArgumentList '/s', ('"' + $dll.FullName + '"') -Wait
        }
    }
}

# Taskbar: Windows 11 (centred natively) uses TranslucentTB for transparency;
# Windows 10 uses TaskbarX for transparency and dock-style centred icons.
$barTarget = $null
$barArguments = ''
if ($fxTaskbar -and $isWin11 -and $is64) {
    if (Install-ZLagEffect 'TranslucentTB' 'https://github.com/TranslucentTB/TranslucentTB/releases/download/2026.4/TranslucentTB-portable-x64.zip' '7c0007cc1a1a1f6a3124fee3551fc3653a301d3162aeba78ed9ecf4cdd16aea3' $barDir) {
        $exe = Get-ChildItem -LiteralPath $barDir -Recurse -Filter 'TranslucentTB.exe' | Select-Object -First 1
        if ($exe) {
            $settings = @{
                desktop_appearance          = @{ accent = 'clear'; color = '#14083C40'; show_peek = $true; show_line = $false }
                visible_window_appearance   = @{ enabled = $false }
                maximized_window_appearance = @{ enabled = $true; accent = 'opaque'; color = '#0A0520FF'; show_peek = $true; show_line = $true }
            }
            Set-Content -LiteralPath (Join-Path $exe.DirectoryName 'settings.json') -Value ($settings | ConvertTo-Json -Depth 4) -Encoding Ascii
            Install-ZLagVcRuntime
            $barTarget = $exe.FullName
        }
    }
} elseif ($fxTaskbar -and -not $isWin11 -and $is64) {
    if (Install-ZLagEffect 'TaskbarX' 'https://github.com/ChrisAnd1998/TaskbarX/releases/download/1.7.8.0/TaskbarX_1.7.8.0_x64.zip' 'ab192d20ed1ff6a88fef856b1a0dcf997e5022437c09a686c28356b43dc5a3e2' $dockDir) {
        $exe = Get-ChildItem -LiteralPath $dockDir -Recurse -Filter 'TaskbarX.exe' | Select-Object -First 1
        if ($exe) {
            # Transparent taskbar, smoothly centred icons, idle while a game is full screen.
            $barArguments = '-tbs=1 -as=cubiceaseinout -asp=300 -cfsa=1'
            $barTarget = $exe.FullName
        }
    }
}
if ($barTarget) {
    New-ZLagStartupLink $barTarget $barArguments
    if (-not $isWin11 -or (Test-Path (Join-Path $env:SystemRoot 'System32\msvcp140.dll'))) {
        Set-ThemeValue $ZLagKey 'FxTaskbarInstalled' 1
    }
}

# A Start menu entry to undo the optional effects at any time.
$undoLink = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Remove Z LAG effects.lnk'
Remove-Item -LiteralPath $undoLink -Force -ErrorAction SilentlyContinue
if ($fxTaskbar -or $fxExplorer) {
    New-Item -ItemType Directory -Path $fxRoot -Force | Out-Null
    $undo = Join-Path $fxRoot 'Remove Z LAG effects.cmd'
    Set-Content -LiteralPath $undo -Encoding Ascii -Value @(
        '@echo off',
        'net session >nul 2>&1 || (powershell -NoProfile -Command "Start-Process -Verb RunAs -FilePath ''%~f0''" & exit /b)',
        'for /r "%~dp0ExplorerBlurMica" %%F in (ExplorerBlurMica.dll) do if exist "%%F" regsvr32 /s /u "%%F"',
        'taskkill /f /im TranslucentTB.exe >nul 2>&1',
        'for /r "%~dp0TaskbarX" %%F in (TaskbarX.exe) do if exist "%%F" start "" /wait "%%F" -stop',
        'taskkill /f /im TaskbarX.exe >nul 2>&1',
        'rmdir /s /q "%~dp0TaskbarX" >nul 2>&1',
        ('del /f /q "' + $barLink + '" >nul 2>&1'),
        ('rmdir /s /q "' + $barDir + '" >nul 2>&1'),
        'taskkill /f /im explorer.exe >nul 2>&1',
        'start explorer.exe',
        'echo Z LAG effects removed.',
        'pause')
    $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($undoLink)
    $shortcut.TargetPath = $undo
    $shortcut.Save()
}
exit 0
