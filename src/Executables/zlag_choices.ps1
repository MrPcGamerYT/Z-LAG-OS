# ==============================================================================
# Z-LAG OS - Installer choices: the single source of truth
# ------------------------------------------------------------------------------
# Every option the user picks is saved as a marker under HKLM:\SOFTWARE\Z-LAG-OS.
# Marker = 1 means "the user chose to remove/disable this". No marker = KEEP.
# (DesktopPc = 1 releases the services that only a laptop needs.)
#
# RULE: no script may stop, disable or delete something that belongs to a kept
# feature. Debloat passes dot-source this file and ask Test-ZLagServiceProtected
# before touching a service.
# ==============================================================================

$ErrorActionPreference = 'Continue'

$ZLagKey = 'HKLM:\SOFTWARE\Z-LAG-OS'
$ZLagSnapshotKey = 'HKLM:\SOFTWARE\Z-LAG-OS\ServiceSnapshot'

# marker -> services owned by that feature
$ZLagFeatureServices = [ordered]@{
    RemovePrinting       = @('Spooler', 'PrintNotify', 'PrintWorkflowUserSvc', 'PrintDeviceConfigurationService',
                             'PrintScanBrokerService', 'StiSvc', 'WiaRpc', 'Fax', 'fdPHost', 'FDResPub', 'SSDPSRV')
    DisableUpdates       = @('wuauserv', 'UsoSvc', 'WaaSMedicSvc')
    RemoveMsServices     = @('OneSyncSvc', 'UserDataSvc', 'UnistoreSvc', 'PimIndexMaintenanceSvc', 'MessagingService',
                             'CloudBackupRestoreSvc', 'MapsBroker', 'PhoneSvc', 'WalletService', 'lfsvc',
                             'CaptureService', 'NPSMSvc', 'UdkUserSvc', 'cbdhsvc', 'wisvc')
    RemoveXbox           = @('XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc')
    StoreRemoved         = @('PushToInstall')
    # Marker 1 = desktop. A laptop keeps fingerprint, camera and sensor services.
    DesktopPc            = @('WbioSrvc', 'FrameServer', 'FrameServerMonitor', 'SensorService',
                             'SensorDataService', 'SensrSvc')
    DisableNotifications = @('WpnService', 'WpnUserService')
    DisableRestore       = @('VSS', 'SwPrv', 'SDRSVC', 'wbengine', 'vds', 'smphost')
    DisableBluetooth     = @('bthserv', 'BTAGService', 'bthpriv', 'BluetoothUserService', 'BthAvctpSvc', 'bthHFSrv')
    DisableWifi          = @('WlanSvc', 'vwififlt', 'vwifibus', 'vwifimp')
}

# Never disabled by any debloat pass, whatever the user picked:
#   generic gaming services, app delivery, and services that the user's own
#   software needs (Office click-to-run, Hyper-V, WSL, Docker, Android emulators).
# GamingServices, GamingServicesNet and GameInputSvc stay preserved in every mode.
# Only Xbox/XBL services are owned by RemoveXbox and released by xbox-remove.
$ZLagAlwaysKeptServices = @(
    'GamingServices', 'GamingServicesNet', 'GameInputSvc',
    'InstallService', 'DoSvc', 'BITS', 'wlidsvc', 'TokenBroker',
    'ClickToRunSvc', 'vmcompute', 'vmms', 'HvHost', 'hns', 'LxssManager', 'WslService',
    'LxssManagerUser', 'P9RdrService'
)

function Test-ZLagChoice {
    param([Parameter(Mandatory = $true)][string]$Marker)
    $item = Get-ItemProperty -Path $ZLagKey -Name $Marker -ErrorAction SilentlyContinue
    return [bool]($item -and $item.$Marker -eq 1)
}

# Per-user service instances end in an underscore + hex LUID (Spooler -> Spooler,
# PrintWorkflowUserSvc_4a1f2 -> PrintWorkflowUserSvc).
function Get-ZLagServiceFamily {
    param([string]$Name)
    return ($Name -replace '_[0-9A-Fa-f]{4,}$', '')
}

function Test-ZLagServiceProtected {
    param([Parameter(Mandatory = $true)][string]$Name)
    $family = Get-ZLagServiceFamily -Name $Name
    if ($ZLagAlwaysKeptServices -contains $family) { return $true }
    foreach ($marker in $ZLagFeatureServices.Keys) {
        if ($ZLagFeatureServices[$marker] -contains $family) {
            return (-not (Test-ZLagChoice -Marker $marker))
        }
    }
    return $false
}

# Processes that may only be closed when the matching removal was chosen.
function Get-ZLagRemovableProcesses {
    # Edge and WebView2 are always removed by this playbook.
    $names = @('msedge', 'msedgewebview2', 'MicrosoftEdgeUpdate', 'Win32WebViewHost')
    if (Test-ZLagChoice 'RemoveMsServices') {
        $names += @('OneDrive', 'Teams', 'ms-teams', 'SkypeBackgroundHost', 'YourPhone', 'PhoneExperienceHost',
                    'CrossDevice', 'Widgets', 'WidgetService', 'Copilot', 'Recall', 'Cortana', 'Clipchamp',
                    'PowerAutomate', 'DevHome')
    }
    if (Test-ZLagChoice 'DefenderRemoved') { $names += 'SecurityHealthSystray' }
    return $names
}

# Record how each owned service was configured before the playbook changed it.
function Save-ZLagServiceSnapshot {
    New-Item -Path $ZLagSnapshotKey -Force -ErrorAction SilentlyContinue | Out-Null
    $owned = @($ZLagAlwaysKeptServices)
    foreach ($marker in $ZLagFeatureServices.Keys) { $owned += $ZLagFeatureServices[$marker] }
    foreach ($key in (Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction SilentlyContinue)) {
        if ($owned -notcontains (Get-ZLagServiceFamily -Name $key.PSChildName)) { continue }
        $start = (Get-ItemProperty -LiteralPath $key.PSPath -Name Start -ErrorAction SilentlyContinue).Start
        if ($null -ne $start) {
            New-ItemProperty -Path $ZLagSnapshotKey -Name $key.PSChildName -Value ([int]$start) -PropertyType DWord -Force | Out-Null
        }
    }
}
