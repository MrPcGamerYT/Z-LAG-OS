# Z LAG Dock

Neon taskbar, Windows 10 Start menu, notifications and File Explorer look for
Windows 10 and 11. Used by the Z LAG OS playbook.

## Install
Run `ZLagDockSetup.exe` (build it with `build-setup.ps1`), or:

Open PowerShell as administrator in the unzipped folder:

    powershell -ExecutionPolicy Bypass -File .\install.ps1

Use `-NoExplorer` or `-NoDock` to install only one part. Settings and Uninstall
are in Control Panel > Appearance and Personalization > Z LAG Dock.

## Release
Push a tag such as `v1.0.0`. GitHub Actions builds the program and publishes
`ZLagDock.zip` with its SHA-256 file.
