param (
    [Parameter(Mandatory = $true)]
    [string[]]$Packages,
    [Parameter(Mandatory = $false)]
    [string[]]$ExcludePackages = @(),
    [Parameter(Mandatory = $false)]
    [switch]$Unregister = $false
)

$ErrorActionPreference = "SilentlyContinue"

# A removal attempt is not proof of removal. Keep a durable verdict for the final report.
$ZlagKey = 'HKLM:\SOFTWARE\Z-LAG-OS'
if (-not (Test-Path -LiteralPath $ZlagKey)) { New-Item -Path $ZlagKey -Force | Out-Null }
$removalFailures = @()
$removalErrors = @()
New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalComplete' -Value 0 -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalFailures' -Value '' -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null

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
    'Microsoft.GamingServices',         # never removed, whatever was picked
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
    # Microsoft.Xbox*, Microsoft.GamingApp, Microsoft.YourPhone, Microsoft.SkypeApp, 
    # Microsoft.Bing*, Microsoft.Zune*, Clipchamp, Disney, Spotify, Netflix, Teams, Copilot
    # are NOT protected and WILL BE REMOVED
)

function Test-AppxProtectedName {
    param([string]$Value)
    foreach ($keep in $KeepApps) {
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

# Filter out packages to keep
$FilteredPackages = @()
foreach ($package in $Packages) {
    $shouldKeep = $false
    foreach ($keep in $KeepApps) {
        if ($package -like "*$keep*") {
            $shouldKeep = $true
            Write-Host "Skipping protected app: $package"
            break
        }
    }
    if (-not $shouldKeep) {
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

            # Double-check we're not removing critical apps
            $isProtected = $false
            foreach ($keep in $KeepApps) {
                if ($fullPackageName -like "*$keep*" -or $packageFamilyName -like "*$keep*") {
                    $isProtected = $true
                    Write-Host "Protected package skipped: $fullPackageName"
                    break
                }
            }

            if ($isProtected) { continue }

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
New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalComplete' -Value ([int]$complete) -PropertyType DWord -Force -ErrorAction SilentlyContinue | Out-Null
New-ItemProperty -Path $ZlagKey -Name 'AppxRemovalFailures' -Value ($removalFailures -join '; ') -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
if (-not $complete) {
    Write-Error "[Z-LAG] AppX removal incomplete: $($removalFailures -join '; ')"
    exit 1
}
Write-Output 'AppX removal verified. Protected apps (NVIDIA, AMD, Intel, essential system apps) kept intact.'
exit 0
