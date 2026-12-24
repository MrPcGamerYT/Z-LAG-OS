# CI only: apply the Z LAG look on a throwaway GitHub runner and screenshot it.
# Never run this on your own PC.
$ErrorActionPreference = 'Continue'
# ZLAG_VM: results folder inside a test virtual machine where the playbook is already installed.
$installed = [bool]$env:ZLAG_VM
if ($env:GITHUB_ACTIONS -ne 'true' -and -not $installed) { throw 'This test only runs on a GitHub Actions runner or test VM' }
$root = Split-Path -Parent $PSScriptRoot
$exec = Join-Path $root 'src/Executables'
$out = if ($installed) { $env:ZLAG_VM } else { Join-Path $root 'visual-output' }
New-Item -ItemType Directory -Path $out -Force | Out-Null

function Save-Screen {
    param([string]$Name)
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bitmap = New-Object Drawing.Bitmap $bounds.Width, $bounds.Height
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $graphics.CopyFromScreen($bounds.Location, [Drawing.Point]::Empty, $bounds.Size)
    $codec = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
    $quality = New-Object Drawing.Imaging.EncoderParameters 1
    $quality.Param[0] = New-Object Drawing.Imaging.EncoderParameter ([Drawing.Imaging.Encoder]::Quality), ([long]70)
    $path = Join-Path $out "$Name.jpg"
    $bitmap.Save($path, $codec, $quality)
    $graphics.Dispose(); $bitmap.Dispose()
    if ($installed) { return }
    # Check-run output is readable through the API, so the image travels in pieces.
    $text = [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
    $size = 60000
    $headers = @{ Authorization = "Bearer $env:GH_TOKEN"; Accept = 'application/vnd.github+json' }
    for ($i = 0; $i * $size -lt $text.Length; $i++) {
        $piece = $text.Substring($i * $size, [Math]::Min($size, $text.Length - $i * $size))
        $body = @{ name = "shot|$env:RUNNER_LABEL|$Name|$i"; head_sha = $env:GITHUB_SHA; status = 'completed'
                   conclusion = 'neutral'; output = @{ title = $Name; summary = 'screenshot piece'; text = $piece } }
        Invoke-RestMethod -Method Post -Headers $headers -ContentType 'application/json' `
            -Uri "https://api.github.com/repos/$env:GITHUB_REPOSITORY/check-runs" -Body ($body | ConvertTo-Json -Depth 4) | Out-Null
    }
}

function Start-Desktop {
    if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    Start-Sleep -Seconds 12
}

$build = [Environment]::OSVersion.Version.Build
Write-Host "::notice title=info::build $build, explorer running: $([bool](Get-Process explorer -ErrorAction SilentlyContinue))"

if (-not $installed) {
New-Item -Path 'HKLM:\SOFTWARE\Z-LAG-OS' -Force | Out-Null
foreach ($marker in 'FxTaskbar', 'FxExplorer') { Set-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' $marker 1 -Type DWord }
$personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
New-Item -Path $personalize -Force | Out-Null
Set-ItemProperty $personalize AppsUseLightTheme 0 -Type DWord
Set-ItemProperty $personalize SystemUsesLightTheme 0 -Type DWord
Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' TaskbarAl 1 -Type DWord

Start-Desktop

& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $exec 'set_wallpaper.ps1') | Out-Null
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $exec 'apply_user_settings.ps1') | Out-Null
# The theme runs after the user settings, exactly as in the playbook.
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $exec 'zlag_theme.ps1')
Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
}
$wallpaper = "$env:SystemRoot\Web\Wallpaper\Z-LAG_WALLPAPER\Z-LAG_Desktop.jpg"
Add-Type -Namespace ZLag -Name Native -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern bool SystemParametersInfo(int action, int param, string value, int flags);'
[ZLag.Native]::SystemParametersInfo(20, 0, $wallpaper, 3) | Out-Null
Start-Desktop
# Runner-only paging file dialog.
Get-Process | Where-Object { $_.MainWindowTitle -eq 'System Properties' } | ForEach-Object { $_.CloseMainWindow() | Out-Null }

# A tray icon from a "background app" that exists before the dock is (re)started.
$layout = Join-Path $env:TEMP 'zlagdock-layout.txt'
Set-Content $layout ''
$clickFile = Join-Path $env:TEMP 'zlag-tray-click.txt'
$trayApp = @"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
`$bitmap = New-Object Drawing.Bitmap 32, 32
`$g = [Drawing.Graphics]::FromImage(`$bitmap); `$g.Clear([Drawing.Color]::Lime); `$g.Dispose()
`$icon = New-Object Windows.Forms.NotifyIcon
`$icon.Icon = [Drawing.Icon]::FromHandle(`$bitmap.GetHicon())
`$icon.Text = 'ZLagTestApp'
`$icon.add_MouseUp({ Set-Content '$clickFile' `$_.Button })
`$icon.Visible = `$true
[Windows.Forms.Application]::Run()
"@
$trayScript = Join-Path $env:TEMP 'zlag-tray-app.ps1'
Set-Content $trayScript $trayApp
$trayProcess = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $trayScript -WindowStyle Hidden -PassThru
Start-Sleep -Seconds 8
$task = Get-ScheduledTask -TaskName 'Z-LAG Dock' -ErrorAction SilentlyContinue
$autoStarted = [bool](Get-Process ZLagDock -ErrorAction SilentlyContinue)
if (-not $autoStarted) { Start-ScheduledTask -TaskName 'Z-LAG Dock'; Start-Sleep -Seconds 5 }
Start-Process explorer.exe 'C:\Windows'
Start-Process notepad.exe
Start-Sleep -Seconds 4
(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Sleep -Seconds 8
$running = (Get-Process explorer, ZLagDock -ErrorAction SilentlyContinue | ForEach-Object Name | Sort-Object -Unique) -join ','
Write-Host "::notice title=info2::running: $running, wallpaper present: $(Test-Path $wallpaper)"
Save-Screen 'desktop'
$items = (New-Object -ComObject Shell.Application).NameSpace('shell:::{21EC2020-3AEA-1069-A2DD-08002B30309D}').Items()
$inPanel = @($items | ForEach-Object Name) -contains 'Z LAG Dock'
$asApp = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\ZLagDock') -or
    [bool](Get-ChildItem (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs') -Filter '*Z LAG Dock*')
Write-Host "::notice title=info8::task: $([bool]$task) started by setup: $autoStarted in Control Panel: $inPanel listed as app: $asApp"
$log = Join-Path $env:TEMP 'zlagdock.log'
if (Test-Path $log) { Write-Host ('::notice title=info5::' + ((Get-Content $log -Raw) -replace '\s+', ' ')) }

(New-Object -ComObject Shell.Application).UndoMinimizeAll()
Start-Process explorer.exe 'C:\Windows'
Start-Sleep -Seconds 8
Save-Screen 'explorer'
# Probe: a bright striped wallpaper shows what is really see-through.
Add-Type -AssemblyName System.Drawing
$probe = Join-Path $env:TEMP 'probe.bmp'
$bitmap = New-Object Drawing.Bitmap 1024, 768
$graphics = [Drawing.Graphics]::FromImage($bitmap)
$colors = 'Red', 'Yellow', 'Lime', 'Cyan', 'White', 'Magenta'
for ($i = 0; $i -lt 16; $i++) {
    $brush = New-Object Drawing.SolidBrush ([Drawing.Color]::FromName($colors[$i % $colors.Count]))
    $graphics.FillRectangle($brush, $i * 64, 0, 64, 768)
}
$bitmap.Save($probe, [Drawing.Imaging.ImageFormat]::Bmp)
Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
(New-Object -ComObject Shell.Application).MinimizeAll()
[ZLag.Native]::SystemParametersInfo(20, 0, $probe, 3) | Out-Null
Start-Sleep -Seconds 6
Save-Screen 'probedesktop'
(New-Object -ComObject Shell.Application).UndoMinimizeAll()
Start-Process explorer.exe 'C:\Windows'
Start-Sleep -Seconds 8
Save-Screen 'probeexplorer'
# Drive the dock with the mouse: Z button, tray arrow, maximized and full screen.
Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
public static class ZT {
    [StructLayout(LayoutKind.Sequential)] public struct R { public int L, T, Ri, B; }
    delegate bool P(IntPtr w, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumWindows(P p, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out int pid);
    [DllImport("user32.dll", EntryPoint="GetWindowLongW")] static extern int Style(IntPtr w, int i);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr w, out R r);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w, int c);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(int f, int x, int y, int d, int e);
    [DllImport("user32.dll")] public static extern void keybd_event(byte k, byte s, int f, IntPtr e);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string c, string t);
    public static void Click(int x, int y) { SetCursorPos(x, y); System.Threading.Thread.Sleep(600); mouse_event(2,0,0,0,0); mouse_event(4,0,0,0,0); }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr p, IntPtr a, string c, string t);
    public static IntPtr ExplorerTray() {
        IntPtr w = IntPtr.Zero;
        while ((w = FindWindowEx(IntPtr.Zero, w, "Shell_TrayWnd", null)) != IntPtr.Zero) {
            if (FindWindowEx(w, IntPtr.Zero, "TrayNotifyWnd", null) != IntPtr.Zero) return w;
        }
        return IntPtr.Zero;
    }
    public static string Trays() {
        string all = ""; IntPtr w = IntPtr.Zero;
        while ((w = FindWindowEx(IntPtr.Zero, w, "Shell_TrayWnd", null)) != IntPtr.Zero) {
            int id; GetWindowThreadProcessId(w, out id);
            all += w + ":" + System.Diagnostics.Process.GetProcessById(id).ProcessName + ":visible=" + IsWindowVisible(w)
                + ":real=" + (FindWindowEx(w, IntPtr.Zero, "TrayNotifyWnd", null) != IntPtr.Zero) + " ";
        }
        return all;
    }
    public static IntPtr Dock(int pid) {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate(IntPtr w, IntPtr l) { int id; GetWindowThreadProcessId(w, out id);
            if (id == pid && (Style(w, -20) & 0x80000) != 0) { found = w; return false; } return true; }, IntPtr.Zero);
        return found;
    }
}
"@
[ZLag.Native]::SystemParametersInfo(20, 0, $wallpaper, 3) | Out-Null
(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Sleep -Seconds 3
$dockProcess = Get-Process ZLagDock | Where-Object { [ZT]::Dock($_.Id) -ne [IntPtr]::Zero } | Select-Object -First 1
$dock = [ZT]::Dock($dockProcess.Id)
function Get-Spot {
    param([string]$Kind, [string]$Name)
    foreach ($line in Get-Content $layout) {
        $part = $line.Split('|')
        if ($part[0] -eq $Kind -and (-not $Name -or $part[3] -eq $Name)) { return @([int]$part[1], [int]$part[2]) }
    }
}
# Explorer's taskbar, not the dock's tray window of the same name.
$tray = [ZT]::ExplorerTray()
$hiddenBefore = -not [ZT]::IsWindowVisible($tray)
for ($i = 0; $i -lt 30 -and -not (Get-Spot 'tray' 'ZLagTestApp'); $i++) { Start-Sleep -Seconds 1 }
Write-Host "::notice title=info9::waited ${i}s, test app alive: $(-not $trayProcess.HasExited), trays: $([ZT]::Trays()), layout: $((Get-Content $layout) -join '; ')"
$spot = Get-Spot 'tray' 'ZLagTestApp'
$trayInDock = [bool]$spot
if ($spot) { [ZT]::Click($spot[0], $spot[1]); Start-Sleep -Seconds 2 }
$trayClicked = Test-Path $clickFile
Save-Screen 'trayicon'
$startFile = Join-Path $env:TEMP 'zlagdock-start.txt'
Set-Content $startFile ''
$spot = Get-Spot 'z'
[ZT]::Click($spot[0], $spot[1])
Start-Sleep -Seconds 6
Save-Screen 'startmenu'
$ownStart = $true
if ($build -lt 22000) {
    # Windows 10: our centred menu, opened by the Z button and by the Windows key.
    $first = @(Get-Content $startFile)[0]
    $centred = $first -match 'apps=(\d+) left=(\d+) width=(\d+)' -and [int]$Matches[1] -gt 5 -and
        [Math]::Abs([int]$Matches[2] + [int]$Matches[3] / 2 - [ZT]::GetSystemMetrics(0) / 2) -le 2
    [ZT]::keybd_event(0x1B, 0, 0, [IntPtr]::Zero); [ZT]::keybd_event(0x1B, 0, 2, [IntPtr]::Zero)
    Start-Sleep -Seconds 2
    Set-Content $startFile ''
    [ZT]::keybd_event(0x5B, 0, 0, [IntPtr]::Zero); [ZT]::keybd_event(0x5B, 0, 2, [IntPtr]::Zero)
    Start-Sleep -Seconds 4
    $byKey = [bool](Select-String -Path $startFile -Pattern '^apps=' -Quiet)
    Save-Screen 'startkey'
    $before = @(Get-Process notepad -ErrorAction SilentlyContinue).Count
    Add-Type -AssemblyName System.Windows.Forms
    [Windows.Forms.SendKeys]::SendWait('notepad')
    Start-Sleep -Seconds 2
    Save-Screen 'startsearch'
    [Windows.Forms.SendKeys]::SendWait('{ENTER}')
    Start-Sleep -Seconds 4
    $launched = @(Get-Process notepad -ErrorAction SilentlyContinue).Count -gt $before
    Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
    $ownStart = $centred -and $byKey -and $launched
    Write-Host "::notice title=info13::start menu centred=$centred winKey=$byKey searchLaunch=$launched $first"
}
[ZT]::keybd_event(0x1B, 0, 0, [IntPtr]::Zero); [ZT]::keybd_event(0x1B, 0, 2, [IntPtr]::Zero)
Start-Sleep -Seconds 2
$noArrow = -not (Get-Spot 'arrow')

$notepad = Start-Process notepad.exe -PassThru
Start-Sleep -Seconds 5
$window = $notepad.MainWindowHandle
if ($notepad.HasExited -or $window -eq [IntPtr]::Zero) {
    # Windows 11: notepad.exe hands over to the Store app.
    $window = (Get-Process Notepad | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } | Select-Object -First 1).MainWindowHandle
}
[ZT]::ShowWindow($window, 3) | Out-Null
Start-Sleep -Seconds 3
Save-Screen 'maximized'
# A maximized app gets the whole screen; the bottom edge brings the dock back.
$screenHeight = [ZT]::GetSystemMetrics(1)
$area = New-Object ZT+R
[void][ZT]::GetWindowRect($notepad.MainWindowHandle, [ref]$area)
$fills = $area.B -ge $screenHeight
[void][ZT]::SetCursorPos(500, 100)
Start-Sleep -Seconds 2
$away = -not [ZT]::IsWindowVisible($dock)
[void][ZT]::SetCursorPos([int]([ZT]::GetSystemMetrics(0) / 2), $screenHeight - 1)
Start-Sleep -Seconds 2
$onEdge = [ZT]::IsWindowVisible($dock)
Save-Screen 'maximizededge'
[void][ZT]::SetCursorPos(500, 100)
Start-Sleep -Seconds 2
$awayAgain = -not [ZT]::IsWindowVisible($dock)
$maximizedOk = $fills -and $away -and $onEdge -and $awayAgain
Write-Host "::notice title=info14::maximized fills screen=$fills dockHidden=$away shownAtEdge=$onEdge hiddenAgain=$awayAgain"

Stop-Process -Id $notepad.Id -Force -ErrorAction SilentlyContinue
Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
Add-Type -AssemblyName System.Windows.Forms
$game = New-Object Windows.Forms.Form
$game.FormBorderStyle = 'None'; $game.BackColor = 'Black'; $game.StartPosition = 'Manual'
$game.Bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$game.Show(); $game.Activate()
# A click makes it the foreground window, like a real game.
[ZT]::Click(500, 300)
foreach ($i in 1..20) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
$hiddenInGame = -not [ZT]::IsWindowVisible($dock)
$game.Close()
Start-Sleep -Seconds 2
$backAfterGame = [ZT]::IsWindowVisible($dock)

$bannerOff = $popped = $bannerBack = $true
$quietChoice = (Get-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' -ErrorAction SilentlyContinue).DisableNotifications -eq 1
if (-not $quietChoice) {
# Notifications: our popup instead of the Windows banner, then the history.
$notifyFile = Join-Path $env:TEMP 'zlagdock-notify.txt'
Set-Content $notifyFile ''
$aumid = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
$bannerKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\$aumid"
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
function Send-Toast {
    param([string]$Title)
    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml("<toast><visual><binding template='ToastGeneric'><text>$Title</text><text>Restyled by Z LAG Dock at the bottom right.</text></binding></visual></toast>")
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($aumid).Show((New-Object Windows.UI.Notifications.ToastNotification $xml))
}
Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force
(New-Object -ComObject Shell.Application).MinimizeAll()
Send-Toast 'First message'        # makes Windows register this app
Start-Sleep -Seconds 14
$bannerOff = (Get-ItemProperty $bannerKey -ErrorAction SilentlyContinue).ShowBanner -eq 0
Send-Toast 'Second message'
Start-Sleep -Seconds 3
Save-Screen 'popup'
$popped = [bool](Select-String -Path $notifyFile -Pattern 'Second message' -Quiet)
Start-Sleep -Seconds 10
# With Do not disturb on, nothing may pop up; then override it to see the popup.
if (-not $popped) {
    $focus = Select-String -Path $notifyFile -Pattern 'focus=[12]' -Quiet
    Set-Content $notifyFile 'ignore-quiet'
    Send-Toast 'Second message'
    Start-Sleep -Seconds 3
    Save-Screen 'popupdnd'
    $popped = $focus -and [bool](Select-String -Path $notifyFile -Pattern 'Second message' -Quiet)
    Write-Host "::notice title=info12::quiet because of Do not disturb: $focus, popup with override: $popped"
    Start-Sleep -Seconds 10
}
$spot = Get-Spot 'clock'
[ZT]::Click($spot[0], $spot[1])
Start-Sleep -Seconds 3
Save-Screen 'history'
[ZT]::keybd_event(0x1B, 0, 0, [IntPtr]::Zero); [ZT]::keybd_event(0x1B, 0, 2, [IntPtr]::Zero)
$database = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Notifications\wpndatabase.db'
$errorLog = if (Test-Path $log) { (Get-Content $log -Raw) -replace '\s+', ' ' }
Write-Host "::notice title=info10::database: $(Test-Path $database) bannerOff=$bannerOff popup=$popped $((Get-Content $notifyFile) -join '; ') $errorLog"
}

# Kill the dock like a crash: it must come back by itself.
$exe = Join-Path $env:ProgramFiles 'Z LAG\Dock\ZLagDock.exe'
$child = Get-Process ZLagDock | Where-Object { [ZT]::Dock($_.Id) -ne [IntPtr]::Zero } | Select-Object -First 1
Stop-Process -Id $child.Id -Force
# While it restarts, the Windows taskbar must not show for a moment.
$neverBack = $true
foreach ($i in 1..40) {
    Start-Sleep -Milliseconds 200
    if ([ZT]::IsWindowVisible($tray)) { $neverBack = $false }
}
$revived = [bool](Get-Process ZLagDock | Where-Object { [ZT]::Dock($_.Id) -ne [IntPtr]::Zero })
# The Control Panel page, and a changed setting applied by the running dock.
$settingsPage = Start-Process $exe -ArgumentList '--settings' -PassThru
Start-Sleep -Seconds 4
Save-Screen 'settings'
$settingsOpen = -not $settingsPage.HasExited
Stop-Process -Id $settingsPage.Id -Force -ErrorAction SilentlyContinue
$before = @(Get-Process ZLagDock).Id
New-Item -ItemType Directory -Path (Join-Path $env:APPDATA 'Z-LAG') -Force | Out-Null
Set-Content (Join-Path $env:APPDATA 'Z-LAG\settings.txt') 'size=85'
Start-Sleep -Seconds 6
$applied = [bool](Get-Process ZLagDock | Where-Object { $before -notcontains $_.Id }) -and -not [ZT]::IsWindowVisible($tray)
Save-Screen 'small'
# Windows' own taskbar and Start settings must be unreachable while installed.
$visibility = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer').SettingsPageVisibility
$panelNames = @((New-Object -ComObject Shell.Application).NameSpace('shell:::{21EC2020-3AEA-1069-A2DD-08002B30309D}').Items() | ForEach-Object Name)
$hiddenSettings = $visibility -match 'taskbar' -and $visibility -match 'personalization-start' -and -not ($panelNames -match '^Taskbar')
Start-Process 'ms-settings:taskbar'
Start-Sleep -Seconds 8
Save-Screen 'taskbarsettings'
Get-Process SystemSettings -ErrorAction SilentlyContinue | Stop-Process -Force
Write-Host "::notice title=info15::windows taskbar settings hidden=$hiddenSettings $visibility panel: $($panelNames -match 'Taskbar|Z LAG')"
# The only way back: the uninstaller behind the Control Panel page.
$gone = $true
if ($installed) { Start-Process $exe -ArgumentList '--stop' -Wait }
else {
    cmd.exe /c "`"$(Join-Path (Split-Path $exe) 'Remove Z LAG Dock.cmd')`" < nul" | Out-Null
    Start-Sleep -Seconds 8
    $after = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer').SettingsPageVisibility
    $gone = $after -notmatch 'taskbar' -and -not (Test-Path $exe) -and -not (Get-ScheduledTask -TaskName 'Z-LAG Dock' -ErrorAction SilentlyContinue)
}
Start-Sleep -Seconds 3
if (-not $quietChoice) { $bannerBack = $null -eq (Get-ItemProperty $bannerKey -ErrorAction SilentlyContinue).ShowBanner }
Write-Host "::notice title=info11::bannerRestored=$bannerBack"
Start-Sleep -Seconds 4
$restored = [ZT]::IsWindowVisible($tray)
Write-Host "::notice title=info4::hidden=$hiddenBefore noArrow=$noArrow taskbarNeverBack=$neverBack controlPanel=$inPanel listedAsApp=$asApp settingsOpen=$settingsOpen settingsApplied=$applied uninstalledClean=$gone hiddenInFullScreen=$hiddenInGame backAfter=$backAfterGame restoredAfterStop=$restored trayIconInDock=$trayInDock trayIconClick=$trayClicked revivedAfterKill=$revived running=$([bool](Get-Process ZLagDock -ErrorAction SilentlyContinue))"
if (-not ($hiddenBefore -and $noArrow -and $neverBack -and $inPanel -and -not $asApp -and $settingsOpen -and $hiddenSettings -and $applied -and $gone -and $hiddenInGame -and $backAfterGame -and $restored -and $trayInDock -and $trayClicked -and $revived -and $autoStarted -and $bannerOff -and $popped -and $bannerBack -and $ownStart -and $maximizedOk)) {
    Write-Host '::error::Z LAG Dock behaviour check failed'
}
Save-Screen 'stopped'

exit 0
