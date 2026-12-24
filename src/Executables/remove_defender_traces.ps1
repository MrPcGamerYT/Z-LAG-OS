# Only for defender-disable: leave no visible trace of Microsoft Defender.
$ErrorActionPreference = 'SilentlyContinue'

# "Scan with Microsoft Defender" on files, folders and drives - remove it from
# every shell root so nothing resurfaces it (files, directories, the desktop /
# folder-background, drives, and the generic Folder/Unknown/AllFilesystemObjects types).
$clsid = '{09A47860-11B0-4DA5-AFA5-26D86198A780}'
$blocked = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked'
if (-not (Test-Path $blocked)) { New-Item -Path $blocked -Force | Out-Null }
New-ItemProperty -Path $blocked -Name $clsid -Value 'Z-LAG: Defender removed' -PropertyType String -Force | Out-Null
foreach ($root in @('*', 'AllFilesystemObjects', 'Unknown', 'Directory', 'Directory\Background', 'Drive', 'Folder')) {
    Remove-Item -LiteralPath "Registry::HKEY_CLASSES_ROOT\$root\shellex\ContextMenuHandlers\EPP" -Recurse -Force -ErrorAction SilentlyContinue
}

# The Windows Security app and its tray icon.
Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name SecurityHealth
Stop-Process -Name SecurityHealthSystray, SecHealthUI -Force
$store = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore'
foreach ($package in @(Get-AppxPackage -AllUsers -Name '*SecHealthUI*')) {
    # An inbox app can only be removed once Windows no longer treats it as one.
    New-Item -Path "$store\Deprovisioned\$($package.PackageFamilyName)" -Force | Out-Null
    Remove-Item -Path "$store\InboxApplications\$($package.PackageFullName)" -Force
    foreach ($user in $package.PackageUserInformation) {
        New-Item -Path "$store\EndOfLife\$($user.UserSecurityID.Sid)\$($package.PackageFullName)" -Force | Out-Null
        Remove-AppxPackage -Package $package.PackageFullName -User $user.UserSecurityID.Sid
    }
    New-Item -Path "$store\EndOfLife\S-1-5-18\$($package.PackageFullName)" -Force | Out-Null
    Remove-AppxPackage -Package $package.PackageFullName -AllUsers
}
exit 0
