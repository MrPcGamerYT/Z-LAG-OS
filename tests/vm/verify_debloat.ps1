# Post-playbook VM verification. Never run this on a production PC.
# The baseline and final inventories are independent of the installer's own
# success markers; the markers are required as an additional remove-mode gate.
param(
    [string]$Results = 'C:\zlagvm\results',
    [string]$RepoRoot = 'C:\zlagvm\repo',
    [string[]]$Options = @(),
    [switch]$Baseline,
    [switch]$CaptureStartMenu
)

$ErrorActionPreference = 'Stop'
$progressPath = Join-Path $Results 'progress.log'

function Write-Check {
    param([string]$Name, [string]$Value)
    Add-Content -LiteralPath $progressPath -Value ('{0:HH:mm:ss}  CHECK {1} = {2}' -f (Get-Date), $Name, $Value)
}

function Get-QuotedValues {
    param([string]$Text)
    return @([regex]::Matches($Text, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value })
}

function Get-AppxRequestNames {
    $path = Join-Path $RepoRoot 'src/Configuration/Tasks/04_appx.yml'
    $text = Get-Content -LiteralPath $path -Raw
    $match = [regex]::Match($text, '(?ms)-\s*Packages\s*@\((?<body>.*?)^\s*\)')
    if (-not $match.Success) { throw "Cannot find the AppX package list in $path" }
    return @(Get-QuotedValues -Text $match.Groups['body'].Value)
}

function Get-StoreRequestNames {
    $path = Join-Path $RepoRoot 'src/Executables/RemoveStoreServices.ps1'
    $text = Get-Content -LiteralPath $path -Raw
    $match = [regex]::Match($text, '(?ms)\$StorePackages\s*=\s*@\((?<body>.*?)^\s*\)')
    if (-not $match.Success) { throw "Cannot find the Store package list in $path" }
    return @(Get-QuotedValues -Text $match.Groups['body'].Value)
}

function Get-ProtectedNames {
    $path = Join-Path $RepoRoot 'src/Executables/appx_remover.ps1'
    $text = Get-Content -LiteralPath $path -Raw
    $match = [regex]::Match($text, '(?ms)\$KeepApps\s*=\s*@\((?<body>.*?)^\s*\)')
    if (-not $match.Success) { throw "Cannot find the AppX keep list in $path" }
    $body = $match.Groups['body'].Value -replace '(?m)^\s*#.*$', ''
    return @(Get-QuotedValues -Text $body)
}

function Test-ProtectedRequest {
    param([string]$Request, [string[]]$ProtectedNames)
    foreach ($keep in $ProtectedNames) {
        if ($Request -like "*$keep*") { return $true }
    }
    return $false
}

function Test-PackageRequest {
    param([object]$Package, [string]$Request)
    $values = @(
        [string]$Package.Name,
        [string]$Package.PackageFullName,
        [string]$Package.PackageFamilyName,
        [string]$Package.DisplayName,
        [string]$Package.PackageName
    )
    foreach ($value in $values) {
        if ($value -eq $Request -or $value -like "${Request}_*") { return $true }
    }
    return $false
}

function Get-PackageIdentity {
    param([object]$Package)
    $fullName = [string]$Package.PackageFullName
    if ($fullName) { return $fullName }
    $packageName = [string]$Package.PackageName
    if ($packageName) { return $packageName }
    $name = [string]$Package.Name
    if ($name) { return $name }
    return [string]$Package.DisplayName
}

function Get-RequestRows {
    param([object[]]$Installed, [object[]]$Provisioned)
    $protectedNames = @(Get-ProtectedNames)
    $rows = @()
    foreach ($kind in @('appx', 'store')) {
        $names = if ($kind -eq 'appx') { @(Get-AppxRequestNames) } else { @(Get-StoreRequestNames) }
        foreach ($request in $names) {
            $installedMatches = @($Installed | Where-Object { Test-PackageRequest -Package $_ -Request $request })
            $provisionedMatches = @($Provisioned | Where-Object { Test-PackageRequest -Package $_ -Request $request })
            $identities = @($installedMatches + $provisionedMatches | ForEach-Object { Get-PackageIdentity -Package $_ })
            $protected = ($kind -eq 'appx' -and (Test-ProtectedRequest -Request $request -ProtectedNames $protectedNames))
            $rows += [pscustomobject]@{
                Kind = $kind
                Request = $request
                Protected = $protected
                Installed = $installedMatches.Count
                Provisioned = $provisionedMatches.Count
                Identities = $identities
            }
        }
    }
    return $rows
}

function Capture-StartMenu {
    $path = Join-Path $Results 'start-menu.jpg'
    try {
        if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
        Start-Sleep -Seconds 5
        # Start-Process does not resolve shell: URIs in Windows PowerShell 5.1.
        # Explorer does, and this works in the interactive user session on both
        # Windows versions. The screenshot is evidence; package inventory is the gate.
        Start-Process 'explorer.exe' -ArgumentList 'shell:startmenu' -ErrorAction Stop | Out-Null
        Start-Sleep -Seconds 10
        $hostRunning = [bool](Get-Process StartMenuExperienceHost -ErrorAction SilentlyContinue)
        Add-Type -AssemblyName System.Windows.Forms, System.Drawing
        $bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bitmap = New-Object Drawing.Bitmap $bounds.Width, $bounds.Height
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.CopyFromScreen($bounds.Location, [Drawing.Point]::Empty, $bounds.Size)
            $bitmap.Save($path, [Drawing.Imaging.ImageFormat]::Jpeg)
        } finally {
            $graphics.Dispose()
            $bitmap.Dispose()
        }
        $length = if (Test-Path -LiteralPath $path) { (Get-Item -LiteralPath $path).Length } else { 0 }
        if ($hostRunning -and $length -gt 1000) {
            return "CAPTURED: $path bytes=$length host=$hostRunning"
        }
        return "FAIL: Start menu was not available (host=$hostRunning bytes=$length)"
    } catch {
        return "FAIL: $($_.Exception.Message)"
    } finally {
        # Do not leave the menu open for the remaining visual tests.
        Get-Process StartMenuExperienceHost -ErrorAction SilentlyContinue |
            Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
}

try {
    New-Item -ItemType Directory -Path $Results -Force | Out-Null
    $installed = @(Get-AppxPackage -AllUsers -ErrorAction Stop)
    $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop)
    $rows = @(Get-RequestRows -Installed $installed -Provisioned $provisioned)

    if ($Baseline) {
        $payload = [pscustomobject]@{
            Created = (Get-Date).ToString('o')
            Rows = $rows
        }
        $payload | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Results 'debloat-before.json') -Encoding UTF8
        $present = @($rows | Where-Object { $_.Installed -gt 0 -or $_.Provisioned -gt 0 }).Count
        Write-Check 'debloatBaseline' "requested=$($rows.Count) present=$present"
        exit 0
    }

    $beforePath = Join-Path $Results 'debloat-before.json'
    if (-not (Test-Path -LiteralPath $beforePath)) { throw 'Missing debloat baseline inventory' }
    $before = Get-Content -LiteralPath $beforePath -Raw | ConvertFrom-Json
    $beforeRows = @($before.Rows)
    $remaining = @()
    $removed = 0
    $alreadyAbsent = 0
    $protectedRemaining = 0
    $failures = @()

    foreach ($row in $rows) {
        $selected = (($row.Kind -eq 'appx' -and ($Options -contains 'ms-remove')) -or
                     ($row.Kind -eq 'store' -and ($Options -contains 'store-disable')))
        if (-not $selected) { continue }
        $beforeRow = $beforeRows | Where-Object { $_.Kind -eq $row.Kind -and $_.Request -eq $row.Request } | Select-Object -First 1
        if (-not $beforeRow) {
            $failures += "Missing baseline: $($row.Kind)/$($row.Request)"
            continue
        }
        if ($row.Protected) {
            if ($row.Installed -gt 0 -or $row.Provisioned -gt 0) { $protectedRemaining++ }
            continue
        }
        if ($row.Installed -gt 0 -or $row.Provisioned -gt 0) {
            $remaining += [pscustomobject]@{
                Kind = $row.Kind
                Request = $row.Request
                Identities = $row.Identities
            }
        } elseif ($beforeRow.Installed -gt 0 -or $beforeRow.Provisioned -gt 0) {
            $removed++
        } else {
            $alreadyAbsent++
        }
    }
    foreach ($item in $remaining) {
        $failures += "Remaining $($item.Kind)/$($item.Request): $($item.Identities -join '; ')"
    }

    $marker = Get-ItemProperty 'HKLM:\SOFTWARE\Z-LAG-OS' -ErrorAction SilentlyContinue
    $appxMarker = 'missing'
    $storeMarker = 'missing'
    $appxFailureDetail = ''
    $storeFailureDetail = ''
    if ($marker) {
        if ($marker.PSObject.Properties['AppxRemovalComplete']) { $appxMarker = [string]$marker.AppxRemovalComplete }
        if ($marker.PSObject.Properties['StoreRemovalComplete']) { $storeMarker = [string]$marker.StoreRemovalComplete }
        if ($marker.PSObject.Properties['AppxRemovalFailures']) { $appxFailureDetail = [string]$marker.AppxRemovalFailures }
        if ($marker.PSObject.Properties['StoreRemovalError']) { $storeFailureDetail = [string]$marker.StoreRemovalError }
    }
    if (($Options -contains 'ms-remove') -and $appxMarker -ne '1') {
        $failures += "AppxRemovalComplete=$appxMarker"
    }
    if (($Options -contains 'store-disable') -and $storeMarker -ne '1') {
        $failures += "StoreRemovalComplete=$storeMarker"
    }

    $after = [pscustomobject]@{
        Rows = $rows
        Remaining = $remaining
        Removed = $removed
        AlreadyAbsent = $alreadyAbsent
        ProtectedRemaining = $protectedRemaining
        AppxRemovalComplete = $appxMarker
        StoreRemovalComplete = $storeMarker
        AppxRemovalFailures = $appxFailureDetail
        StoreRemovalError = $storeFailureDetail
        Failures = $failures
    }
    $after | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $Results 'debloat-after.json') -Encoding UTF8

    $screenshotResult = 'NOT_REQUESTED'
    if ($CaptureStartMenu) { $screenshotResult = Capture-StartMenu }
    if ($CaptureStartMenu) { Write-Check 'startMenuScreenshot' $screenshotResult }

    $selectedAny = ($Options -contains 'ms-remove') -or ($Options -contains 'store-disable')
    if (-not $selectedAny) {
        Write-Check 'debloatRemoval' 'SKIPPED: ms-remove/store-disable not selected'
    } elseif ($failures.Count -eq 0) {
        Write-Check 'debloatRemoval' "PASS: removed=$removed alreadyAbsent=$alreadyAbsent protectedRemaining=$protectedRemaining appx=$appxMarker store=$storeMarker"
    } else {
        Write-Check 'debloatRemoval' ("FAIL: " + ($failures -join '; '))
    }

    if (($selectedAny -and $failures.Count -gt 0) -or ($CaptureStartMenu -and $screenshotResult -notlike 'CAPTURED*')) { exit 1 }
    exit 0
} catch {
    if ($Baseline) {
        Write-Check 'debloatBaseline' "FAIL: $($_.Exception.Message)"
    } else {
        Write-Check 'debloatRemoval' "FAIL: $($_.Exception.Message)"
        if ($CaptureStartMenu) { Write-Check 'startMenuScreenshot' "FAIL: $($_.Exception.Message)" }
    }
    exit 1
}
