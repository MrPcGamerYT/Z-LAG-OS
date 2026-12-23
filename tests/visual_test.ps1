# CI only: apply the Z LAG look on a throwaway GitHub runner and screenshot it.
# Never run this on your own PC.
$ErrorActionPreference = 'Continue'
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'This test only runs on a GitHub Actions runner' }
$root = Split-Path -Parent $PSScriptRoot
$exec = Join-Path $root 'src/Executables'
$out = Join-Path $root 'visual-output'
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

& python (Join-Path $root '.github/scripts/fetch_effects.py') | Out-Null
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
$wallpaper = "$env:SystemRoot\Web\Wallpaper\Z-LAG_WALLPAPER\Z-LAG_Desktop.jpg"
Add-Type -Namespace ZLag -Name Native -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern bool SystemParametersInfo(int action, int param, string value, int flags);'
[ZLag.Native]::SystemParametersInfo(20, 0, $wallpaper, 3) | Out-Null
Start-Desktop
# Runner-only paging file dialog.
Get-Process | Where-Object { $_.MainWindowTitle -eq 'System Properties' } | ForEach-Object { $_.CloseMainWindow() | Out-Null }

$link = Join-Path ([Environment]::GetFolderPath('Startup')) 'Z LAG Taskbar.lnk'
$linked = Test-Path $link
if ($linked) { Start-Process $link }
Start-Process explorer.exe 'C:\Windows'
Start-Process notepad.exe
Start-Sleep -Seconds 4
(New-Object -ComObject Shell.Application).MinimizeAll()
Start-Sleep -Seconds 8
$running = (Get-Process explorer, TaskbarX, TranslucentTB -ErrorAction SilentlyContinue | ForEach-Object Name | Sort-Object -Unique) -join ','
Write-Host "::notice title=info2::taskbar link: $linked, running: $running, wallpaper present: $(Test-Path $wallpaper)"
Save-Screen 'desktop'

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
$ini = Get-ChildItem "$env:ProgramFiles\Z LAG\Effects\ExplorerBlurMica" -Recurse -Filter 'config.ini' | Select-Object -First 1
if ($build -ge 22000 -and $ini) {
    foreach ($effect in 0, 2, 3) {
        (Get-Content $ini.FullName) -replace '^effect=\d', "effect=$effect" | Set-Content $ini.FullName -Encoding Ascii
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        Start-Desktop
        Start-Process explorer.exe 'C:\Windows'
        Start-Sleep -Seconds 8
        Save-Screen "effect$effect"
    }
}
exit 0
