# CI only: apply the Z LAG look on a throwaway GitHub runner, screenshot it and check
# that the playbook hands over to Z LAG Dock (tested further in its own repository).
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
Add-Type -Namespace ZLag -Name Shell -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern System.IntPtr FindWindowEx(System.IntPtr p, System.IntPtr a, string c, string t);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr w);
    public delegate bool EnumWindowsProc(System.IntPtr w, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc proc, System.IntPtr lParam);
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int GetClassName(System.IntPtr w, System.Text.StringBuilder text, int max);
    [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr w, out uint pid);
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
    [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr w, out Rect r);
    public static string[] TaskbarWindows() {
        var rows = new System.Collections.Generic.List<string>();
        EnumWindows(delegate(System.IntPtr w, System.IntPtr p) {
            var cls = new System.Text.StringBuilder(256);
            GetClassName(w, cls, cls.Capacity);
            string name = cls.ToString();
            if (name == "Shell_TrayWnd" || name == "Shell_SecondaryTrayWnd") {
                uint pid = 0;
                GetWindowThreadProcessId(w, out pid);
                Rect r;
                GetWindowRect(w, out r);
                rows.Add(name + "|" + w + "|pid=" + pid + "|visible=" + IsWindowVisible(w) + "|tray=" + (FindWindowEx(w, System.IntPtr.Zero, "TrayNotifyWnd", null) != System.IntPtr.Zero) + "|rect=" + r.Left + "," + r.Top + "," + r.Right + "," + r.Bottom);
            }
            return true;
        }, System.IntPtr.Zero);
        return rows.ToArray();
    }
'@
# Explorer's taskbar, not the dock's tray window of the same class.
function Test-TaskbarVisible {
    $w = [IntPtr]::Zero
    while (($w = [ZLag.Shell]::FindWindowEx([IntPtr]::Zero, $w, 'Shell_TrayWnd', $null)) -ne [IntPtr]::Zero) {
        if ([ZLag.Shell]::FindWindowEx($w, [IntPtr]::Zero, 'TrayNotifyWnd', $null) -ne [IntPtr]::Zero) { return [ZLag.Shell]::IsWindowVisible($w) }
    }
    return $false
}
function Get-DockTask { Get-ScheduledTask -TaskName 'Z-LAG Dock' -ErrorAction SilentlyContinue }

$dir = Join-Path $env:ProgramFiles 'Z LAG\Dock'
$autoStarted = [bool](Get-Process ZLagDock -ErrorAction SilentlyContinue)
if (-not $autoStarted) { Get-DockTask | Start-ScheduledTask; Start-Sleep -Seconds 8 }
(New-Object -ComObject Shell.Application).MinimizeAll()
# Explorer can recreate its taskbar while the dock is starting. Allow that
# asynchronous hand-over to finish, but still require the final state hidden.
$taskbarTrace = @()
for ($i = 0; $i -lt 20; $i++) {
    $visible = Test-TaskbarVisible
    $windows = [ZLag.Shell]::TaskbarWindows()
    $taskbarTrace += ("{0}[{1}]" -f $visible, ($windows -join ';'))
    if (-not $visible) { break }
    Start-Sleep -Milliseconds 500
}
Start-Sleep -Seconds 2
Save-Screen 'desktop'
$task = [bool](Get-DockTask)
$running = [bool](Get-Process ZLagDock -ErrorAction SilentlyContinue)
$hidden = -not (Test-TaskbarVisible)
$finalWindows = [ZLag.Shell]::TaskbarWindows()
$taskbarTrace += "finalHidden=$hidden windows=$($finalWindows -join ';')"
$names = @((New-Object -ComObject Shell.Application).NameSpace('shell:::{21EC2020-3AEA-1069-A2DD-08002B30309D}').Items() | ForEach-Object Name)
$inPanel = $names -contains 'Z LAG Dock'
$version = if (Test-Path "$dir\ZLagDock.exe") { (Get-Item "$dir\ZLagDock.exe").VersionInfo.FileVersion }
Write-Host "::notice title=info4::task=$task startedBySetup=$autoStarted running=$running taskbarHidden=$hidden inControlPanel=$inPanel version=$version taskbarTrace=$($taskbarTrace -join ',')"
$ok = $task -and $autoStarted -and $running -and $hidden -and $inPanel
# Maximized-window behaviour (Win11 and Win10): a maximized app must fill the screen
# edge-to-edge. The dock hides on maximize, so there must be NO gap reserved for it
# and NO overlap. We verify the window's rect covers the whole primary screen.
# Use our own RECT: Add-Type does not automatically reference System.Drawing here.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace ZLag {
    public static class Max {
        [StructLayout(LayoutKind.Sequential)]
        public struct R { public int L, T, Ri, B; }
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out R r);
        [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
    }
}
'@
$np = Start-Process notepad.exe -PassThru
Start-Sleep -Seconds 4
$window = $np.MainWindowHandle
if ($np.HasExited -or $null -eq $window -or $window -eq [IntPtr]::Zero) {
    # Windows 11: notepad.exe can hand off to the Store app.
    $window = (Get-Process notepad -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero } |
        Select-Object -First 1).MainWindowHandle
}
if ($null -eq $window -or $window -eq [IntPtr]::Zero) { throw 'Notepad window was not created' }
[ZLag.Max]::ShowWindow($window, 3) | Out-Null   # SW_MAXIMIZE
Start-Sleep -Seconds 3
$area = New-Object ZLag.Max+R
[ZLag.Max]::GetWindowRect($window, [ref]$area) | Out-Null
$b = [Windows.Forms.Screen]::PrimaryScreen.Bounds
$zoomed = [ZLag.Max]::IsZoomed($window)
$fills = ($area.L -le $b.Left) -and ($area.T -le $b.Top) -and ($area.Ri -ge $b.Right) -and ($area.B -ge $b.Bottom)
$dockAlive = [bool](Get-Process ZLagDock -ErrorAction SilentlyContinue)
Write-Host "::notice title=maxinfo::zoomed=$zoomed fillsScreen=$fills dockAlive=$dockAlive rect=$($area.L),$($area.T),$($area.Ri),$($area.B) screenW=$($b.Width) screenH=$($b.Height)"
Save-Screen 'maximized'
[ZLag.Max]::ShowWindow($window, 9) | Out-Null   # SW_RESTORE
Start-Sleep -Seconds 2
Get-Process notepad -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$ok = $ok -and $zoomed -and $fills -and $dockAlive
Start-Process explorer.exe 'C:\Windows'
Start-Sleep -Seconds 6
Save-Screen 'explorer'

# Uninstall with the Server service off, as the playbook leaves it.
if (-not $installed) {
    Stop-Service LanmanServer -Force -ErrorAction SilentlyContinue
    Set-Service LanmanServer -StartupType Disabled -ErrorAction SilentlyContinue
    cmd.exe /c "`"$dir\Remove Z LAG Dock.cmd`" < nul" | Out-Null
    Start-Sleep -Seconds 10
    $removed = -not (Test-Path "$dir\ZLagDock.exe") -and -not (Get-DockTask) -and (Test-TaskbarVisible)
    Write-Host "::notice title=info5::uninstalled=$removed"
    $ok = $ok -and $removed
    Save-Screen 'stopped'
}
if (-not $ok) { Write-Host '::error::Z LAG Dock hand-over check failed'; if (-not $installed) { exit 1 } }
