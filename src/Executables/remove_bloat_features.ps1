# Remove-OptionalApps.ps1
# Removes selected Optional Features from Windows

$ErrorActionPreference = 'Continue'

Write-Host "Removing Optional Features..." -ForegroundColor Cyan

. (Join-Path $PSScriptRoot 'zlag_choices.ps1')

# Each capability is removed only with the option that owns it. Windows Hello
# (biometric hardware support) is never removed.
$patterns = @()
if (Test-ZLagChoice 'RemoveMsServices') {
    $patterns += @("Paint", "WordPad", "MathRecognizer", "OpenSSH.Server",
                   "StepsRecorder", "QuickAssist", "PowerShell.ISE", "WMIC")
}
if (Test-ZLagChoice 'RemovePrinting') {
    $patterns += @("Fax", "Print.Management.Console")
}

foreach ($pattern in $patterns) {

    $caps = Get-WindowsCapability -Online |
        Where-Object {
            $_.Name -match $pattern -and
            $_.State -eq "Installed"
        }

    foreach ($cap in $caps) {

        Write-Host "Removing capability: $($cap.Name)" -ForegroundColor Yellow

        try {
            Remove-WindowsCapability `
                -Online `
                -Name $cap.Name `
                -ErrorAction Stop
        }
        catch {
            Write-Warning $_.Exception.Message
        }
    }
}

Write-Host "Finished. A restart may be required." -ForegroundColor Green