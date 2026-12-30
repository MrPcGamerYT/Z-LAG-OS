# Runs the real ownership logic with simulated installer choices. Reads nothing
# from and writes nothing to the machine.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'src/Executables/zlag_choices.ps1')

$script:chosen = @()
function Test-ZLagChoice { param([string]$Marker) return ($script:chosen -contains $Marker) }
function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw $Message } }

# Nothing chosen: every feature service is protected.
foreach ($marker in $ZLagFeatureServices.Keys) {
    foreach ($name in $ZLagFeatureServices[$marker]) {
        Assert-True (Test-ZLagServiceProtected -Name $name) "$name must be kept by default"
    }
}
$edgeProcesses = @('msedge', 'msedgewebview2', 'MicrosoftEdgeUpdate', 'Win32WebViewHost')
$others = @(Get-ZLagRemovableProcesses | Where-Object { $edgeProcesses -notcontains $_ })
Assert-True ($others.Count -eq 0) 'Only Edge processes may be closed when nothing was chosen'

# Each choice releases its own services and nobody else's.
foreach ($selected in $ZLagFeatureServices.Keys) {
    $script:chosen = @($selected)
    foreach ($marker in $ZLagFeatureServices.Keys) {
        foreach ($name in $ZLagFeatureServices[$marker]) {
            $protected = Test-ZLagServiceProtected -Name $name
            Assert-True ($protected -eq ($marker -ne $selected)) "$selected changed the protection of $name"
        }
    }
}

# Everything chosen: only RemoveXbox releases gaming/Xbox services. All
# unrelated user-software and runtime services remain protected.
$script:chosen = @($ZLagFeatureServices.Keys)
foreach ($name in $ZLagFeatureServices['RemoveXbox']) {
    Assert-True (-not (Test-ZLagServiceProtected -Name $name)) "$name must be removable when RemoveXbox is selected"
}
foreach ($name in @('GamingServices', 'GamingServicesNet', 'GameInputSvc', 'InstallService', 'wlidsvc', 'TokenBroker', 'ClickToRunSvc', 'WslService', 'vmms')) {
    Assert-True (Test-ZLagServiceProtected -Name $name) "$name must always be preserved"
}
Assert-True (-not (Test-ZLagServiceProtected -Name 'PrintWorkflowUserSvc_4a1f2')) 'Per-user instances must follow their feature'
$script:chosen = @()
Assert-True (Test-ZLagServiceProtected -Name 'PrintWorkflowUserSvc_4a1f2') 'Kept per-user instances must be protected'
Assert-True (-not (Test-ZLagServiceProtected -Name 'DiagTrack')) 'Telemetry is not an optional feature'

Write-Host 'PASS: installer choices protect exactly what the user kept.'
