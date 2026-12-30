# ==============================================================================
# Z-LAG OS - Microsoft Store removal (the Store ONLY)
# Runs only when the user picks "Remove Microsoft Store".
# Other Microsoft apps and services have their own option (ms-remove). Xbox/XBL
# Services have a separate xbox-remove option. This Store-only path never removes
# them; generic gaming services, Windows account/login services, InstallService
# and the Windows AppX runtime stay intact.
# ==============================================================================

$ErrorActionPreference = "Continue"
$currentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = ([Security.Principal.WindowsPrincipal]$currentIdentity).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
$isSystem = ($currentIdentity.Name -eq 'NT AUTHORITY\SYSTEM')
if (-not $isAdmin -and -not $isSystem) {
    Write-Error '[Z-LAG] Administrator or SYSTEM privileges are required.'
    exit 1
}
$failures = New-Object 'System.Collections.Generic.List[string]'
# Save intent before mutation so subsequent runtime repair respects the selection,
# even if Windows refuses one of the packages. This is not a success marker.
$ZlagKey = 'HKLM:\SOFTWARE\Z-LAG-OS'
if (-not (Test-Path -LiteralPath $ZlagKey)) { New-Item -Path $ZlagKey -Force | Out-Null }
New-ItemProperty -Path $ZlagKey -Name StoreRemoved -Value 1 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
New-ItemProperty -Path $ZlagKey -Name StoreRemovalComplete -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
New-ItemProperty -Path $ZlagKey -Name StoreRemovalError -Value '' -PropertyType String -Force -ErrorAction Stop | Out-Null
Write-Output "[Z-LAG] Removing Microsoft Store..."

# --- 1. AppX removal for the Store packages ---
$StorePackages = @(
    'Microsoft.WindowsStore',
    'Microsoft.StorePurchaseApp',
    'Microsoft.Services.Store.Engagement'
)

# Defense-in-depth vendor guard (fixes: "NVIDIA App not working"): even though
# the list above is Microsoft-only, any future edit must never be able to
# pattern-match a GPU vendor package out of the machine.
function Test-ZLagProtectedVendor {
    param([object]$Pkg)
    $hay = ([string]$Pkg.PackageFullName + ' ' + [string]$Pkg.PackageFamilyName + ' ' + [string]$Pkg.Name + ' ' + [string]$Pkg.DisplayName + ' ' + [string]$Pkg.Publisher)
    return ($hay -match 'nvidia|amd|advanced micro devices|intel')
}

function Test-StorePackageRequest {
    param([object]$Pkg, [string]$Request)
    $values = @(
        [string]$Pkg.Name,
        [string]$Pkg.PackageFullName,
        [string]$Pkg.PackageFamilyName,
        [string]$Pkg.DisplayName,
        [string]$Pkg.PackageName
    )
    foreach ($value in $values) {
        if ($value -eq $Request -or $value -like "${Request}_*") { return $true }
    }
    return $false
}

function Test-StoreBundle {
    param([object]$Pkg)
    return ([string]$Pkg.IsBundle -eq 'True' -or [string]$Pkg.PackageType -eq 'Bundle')
}

function Get-StoreRemovalCandidates {
    param([object[]]$Packages, [string]$Request)
    $matches = @($Packages | Where-Object {
        (Test-StorePackageRequest -Pkg $_ -Request $Request) -and -not (Test-ZLagProtectedVendor -Pkg $_)
    })
    $bundles = @($matches | Where-Object { Test-StoreBundle -Pkg $_ })
    if ($bundles.Count -gt 0) { return $bundles }
    return $matches
}

# AppX deployment must be available while removing registered/provisioned apps.
foreach ($name in @('AppXSvc', 'ClipSVC', 'StateRepository')) {
    if (Get-Service -Name $name -ErrorAction SilentlyContinue) {
        & sc.exe config $name start= demand | Out-Null
    }
}
for ($pass = 1; $pass -le 2; $pass++) {
    Write-Output "[Z-LAG] Store package removal pass $pass of 2"
    try {
        $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop)
        $installed = @(Get-AppxPackage -AllUsers -PackageTypeFilter Bundle,Main,Framework -ErrorAction Stop)
    } catch {
        $message = "Cannot enumerate AppX packages on pass ${pass}: $($_.Exception.Message)"
        if ($pass -eq 2) {
            Set-ItemProperty -Path $ZlagKey -Name StoreRemovalError -Value $message -Type String -Force -ErrorAction SilentlyContinue
            Write-Error ("[Z-LAG] " + $message)
            exit 1
        }
        Write-Warning "[Z-LAG] $message; retrying with a fresh inventory"
        continue
    }
    foreach ($Pkg in $StorePackages) {
        Get-StoreRemovalCandidates -Packages $installed -Request $Pkg | ForEach-Object {
            try {
                Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction Stop | Out-Null
            } catch {
                $failures.Add("Could not remove $Pkg : $($_.Exception.Message)")
                Write-Warning ("[Z-LAG] Could not remove " + $Pkg + ': ' + $_.Exception.Message)
            }
        }
        $provisioned | Where-Object { (Test-StorePackageRequest -Pkg $_ -Request $Pkg) -and -not (Test-ZLagProtectedVendor -Pkg $_) } | ForEach-Object {
            try {
                Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -AllUsers -ErrorAction Stop | Out-Null
            } catch {
                $failures.Add("Could not deprovision $Pkg : $($_.Exception.Message)")
                Write-Warning ("[Z-LAG] Deprovision failed: " + $_.Exception.Message)
            }
        }
    }
}

# --- 2. Stop + disable the Store-only push installer ---
$StoreServices = @("PushToInstall")

foreach ($Svc in $StoreServices) {
    # Match only the base service or per-user instances, never unrelated prefixes.
    # Include templates: disabling just today's instance does not survive logon.
    $keys = @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction Stop |
        Where-Object { $_.PSChildName -eq $Svc -or $_.PSChildName -like "${Svc}_*" })
    foreach ($key in $keys) {
        $name = $key.PSChildName
        & sc.exe config $name start= disabled 2>$null | Out-Null
        try {
            Set-ItemProperty -LiteralPath $key.PSPath -Name Start -Value 4 -Type DWord -Force -ErrorAction Stop
        } catch {
            $failures.Add("Cannot disable $name : $($_.Exception.Message)")
        }
        if (Get-Service -Name $name -ErrorAction SilentlyContinue) {
            # sc stop does not block indefinitely on dependent services.
            & sc.exe stop $name 2>$null | Out-Null
        }
        if ((Get-ItemProperty -LiteralPath $key.PSPath -Name Start -ErrorAction SilentlyContinue).Start -ne 4) {
            $failures.Add("Startup verification failed: $name")
        }
    }
}

# --- 3. Store policies ---
$StorePolicyPath = "HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore"
if (-not (Test-Path $StorePolicyPath)) { New-Item -Path $StorePolicyPath -Force | Out-Null }
Set-ItemProperty -Path $StorePolicyPath -Name "RemoveWindowsStore" -Value 1 -Type DWord -Force
# Do NOT set DisableStoreApps=1 - that blocks ALL packaged apps and is the cause
# of "file system error (-2147416359)" on everything the toolbox installs.
Remove-ItemProperty -Path $StorePolicyPath -Name "DisableStoreApps" -ErrorAction SilentlyContinue

$PushInstallPath = "HKLM:\SOFTWARE\Policies\Microsoft\PushToInstall"
if (-not (Test-Path $PushInstallPath)) { New-Item -Path $PushInstallPath -Force | Out-Null }
Set-ItemProperty -Path $PushInstallPath -Name "DisablePushToInstall" -Value 1 -Type DWord -Force

# --- 4. Sideload policy stays ON so the toolbox can still install apps ---
$AppxPolicy = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\Appx"
if (-not (Test-Path $AppxPolicy)) { New-Item -Path $AppxPolicy -Force | Out-Null }
Set-ItemProperty -Path $AppxPolicy -Name "AllowAllTrustedApps" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $AppxPolicy -Name "AllowDevelopmentWithoutDevLicense" -Value 1 -Type DWord -Force

$DevUnlock = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock"
if (-not (Test-Path $DevUnlock)) { New-Item -Path $DevUnlock -Force | Out-Null }
Set-ItemProperty -Path $DevUnlock -Name "AllowAllTrustedApps" -Value 1 -Type DWord -Force
Set-ItemProperty -Path $DevUnlock -Name "AllowDevelopmentWithoutDevLicense" -Value 1 -Type DWord -Force

# --- 5. Confirm the removal intent for subsequent runtime repair ---
$ZlagKey = "HKLM:\SOFTWARE\Z-LAG-OS"
if (-not (Test-Path $ZlagKey)) { New-Item -Path $ZlagKey -Force | Out-Null }
New-ItemProperty -Path $ZlagKey -Name "StoreRemoved" -Value 1 -PropertyType DWord -Force | Out-Null
$markerCheck = (Get-ItemProperty -Path $ZlagKey -Name StoreRemoved -ErrorAction SilentlyContinue).StoreRemoved
Write-Output ("[Z-LAG] Store removal marker committed: " + $markerCheck)

# --- 6. Remove Store shortcuts ---
Get-ChildItem -Path "$env:ProgramData\Microsoft\Windows\Start Menu\Programs" -Filter "*Store*" -Recurse -ErrorAction SilentlyContinue |
    Remove-Item -Force -ErrorAction SilentlyContinue

# --- 7. Clear the Start Menu cache so the Store stops showing ghost tiles ---
try {
    & (Join-Path $PSScriptRoot "clear_start_menu_cache.ps1")
} catch {
    Write-Output "[Z-LAG] Start Menu cache clear failed (non-fatal)."
}

# Verify actual state, not just whether the removal commands were invoked.
$remaining = @()
$remainingProvisioned = @()
try {
    $installedAfter = @(Get-AppxPackage -AllUsers -PackageTypeFilter Bundle,Main,Framework -ErrorAction Stop)
    $provisionedAfter = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop)
    $remaining = @($installedAfter | Where-Object {
        $package = $_
        $match = $false
        foreach ($request in $StorePackages) {
            if (Test-StorePackageRequest -Pkg $package -Request $request) { $match = $true; break }
        }
        $match -and -not (Test-ZLagProtectedVendor -Pkg $package)
    })
    $remainingProvisioned = @($provisionedAfter | Where-Object {
        $package = $_
        $match = $false
        foreach ($request in $StorePackages) {
            if (Test-StorePackageRequest -Pkg $package -Request $request) { $match = $true; break }
        }
        $match -and -not (Test-ZLagProtectedVendor -Pkg $package)
    })
    foreach ($package in $remaining) { $failures.Add("Still registered: $($package.PackageFullName)") }
    foreach ($package in $remainingProvisioned) { $failures.Add("Still provisioned: $($package.PackageName)") }
    foreach ($Svc in $StoreServices) {
        Get-Service -ErrorAction Stop | Where-Object {
            ($_.Name -eq $Svc -or $_.Name -like "${Svc}_*") -and $_.Status -ne 'Stopped'
        } | ForEach-Object { $failures.Add("Service not stopped (reboot may be needed): $($_.Name)") }
    }
} catch {
    $failures.Add("Verification failed: $($_.Exception.Message)")
}

# A failed command can be transient when another removal already cleared the
# package. The fresh inventory above is authoritative: retain command errors
# only while a requested package remains, and always retain service or
# verification failures. This prevents a false nonzero completion marker.
$allFailures = $failures.ToArray()
$failures = New-Object 'System.Collections.Generic.List[string]'
foreach ($failure in $allFailures) {
    $packageAttempt = ($failure -like 'Could not remove*' -or $failure -like 'Could not deprovision*')
    if (-not $packageAttempt -or $remaining.Count -gt 0 -or $remainingProvisioned.Count -gt 0) {
        $failures.Add($failure)
    }
}
if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Warning "[Z-LAG] $_" }
    Set-ItemProperty -Path $ZlagKey -Name StoreRemovalError -Value ($failures.ToArray() -join '; ') -Type String -Force -ErrorAction SilentlyContinue
    Write-Error '[Z-LAG] Removal incomplete. Review warnings, reboot and retry; shell/runtime services are intentionally preserved.'
    exit 1
}
Set-ItemProperty -Path $ZlagKey -Name StoreRemovalError -Value '' -Type String -Force -ErrorAction SilentlyContinue
Set-ItemProperty -Path $ZlagKey -Name StoreRemovalComplete -Value 1 -Type DWord -Force -ErrorAction Stop
Write-Output '[Z-LAG] Selected packages removed and targeted services disabled; required Windows runtime preserved.'
exit 0
