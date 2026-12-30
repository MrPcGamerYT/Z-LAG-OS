# Runtimes that games and apps expect: Visual C++ 2015-2022 (x86 and x64),
# DirectX June 2010 and the .NET Desktop Runtime. Each download comes from
# Microsoft and must carry a valid Microsoft signature before it is run.
$ErrorActionPreference = 'Stop'
$work = Join-Path $env:TEMP ('zlag-runtimes-' + [guid]::NewGuid())
New-Item -ItemType Directory -Path $work -Force | Out-Null
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Test-MicrosoftSignature([string]$File) {
    $signature = Get-AuthenticodeSignature -LiteralPath $File
    return $signature.Status -eq 'Valid' -and $signature.SignerCertificate.Subject -match 'O=Microsoft Corporation'
}

function Get-MicrosoftFile([string]$Url, [string]$Name) {
    $file = Join-Path $work $Name
    & "$env:SystemRoot\System32\curl.exe" -sSfL --connect-timeout 30 --max-time 900 --retry 4 --retry-delay 3 -o $file $Url
    if ($LASTEXITCODE -ne 0) { throw "download failed (curl $LASTEXITCODE)" }
    if (-not (Test-MicrosoftSignature $file)) { throw 'the download is not signed by Microsoft' }
    return $file
}

function Invoke-Setup([string]$File, [string]$Arguments) {
    $run = Start-Process -FilePath $File -ArgumentList $Arguments -Wait -PassThru -WindowStyle Hidden
    # 1638: a newer version is already installed. 3010: finished, restart pending.
    if (@(0, 1638, 3010) -notcontains $run.ExitCode) { throw "setup exit code $($run.ExitCode)" }
}

$script:runtimeFailures = 0

function Install-Runtime([string]$Label, [scriptblock]$Steps) {
    try { & $Steps; Write-Output "[Z-LAG] $Label installed" }
    catch {
        $script:runtimeFailures++
        Write-Output "[Z-LAG] $Label FAILED: $($_.Exception.Message)"
    }
}

$x64 = [Environment]::Is64BitOperatingSystem
$architectures = if ($x64) { 'x86', 'x64' } else { @('x86') }
foreach ($arch in $architectures) {
    Install-Runtime "Visual C++ 2015-2022 $arch" {
        Invoke-Setup (Get-MicrosoftFile "https://aka.ms/vs/17/release/vc_redist.$arch.exe" "vc_redist.$arch.exe") '/install /quiet /norestart'
    }
}
Install-Runtime 'DirectX June 2010' {
    $package = Get-MicrosoftFile 'https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe' 'directx.exe'
    $unpacked = Join-Path $work 'directx'
    Invoke-Setup $package "/Q /T:`"$unpacked`""
    Invoke-Setup (Join-Path $unpacked 'DXSETUP.exe') '/silent'
}
Install-Runtime '.NET Desktop Runtime 10' {
    $arch = if ($x64) { 'x64' } else { 'x86' }
    Invoke-Setup (Get-MicrosoftFile "https://aka.ms/dotnet/10.0/windowsdesktop-runtime-win-$arch.exe" 'dotnet.exe') '/install /quiet /norestart'
}
Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
if ($script:runtimeFailures -gt 0) {
    Write-Output "[Z-LAG] $script:runtimeFailures runtime installation(s) failed; see setup report."
    exit 1
}
exit 0
