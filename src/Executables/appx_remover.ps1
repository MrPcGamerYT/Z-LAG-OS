param (
    [Parameter(Mandatory = $true)]
    [string[]]$Packages,
    [Parameter(Mandatory = $false)]
    [string[]]$ExcludePackages = @(),
    [Parameter(Mandatory = $false)]
    [switch]$Unregister = $false,
    [Parameter(Mandatory = $false)]
    [switch]$RemoveXbox = $false
)

$ErrorActionPreference = "SilentlyContinue"

# The task is option-gated too; this guard also protects direct invocation.
. (Join-Path $PSScriptRoot 'zlag_choices.ps1')
if ($RemoveXbox -and -not (Test-ZLagChoice 'RemoveXbox')) {
    Write-Output '[Z-LAG] Xbox removal skipped: xbox-remove was not selected.'
    exit 0
}
$ErrorActionPreference = "SilentlyContinue"

# A removal attempt is not proof of removal. Keep a durable verdict for the final report.
$ZlagKey = 'HKLM:\SOFTWARE\Z-LAG-OS'
if (-not (Test-Path -LiteralPath $ZlagKey)) { New-Item -Path $ZlagKey -Force | Out-Null }
$removalFailures = @()
$removalErrors = @()
if ($RemoveXbox) {
    New-ItemProperty -Path $ZlagKey -Name 'XboxRemovalComplete' -Value 0 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
    New-ItemProperty -Path $ZlagKey -Name 'XboxRemovalFailures' -Value '' -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
} else {
    New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalComplete' -Value 0 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
    New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalFailures' -Value '' -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
}

function Record-AppxFailure {
    param([string]$Message)
    if ($removalFailures -notcontains $Message) { $script:removalFailures += $Message }
    Write-Output "[Z-LAG] $Message"
}

function Record-AppxRemovalError {
    param([string]$Message)
    if ($removalErrors -notcontains $Message) { $script:removalErrors += $Message }
    Write-Output "[Z-LAG] $Message"
}

# CRITICAL: Apps to KEEP (ONLY NVIDIA, AMD, Intel, and ABSOLUTELY ESSENTIAL system apps)
$KeepApps = @(
    # NVIDIA (fixes: "NVIDIA App not working" - the new NVIDIA App is a WinUI3
    # MSIX package, family NVIDIACorp.NVIDIAApp. 'NVIDIA' covers every vendor
    # package case-insensitively; the explicit entries below are belt and
    # braces so no future edit to the removal list can ever touch them.)
    'NVIDIA', 'NVIDIACorp', 'NVIDIAApp', 'NVIDIA.ControlPanel', 'NVIDIA.GraphicsDriver', 'NVIDIA.Display',
    'NVIDIA.GeForceExperience', 'NVIDIA.Overlay', 'NvContainer', 'NvTelemetry',
    'Nvidia',

    # AMD
    'AMD', 'AMDRadeon', 'AMD.RadeonSoftware', 'AMD.ChipsetDriver', 'Amd', 'AmdRyzenMaster', 'AMD.Adrenalin',

    # Intel
    'Intel', 'IntelCorp', 'Intel.GraphicsCommandCenter', 'Intel.Driver', 'Intc', 'IntelGraphics', 'IntelArc',
    
    # ABSOLUTELY ESSENTIAL (DO NOT REMOVE - breaks Windows)
    'Microsoft.Windows.Explorer',
    'Microsoft.Windows.ShellExperienceHost',
    'Microsoft.Windows.StartMenuExperienceHost',
    # These inbox system packages are marked NonRemovable by Windows.
    # Report them as protected instead of attempting unsupported removal.
    'Microsoft.Windows.SecureAssessmentBrowser',
    'Microsoft.Windows.PeopleExperienceHost',
    'Microsoft.Windows.Search',
    'Microsoft.VCLibs',
    'Microsoft.UI.Xaml',
    'Microsoft.NET.Native',

    # APPX RUNTIME FRAMEWORKS (DO NOT REMOVE - removing these makes every
    # packaged/sideloaded app crash at launch with class-activation errors)
    'Microsoft.WindowsAppRuntime',      # Windows App SDK runtime (WinUI3 apps)
    'Microsoft.WindowsAppSDK',
    'Microsoft.DesktopAppInstaller',    # App Installer / winget
    'Microsoft.GamingServices',         # protected except in explicit -RemoveXbox mode
    'Microsoft.SecHealthUI',            # Windows Security UI
    'Microsoft.Windows.SecHealthUI',
    'Microsoft.AAD.BrokerPlugin',       # sign-in broker (apps hang without it)
    'Microsoft.AccountsControl',
    'Microsoft.CredDialogHost',
    'Microsoft.LockApp',
    'Microsoft.Windows.CloudExperienceHost',
    'MicrosoftWindows.Client.CBS',      # Win11 shell surface package
    'MicrosoftWindows.Client.Core',
    'Microsoft.Windows.CapturePicker',
    'Microsoft.Windows.PinningConfirmationDialog'
    # NOTE: Microsoft.WindowsStore, Microsoft.WindowsCalculator, Microsoft.Windows.Photos,
    # Microsoft.YourPhone, Microsoft.SkypeApp, Microsoft.Bing*, Microsoft.Zune*, Clipchamp,
    # Disney, Spotify, Netflix, Teams and Copilot are NOT protected and WILL BE REMOVED.
    # Xbox/Gaming packages are protected in normal mode and requested only in -RemoveXbox mode.
)

function Test-AppxProtectedName {
    param([string]$Value)
    # Normal Microsoft-app removal must never take the Xbox/Gaming stack with it.
    # In explicit Xbox mode, skip only the GamingServices keep entry; all GPU,
    # runtime, shell and other essential protections still apply.
    if (-not $RemoveXbox -and $Value -match '(?i)microsoft\.(xbox|gamingapp|gamingservices)') { return $true }
    foreach ($keep in $KeepApps) {
        if ($RemoveXbox -and $keep -eq 'Microsoft.GamingServices' -and $Value -like '*Microsoft.GamingServices*') { continue }
        if ($Value -like "*$keep*") { return $true }
    }
    return $false
}

function Test-AppxRequestedPackage {
    param([object]$Package, [string]$Requested)
    $name = [string]$Package.Name
    $family = [string]$Package.PackageFamilyName
    $fullName = [string]$Package.PackageFullName
    $displayName = [string]$Package.DisplayName
    $packageName = [string]$Package.PackageName
    return ($name -eq $Requested -or $family -eq $Requested -or $fullName -like "${Requested}_*" -or
            $displayName -eq $Requested -or $packageName -like "$Requested*")
}

function Test-AppxExcludedPackage {
    param([object]$Package)
    $identity = [string]$Package.PackageFullName + ' ' + [string]$Package.PackageName + ' ' +
        [string]$Package.PackageFamilyName + ' ' + [string]$Package.DisplayName
    foreach ($excluded in $ExcludePackages) {
        if ($identity -like "*$excluded*") { return $true }
    }
    return $false
}

function Get-AppxInventory {
    # The default query omits Bundle parents. Windows 11 inbox apps can be
    # bundles, and Remove-AppxPackage -AllUsers must target that parent.
    return @(Get-AppxPackage -AllUsers -PackageTypeFilter Bundle,Main,Framework -ErrorAction Stop)
}

function Test-AppxBundle {
    param([object]$Package)
    return ([string]$Package.IsBundle -eq 'True' -or [string]$Package.PackageType -eq 'Bundle')
}

function Get-AppxRemovalCandidates {
    param([object[]]$Packages, [string]$Requested)
    $matches = @($Packages | Where-Object {
        (Test-AppxRequestedPackage -Package $_ -Requested $Requested) -and
        -not (Test-AppxExcludedPackage -Package $_)
    })
    $bundles = @($matches | Where-Object { Test-AppxBundle -Package $_ })
    if ($bundles.Count -gt 0) { return $bundles }
    return $matches
}

# Filter out packages to keep. Use the same mode-aware guard as package and
# provisioned-package checks so normal ms-remove cannot remove Xbox packages.
$FilteredPackages = @()
foreach ($package in $Packages) {
    if (Test-AppxProtectedName -Value $package) {
        Write-Host "Skipping protected app: $package"
    } else {
        $FilteredPackages += $package
    }
}

$nonRemovableRequests = @()
for ($pass = 1; $pass -le 2; $pass++) {
    Write-Output "[Z-LAG] AppX removal pass $pass of 2"
    # Refresh inventory and failure state on every pass. The final inventory
    # check below remains authoritative if a transient first-pass error clears.
    $removalFailures = @()
    $removalErrors = @()
    $nonRemovableRequests = @()
    try {
        $allPackages = @(Get-AppxInventory)
    } catch {
        Record-AppxFailure "Could not enumerate installed AppX packages: $($_.Exception.Message)"
        $allPackages = @()
    }

    foreach ($package in $FilteredPackages) {
        $matchingPackages = @(Get-AppxRemovalCandidates -Packages $allPackages -Requested $package)

        foreach ($pkg in $matchingPackages) {
            $fullPackageName = $pkg.PackageFullName
            $packageFamilyName = $pkg.PackageFamilyName

            # Double-check we're not removing critical apps. The combined identity
            # preserves the old substring checks and the Xbox mode exception.
            $identity = [string]$fullPackageName + ' ' + [string]$packageFamilyName
            if (Test-AppxProtectedName -Value $identity) {
                Write-Host "Protected package skipped: $fullPackageName"
                continue
            }

            if ($pkg.NonRemovable -eq 1) {
                $nonRemovableRequests += $package
                Record-AppxFailure "Non-removable package left installed: $packageFamilyName"
                continue
            }

            Write-Host "Removing package: $($fullPackageName)"

            foreach ($userInfo in $pkg.PackageUserInformation) {
                $userSid = $userInfo.UserSecurityID.SID
                if (-not $userSid) { continue }

                try {
                    if ($Unregister) {
                        # PreserveRoamableApplicationData is not valid with -User or
                        # -AllUsers; the unregister path targets the current user.
                        Remove-AppxPackage -Package $fullPackageName -ErrorAction Stop | Out-Null
                    } else {
                        Remove-AppxPackage -Package $fullPackageName -User $userSid -ErrorAction Stop | Out-Null
                    }
                } catch {
                    Record-AppxRemovalError "Could not remove $fullPackageName for user ${userSid}: $($_.Exception.Message)"
                }
            }

            try {
                Remove-AppxPackage -Package $fullPackageName -AllUsers -ErrorAction Stop | Out-Null
            } catch {
                Record-AppxRemovalError "Could not remove $fullPackageName for all users: $($_.Exception.Message)"
            }
        }
    }

    # Remove selected packages from the image provisioning store as well. This prevents
    # them being registered again for a new profile, while the protected-name check remains in force.
    try {
        $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop)
    } catch {
        Record-AppxFailure "Could not enumerate provisioned AppX packages: $($_.Exception.Message)"
        $provisioned = @()
    }
    foreach ($package in $FilteredPackages) {
        # Do not try to bypass Windows' NonRemovable safety gate through provisioning.
        if ($nonRemovableRequests -contains $package) { continue }
        $matches = @($provisioned | Where-Object {
            (Test-AppxRequestedPackage -Package $_ -Requested $package) -and -not (Test-AppxExcludedPackage -Package $_)
        })
        foreach ($pkg in $matches) {
            $identity = [string]$pkg.PackageFullName + ' ' + [string]$pkg.PackageName + ' ' + [string]$pkg.DisplayName
            if (Test-AppxProtectedName $identity) {
                Write-Output "[Z-LAG] Protected provisioned package skipped: $identity"
                continue
            }
            try {
                Remove-AppxProvisionedPackage -Online -PackageName $pkg.PackageName -AllUsers -ErrorAction Stop | Out-Null
            } catch {
                Record-AppxRemovalError "Could not deprovision $($pkg.DisplayName): $($_.Exception.Message)"
            }
        }
    }
}

# Xbox mode also owns the gaming/Xbox service families. Stop and disable exact
# service names and per-user instances; do not touch account, AppX runtime, GPU,
# Office, Hyper-V, WSL or other protected services.
if ($RemoveXbox) {
    $xboxServices = @('GamingServices', 'GamingServicesNet', 'GameInputSvc',
        'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc')
    $serviceRoot = 'HKLM:\SYSTEM\CurrentControlSet\Services'
    foreach ($service in $xboxServices) {
        try {
            $matchingKeys = @(Get-ChildItem -Path $serviceRoot -ErrorAction Stop |
                Where-Object { $_.PSChildName -eq $service -or $_.PSChildName -like ($service + '_*') })
        } catch {
            Record-AppxFailure "Could not enumerate Xbox services: $($_.Exception.Message)"
            continue
        }
        foreach ($key in $matchingKeys) {
            $name = $key.PSChildName
            # Package servicing may already have removed the registration.
            if (-not (Test-Path -LiteralPath $key.PSPath)) { continue }
            try {
                New-ItemProperty -Path $key.PSPath -Name 'Start' -Value 4 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
                & sc.exe config $name start= disabled 2>$null | Out-Null
                if ($LASTEXITCODE -ne 0) { Record-AppxFailure "Could not configure Xbox service ${name}: sc.exe exit $LASTEXITCODE" }
                $serviceInstance = Get-Service -Name $name -ErrorAction SilentlyContinue
                if ($serviceInstance) { Stop-Service -Name $name -Force -ErrorAction Stop }
            } catch {
                Record-AppxFailure "Could not disable Xbox service ${name}: $($_.Exception.Message)"
            }
            $start = (Get-ItemProperty -LiteralPath $key.PSPath -Name 'Start' -ErrorAction SilentlyContinue).Start
            if ($null -eq $start -or [int]$start -ne 4) {
                Record-AppxFailure "Xbox service startup is not disabled: $name"
            }
            $running = Get-Service -Name $name -ErrorAction SilentlyContinue
            if ($running -and $running.Status -ne 'Stopped') {
                Record-AppxFailure "Xbox service is still running: $name ($($running.Status))"
            }
        }
    }
}

# Verify the resulting state, including packages Windows marked NonRemovable.
try {
    $remainingInstalled = @(Get-AppxInventory)
    $remainingProvisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop)
    foreach ($package in $FilteredPackages) {
        $installedMatches = @($remainingInstalled | Where-Object {
            (Test-AppxRequestedPackage -Package $_ -Requested $package) -and -not (Test-AppxExcludedPackage -Package $_)
        })
        $provisionedMatches = @($remainingProvisioned | Where-Object {
            (Test-AppxRequestedPackage -Package $_ -Requested $package) -and -not (Test-AppxExcludedPackage -Package $_)
        })
        foreach ($pkg in $installedMatches) {
            if (-not (Test-AppxProtectedName $pkg.PackageFullName)) {
                Record-AppxFailure "Still registered after removal: $($pkg.PackageFullName)"
            }
        }
        foreach ($pkg in $provisionedMatches) {
            $identity = [string]$pkg.PackageFullName + ' ' + [string]$pkg.PackageName + ' ' + [string]$pkg.DisplayName
            if (-not (Test-AppxProtectedName $identity)) {
                Record-AppxFailure "Still provisioned after removal: $identity"
            }
        }
    }
} catch {
    Record-AppxFailure "Could not verify AppX removal: $($_.Exception.Message)"
}

$complete = ($removalFailures.Count -eq 0)
if ($RemoveXbox) {
    New-ItemProperty -Path $ZlagKey -Name 'XboxRemovalComplete' -Value ([int]$complete) -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
    New-ItemProperty -Path $ZlagKey -Name 'XboxRemovalFailures' -Value ($removalFailures -join '; ') -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
} else {
    New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalComplete' -Value ([int]$complete) -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
    New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalFailures' -Value ($removalFailures -join '; ') -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
}
if (-not $complete) {
    Write-Error "[Z-LAG] AppX removal incomplete: $($removalFailures -join '; ')"
    exit 1
}
if ($RemoveXbox) {
    Write-Output 'Xbox removal verified. Xbox packages removed and gaming services disabled; other protected apps kept intact.'
} else {
    Write-Output 'AppX removal verified. Protected apps (NVIDIA, AMD, Intel, essential system apps) kept intact.'
}
exit 0
