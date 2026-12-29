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

function Get-ExplorerShimModules {
    try {
        $modules = @(Get-Process explorer -ErrorAction Stop |
            ForEach-Object { $_.Modules } |
            Where-Object { $_.ModuleName -like 'ZLagDockShim*' })
        return [pscustomobject]@{ Available = $true; Modules = $modules; Error = '' }
    } catch {
        return [pscustomobject]@{ Available = $false; Modules = @(); Error = $_.Exception.Message }
    }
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
# The theme runs after the user settings, exactly as in the playbook. Leave both choices off
# to prove that the mandatory dock is not skipped and that the choices are not rewritten.
foreach ($marker in 'FxTaskbar', 'FxExplorer') { Set-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' $marker 0 -Type DWord }
$choiceBefore = @{}
foreach ($marker in 'FxTaskbar', 'FxExplorer') {
    $choiceBefore[$marker] = (Get-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' -Name $marker).$marker
}
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $exec 'zlag_theme.ps1')
$themeExit = $LASTEXITCODE
if ($themeExit -ne 0) { throw "Z LAG theme/dock installer exited $themeExit" }
foreach ($marker in 'FxTaskbar', 'FxExplorer') {
    $after = (Get-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' -Name $marker).$marker
    if ($after -ne $choiceBefore[$marker]) { throw "$marker was changed by the dock installer" }
}
Write-Host "::notice title=dockChoices::FxTaskbar=$($choiceBefore['FxTaskbar']) FxExplorer=$($choiceBefore['FxExplorer']) preserved=True"
$initialDockProcesses = @(Get-Process ZLagDock -ErrorAction SilentlyContinue)
$initialExplorer = Get-ExplorerShimModules
$initialExplorerModules = @($initialExplorer.Modules)
Write-Host ("::notice title=dockInitial::standalone={0} explorerShim={1} explorerModulesAvailable={2} explorerModuleError={3}" -f $initialDockProcesses.Count, $initialExplorerModules.Count, $initialExplorer.Available, $initialExplorer.Error)
# Probe the registered shim after closing the standalone processes and restarting the shell.
Stop-Process -Name ZLagDock -Force -ErrorAction SilentlyContinue
Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
Start-Process explorer.exe
Start-Sleep -Seconds 20
$probeDockProcesses = @(Get-Process ZLagDock -ErrorAction SilentlyContinue)
$probeExplorer = Get-ExplorerShimModules
$probeExplorerModules = @($probeExplorer.Modules)
Write-Host ("::notice title=dockShellProbe::standalone={0} explorerShim={1} explorerModulesAvailable={2} explorerModuleError={3}" -f $probeDockProcesses.Count, $probeExplorerModules.Count, $probeExplorer.Available, $probeExplorer.Error)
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
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern System.IntPtr FindWindow(string c, string t);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool IsWindowVisible(System.IntPtr w);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool GetWindowThreadProcessId(System.IntPtr w, out uint pid);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int GetClassName(System.IntPtr w, System.Text.StringBuilder text, int max);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc proc, System.IntPtr lParam);
 public delegate bool EnumWindowsProc(System.IntPtr w, System.IntPtr lParam);
 public static System.IntPtr[] DockWindowHandles() {
     var handles = new System.Collections.Generic.List<System.IntPtr>();
     EnumWindows(delegate(System.IntPtr w, System.IntPtr p) {
         var cls = new System.Text.StringBuilder(256);
         GetClassName(w, cls, cls.Capacity);
         if (cls.ToString() == "Z LAG Dock-notify") { handles.Add(w); }
         return true;
     }, System.IntPtr.Zero);
     return handles.ToArray();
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

function Get-DockRegistration {
    Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Z LAG Dock' -ErrorAction SilentlyContinue
}
function Get-DockDirectory {
    $registration = Get-DockRegistration
    if (-not $registration) { return $null }
    $location = [string]$registration.InstallLocation
    if ([string]::IsNullOrWhiteSpace($location)) { return $null }
    $location = $location.Trim('"').TrimEnd('\')
    if (Test-Path -LiteralPath $location) { return $location }
    return $null
}
function Get-DockTask {
    $name = 'Z LAG Dock ({0})' -f $env:USERNAME
    $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if (-not $task) {
        $task = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'Z LAG Dock (*)' } | Select-Object -First 1
    }
    return $task
}
function Get-DockState {
    $standalone = @(Get-Process ZLagDock -ErrorAction SilentlyContinue)
    $dockWindows = @([ZLag.Shell]::DockWindowHandles())
    $notify = if ($dockWindows.Count -gt 0) { $dockWindows[0] } else { [IntPtr]::Zero }
    $explorer = Get-ExplorerShimModules
    $explorerModules = @($explorer.Modules)
    $explorerShim = $explorerModules.Count -gt 0
    $windowPid = [uint32]0
    $hostName = ''
    $hosted = $false
    if ($notify -ne [IntPtr]::Zero) {
        [ZLag.Shell]::GetWindowThreadProcessId($notify, [ref]$windowPid) | Out-Null
        if ($windowPid -ne 0) {
            $hostProcess = Get-Process -Id ([int]$windowPid) -ErrorAction SilentlyContinue
            if ($hostProcess) {
                $hostName = $hostProcess.ProcessName
                $hosted = ($hostName -eq 'explorer')
            }
        }
    }
    [pscustomobject]@{
        Running = ($notify -ne [IntPtr]::Zero -or $standalone.Count -gt 0)
        Hosted = $hosted
        HostProcess = $hostName
        Standalone = $standalone.Count -gt 0
        NotifyWindow = ($notify -ne [IntPtr]::Zero)
        ExplorerShim = $explorerShim
        ExplorerShimAvailable = $explorer.Available
        ExplorerShimError = $explorer.Error
        DockWindows = $dockWindows.Count
    }
}

# Wait for the setup's own startup path. A hosted dock has no separate ZLagDock.exe process.
$dockState = Get-DockState
for ($i = 0; $i -lt 30 -and -not $dockState.Running; $i++) {
    Start-Sleep -Seconds 2
    $dockState = Get-DockState
}
$autoStarted = $dockState.Running
$taskObject = Get-DockTask
for ($i = 0; $i -lt 15 -and -not $taskObject; $i++) {
    Start-Sleep -Seconds 2
    $taskObject = Get-DockTask
}
$dockState = Get-DockState
$autoStarted = $dockState.Running
$registration = Get-DockRegistration
$dir = Get-DockDirectory
$exe = if ($dir) { Join-Path $dir 'ZLagDock.exe' } else { '' }
$shims = if ($dir) { @(Get-ChildItem -LiteralPath $dir -Filter 'ZLagDockShim*.dll' -ErrorAction SilentlyContinue) } else { @() }
$version = if ($exe -and (Test-Path -LiteralPath $exe)) { (Get-Item -LiteralPath $exe).VersionInfo.FileVersion } else { '' }
$runValue = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'Z LAG Dock' -ErrorAction SilentlyContinue
$runText = if ($runValue) { [string]$runValue.PSObject.Properties['Z LAG Dock'].Value } else { '' }
$shimKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\ShellServiceObjects\{7C3A9E52-4D6B-4F1A-9E8D-2B5C6A7D8E9F}'
$comKey = 'HKCU:\Software\Classes\CLSID\{7C3A9E52-4D6B-4F1A-9E8D-2B5C6A7D8E9F}\InprocServer32'
$shimRegistered = (Test-Path -LiteralPath $shimKey) -and (Test-Path -LiteralPath $comKey)
$registered = ($null -ne $registration -and $version -ne '' -and $dir -and $shims.Count -gt 0 -and $runText -match '--autostart' -and $shimRegistered)
$task = [bool]$taskObject
$running = $dockState.Running
# A hosted shell can start without the optional fast-start task; a standalone dock must have it.
$taskOk = $task -or $dockState.Hosted

(New-Object -ComObject Shell.Application).MinimizeAll()
$taskbarTrace = @()
for ($i = 0; $i -lt 20; $i++) {
    $visible = Test-TaskbarVisible
    $taskbarTrace += $visible
    if (-not $visible) { break }
    Start-Sleep -Milliseconds 500
}
Start-Sleep -Seconds 2
Save-Screen 'desktop'
$taskObject = Get-DockTask
$task = [bool]$taskObject
$taskOk = $task -or $dockState.Hosted
$hidden = -not (Test-TaskbarVisible)
$names = @()
try { $names = @((New-Object -ComObject Shell.Application).NameSpace('shell:::{21EC2020-3AEA-1069-A2DD-08002B30309D}').Items() | ForEach-Object Name) } catch { }
$inPanel = $names -contains 'Z LAG Dock'
$startupOk = ($runText -match '--autostart') -and $shimRegistered
Write-Host "::notice title=info4::registered=$registered version=$version dir=$dir task=$task taskName=$($taskObject.TaskName) startedBySetup=$autoStarted running=$running hosted=$($dockState.Hosted) host=$($dockState.HostProcess) standalone=$($dockState.Standalone) notify=$($dockState.NotifyWindow) explorerShim=$($dockState.ExplorerShim) explorerModulesAvailable=$($dockState.ExplorerShimAvailable) explorerModuleError=$($dockState.ExplorerShimError) dockWindows=$($dockState.DockWindows) startup=$startupOk taskbarHidden=$hidden inControlPanel=$inPanel shim=$shimRegistered run=$runText"
$ok = $registered -and $autoStarted -and $running -and $hidden -and $startupOk -and $taskOk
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
$dockAlive = (Get-DockState).Running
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
    $uninstall = if ($registration) { [string]$registration.UninstallString.Trim('"') } else { '' }
    $removed = $false
    if ($uninstall -and (Test-Path -LiteralPath $uninstall)) {
        Start-Process -FilePath $uninstall -ArgumentList '/S' -Wait -PassThru | Out-Null
        $deadline = (Get-Date).AddSeconds(60)
        while ((Get-Date) -lt $deadline) {
            $stillRegistered = Get-DockRegistration
            $stillTask = Get-DockTask
            $stillExe = ($exe -and (Test-Path -LiteralPath $exe))
            if (-not $stillRegistered -and -not $stillTask -and -not $stillExe) { break }
            Start-Sleep -Seconds 2
        }
        $afterState = Get-DockState
        $removed = (-not (Get-DockRegistration) -and -not (Get-DockTask) -and -not $stillExe -and -not $afterState.Running -and (Test-TaskbarVisible))
    }
    Write-Host "::notice title=info5::uninstalled=$removed"
    $ok = $ok -and $removed
    Save-Screen 'stopped'
}
if (-not $ok) { Write-Host '::error::Z LAG Dock hand-over check failed'; exit 1 }
exit 0
