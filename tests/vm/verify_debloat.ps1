# Post-playbook VM verification. Never run this on a production PC.
# The baseline and final inventories are independent of the installer's own
# success markers; the markers are required as an additional remove-mode gate.
param(
    [string]$Results = 'C:\zlagvm\results',
    [string]$RepoRoot = 'C:\zlagvm\repo',
    [string[]]$Options = @(),
    [switch]$Baseline,
    [switch]$CaptureStartMenu,
    [switch]$CaptureOnly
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
    $diagnosticPath = Join-Path $Results 'start-menu-windows.log'
    $typeLoaded = $false
    $diagnostics = @()
    try {
        if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
        Start-Sleep -Seconds 5

        # shell:startmenu opens Explorer's Start Menu folder, not the shell UI.
        # Inspect actual top-level windows so a cloaked Search or Explorer window
        # cannot be mistaken for Start merely because it has foreground focus.
        $source = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

public sealed class ZLagWindowState
{
    public IntPtr Handle;
    public string Process;
    public string Title;
    public string ClassName;
    public bool Visible;
    public bool Cloaked;
    public bool Iconic;
}

public static class ZLagStartMenu
{
    private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    private static List<ZLagWindowState> enumeratedWindows;

    [DllImport("user32.dll")]
    private static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);

    [DllImport("user32.dll", EntryPoint = "GetClassNameW", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr hWnd, System.Text.StringBuilder text, int maxCount);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool ShowWindow(IntPtr hWnd, int command);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll")]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("dwmapi.dll")]
    private static extern int DwmGetWindowAttribute(IntPtr hWnd, int attribute, out int value, int size);

    [DllImport("user32.dll", EntryPoint = "GetWindowTextLengthW", CharSet = CharSet.Unicode)]
    private static extern int GetWindowTextLength(IntPtr hWnd);

    [DllImport("user32.dll", EntryPoint = "GetWindowTextW", CharSet = CharSet.Unicode)]
    private static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder text, int maxCount);

    public static ZLagWindowState GetWindowState(IntPtr window)
    {
        ZLagWindowState state = new ZLagWindowState();
        state.Handle = window;
        state.Process = string.Empty;
        state.Title = string.Empty;
        state.ClassName = string.Empty;
        state.Visible = false;
        state.Cloaked = false;
        state.Iconic = false;
        if (window == IntPtr.Zero) { return state; }

        uint processId = 0;
        GetWindowThreadProcessId(window, out processId);
        if (processId != 0)
        {
            try { state.Process = Process.GetProcessById((int)processId).ProcessName; }
            catch { }
        }

        System.Text.StringBuilder className = new System.Text.StringBuilder(256);
        GetClassName(window, className, className.Capacity);
        state.ClassName = className.ToString();

        int length = GetWindowTextLength(window);
        if (length > 0)
        {
            System.Text.StringBuilder title = new System.Text.StringBuilder(length + 1);
            GetWindowText(window, title, title.Capacity);
            state.Title = title.ToString();
        }

        state.Visible = IsWindowVisible(window);
        state.Iconic = IsIconic(window);
        int cloaked = 0;
        int result = DwmGetWindowAttribute(window, 13, out cloaked, Marshal.SizeOf(typeof(int)));
        state.Cloaked = result == 0 && cloaked != 0;
        return state;
    }

    private static bool OnEnumWindow(IntPtr window, IntPtr lParam)
    {
        enumeratedWindows.Add(GetWindowState(window));
        return true;
    }

    public static ZLagWindowState[] GetWindows()
    {
        enumeratedWindows = new List<ZLagWindowState>();
        EnumWindows(OnEnumWindow, IntPtr.Zero);
        return enumeratedWindows.ToArray();
    }

    public static int MinimizeExplorerWindows()
    {
        int count = 0;
        foreach (ZLagWindowState window in GetWindows())
        {
            // Do not call Shell.Application.MinimizeAll here: it can minimize
            // the new Start window asynchronously and can block on Explorer.
            if (window.Process == "explorer" && window.Visible && !window.Iconic &&
                (window.ClassName == "CabinetWClass" || window.ClassName == "ExploreWClass"))
            {
                ShowWindow(window.Handle, 6); // SW_MINIMIZE
                count++;
            }
        }
        return count;
    }

    public static void MinimizeCaptureConsole()
    {
        uint currentProcess = (uint)Process.GetCurrentProcess().Id;
        foreach (ZLagWindowState window in GetWindows())
        {
            uint processId = 0;
            GetWindowThreadProcessId(window.Handle, out processId);
            bool ownConsole = processId == currentProcess && window.ClassName == "ConsoleWindowClass";
            bool powershellConsole = window.ClassName == "ConsoleWindowClass" &&
                window.Title.IndexOf("powershell.exe", StringComparison.OrdinalIgnoreCase) >= 0;
            if ((ownConsole || powershellConsole) && window.Visible && !window.Iconic)
            {
                ShowWindow(window.Handle, 6); // SW_MINIMIZE
            }
        }
    }

    public static bool ActivateWindow(IntPtr window)
    {
        if (window == IntPtr.Zero) { return false; }
        if (IsIconic(window)) { ShowWindow(window, 9); } // SW_RESTORE
        BringWindowToTop(window);
        return SetForegroundWindow(window);
    }

    public static void Dismiss()
    {
        const uint keyUp = 0x0002;
        keybd_event(0x1B, 0, 0, UIntPtr.Zero);       // Escape down
        System.Threading.Thread.Sleep(75);
        keybd_event(0x1B, 0, keyUp, UIntPtr.Zero);   // Escape up
    }

    public static void OpenStartWithControlEscape()
    {
        const uint keyUp = 0x0002;
        keybd_event(0x11, 0, 0, UIntPtr.Zero);       // Ctrl down
        System.Threading.Thread.Sleep(75);
        keybd_event(0x1B, 0, 0, UIntPtr.Zero);       // Escape down
        System.Threading.Thread.Sleep(75);
        keybd_event(0x1B, 0, keyUp, UIntPtr.Zero);   // Escape up
        System.Threading.Thread.Sleep(75);
        keybd_event(0x11, 0, keyUp, UIntPtr.Zero);   // Ctrl up
    }

    public static void OpenStartWithWindowsKey()
    {
        const uint extended = 0x0001;
        const uint keyUp = 0x0002;
        keybd_event(0x5B, 0, extended, UIntPtr.Zero);                   // Left Windows key down
        System.Threading.Thread.Sleep(100);
        keybd_event(0x5B, 0, extended | keyUp, UIntPtr.Zero);           // Left Windows key up
    }
}
'@
        Add-Type -TypeDefinition $source
        $typeLoaded = $true

        $uiaAvailable = $false
        $uiaError = 'not loaded'
        try {
            Add-Type -AssemblyName UIAutomationClient -ErrorAction Stop
            $uiaAvailable = $true
            $uiaError = ''
        } catch { $uiaError = $_.Exception.Message }

        function Get-StartMenuWindowState {
            return [ZLagStartMenu]::GetWindowState([ZLagStartMenu]::GetForegroundWindow())
        }

        function Get-StartMenuMarkers {
            param([IntPtr]$Handle)
            if (-not $uiaAvailable -or $Handle -eq [IntPtr]::Zero) { return @() }
            try {
                $element = [System.Windows.Automation.AutomationElement]::FromHandle($Handle)
                if ($null -eq $element) { return @() }
                $elements = @($element)
                $descendants = $element.FindAll(
                    [System.Windows.Automation.TreeScope]::Descendants,
                    [System.Windows.Automation.Condition]::TrueCondition)
                if ($null -ne $descendants) { $elements += @($descendants) }
                $markers = @()
                foreach ($item in $elements) {
                    if ($null -eq $item) { continue }
                    try {
                        $id = [string]$item.Current.AutomationId
                        $name = [string]$item.Current.Name
                        foreach ($marker in @('AllAppsGrid', 'StartMenuPinnedList', 'PinnedList', 'AppsList', 'TopLevelRoot', 'Start')) {
                            if ($id -eq $marker -or $name -eq $marker) { $markers += $marker }
                        }
                    } catch { }
                }
                return @($markers | Select-Object -Unique)
            } catch { return @() }
        }

        function Get-StartMenuMarkersForWindow {
            param([object]$Window)
            if (@('StartMenuExperienceHost', 'SearchHost', 'SearchApp') -notcontains $Window.Process) {
                return @()
            }
            return @(Get-StartMenuMarkers -Handle $Window.Handle)
        }

        function Test-StartMenuWindow {
            param([object]$State, [object[]]$Markers)
            $shellProcess = @('StartMenuExperienceHost', 'SearchHost', 'SearchApp') -contains $State.Process
            if (-not $shellProcess) { return $false }
            $visible = $State.Visible -and -not $State.Cloaked -and -not $State.Iconic
            if (-not $visible) { return $false }
            $shellClass = @('Windows.UI.Core.CoreWindow', 'SimpleWindow', 'DV2ControlHost') -contains $State.ClassName
            $structural = ($Markers -contains 'AllAppsGrid') -or
                ($Markers -contains 'StartMenuPinnedList') -or
                (($Markers -contains 'PinnedList') -and
                    (($Markers -contains 'AppsList') -or ($Markers -contains 'TopLevelRoot'))) -or
                (($Markers -contains 'AppsList') -and ($Markers -contains 'TopLevelRoot'))
            $hostWindow = $State.Process -eq 'StartMenuExperienceHost' -and ($shellClass -or $structural)
            $titleFallback = ($State.Process -eq 'SearchHost' -or $State.Process -eq 'SearchApp') -and
                $State.ClassName -eq 'Windows.UI.Core.CoreWindow' -and $State.Title -eq 'Start'
            $searchWindow = ($State.Process -eq 'SearchHost' -or $State.Process -eq 'SearchApp') -and
                ($titleFallback -or $structural)
            return ($hostWindow -or $searchWindow)
        }

        function Find-StartMenuWindow {
            $foreground = Get-StartMenuWindowState
            $foregroundMarkers = @()
            if (@('StartMenuExperienceHost', 'SearchHost', 'SearchApp') -contains $foreground.Process) {
                $foregroundMarkers = @(Get-StartMenuMarkers -Handle $foreground.Handle)
            }
            if (Test-StartMenuWindow -State $foreground -Markers $foregroundMarkers) {
                return [pscustomobject]@{ State = $foreground; Markers = $foregroundMarkers }
            }
            foreach ($window in [ZLagStartMenu]::GetWindows()) {
                if (-not $window.Visible -or $window.Cloaked -or $window.Iconic) { continue }
                if (@('StartMenuExperienceHost', 'SearchHost', 'SearchApp') -notcontains $window.Process) { continue }
                $markers = @(Get-StartMenuMarkers -Handle $window.Handle)
                if (Test-StartMenuWindow -State $window -Markers $markers) {
                    return [pscustomobject]@{ State = $window; Markers = $markers }
                }
            }
            return $null
        }

        function Get-WindowDiagnostics {
            param([string]$Label, [object[]]$Windows)
            $lines = @()
            foreach ($window in $Windows) {
                $markers = @()
                if (@('StartMenuExperienceHost', 'SearchHost', 'SearchApp') -contains $window.Process) {
                    $markers = @(Get-StartMenuMarkers -Handle $window.Handle)
                }
                $lines += ("{0} handle={1} process={2} class={3} title={4} visible={5} cloaked={6} iconic={7} markers={8}" -f
                    $Label, $window.Handle, $window.Process, $window.ClassName, $window.Title,
                    $window.Visible, $window.Cloaked, $window.Iconic, ($markers -join ','))
            }
            return $lines
        }

        # Hide the PowerShell console that hosts this capture. Otherwise its
        # maximized window receives the Start keystrokes and covers the screen.
        [ZLagStartMenu]::MinimizeCaptureConsole()
        Start-Sleep -Seconds 1
        # Minimize only Explorer document windows. The old Shell.Application
        # MinimizeAll call could hang or asynchronously minimize Start itself.
        [ZLagStartMenu]::Dismiss()
        [ZLagStartMenu]::MinimizeExplorerWindows() | Out-Null
        Start-Sleep -Seconds 1
        [ZLagStartMenu]::Dismiss()
        Start-Sleep -Seconds 1

        $candidate = Find-StartMenuWindow
        if ($null -eq $candidate) {
            [ZLagStartMenu]::OpenStartWithControlEscape()
            for ($attempt = 0; $attempt -lt 12 -and $null -eq $candidate; $attempt++) {
                Start-Sleep -Milliseconds 500
                $candidate = Find-StartMenuWindow
            }
        }
        if ($null -eq $candidate) {
            [ZLagStartMenu]::OpenStartWithWindowsKey()
            for ($attempt = 0; $attempt -lt 24 -and $null -eq $candidate; $attempt++) {
                Start-Sleep -Milliseconds 500
                $candidate = Find-StartMenuWindow
            }
        }

        # Activate a valid background Start window, then require it to remain
        # the foreground, visible, uncloaked, and non-minimized window.
        $startVisible = $false
        $state = Get-StartMenuWindowState
        $candidateHandle = [IntPtr]::Zero
        $candidateMarkers = @()
        for ($activation = 0; $activation -lt 3 -and -not $startVisible; $activation++) {
            if ($null -eq $candidate) { break }
            $candidateHandle = $candidate.State.Handle
            $candidateMarkers = @($candidate.Markers)
            [ZLagStartMenu]::ActivateWindow($candidateHandle) | Out-Null
            Start-Sleep -Milliseconds 500
            $state = Get-StartMenuWindowState
            $stateMarkers = @(Get-StartMenuMarkersForWindow -Window $state)
            $startVisible = (Test-StartMenuWindow -State $state -Markers $stateMarkers) -and
                ([ZLagStartMenu]::GetForegroundWindow() -eq $candidateHandle)
            if (-not $startVisible) { $candidate = Find-StartMenuWindow }
        }

        $allWindows = [ZLagStartMenu]::GetWindows()
        $diagnostics += @(Get-WindowDiagnostics -Label 'final' -Windows $allWindows)
        $diagnostics += "UIAutomationAvailable=$uiaAvailable UIAutomationError=$uiaError"
        $diagnostics | Set-Content -LiteralPath $diagnosticPath -Encoding UTF8

        # Do not capture an animation or a window that changed focus during
        # the render delay. Re-read identity after the screenshot as well.
        Start-Sleep -Milliseconds 750
        $stateBefore = Get-StartMenuWindowState
        $markersBefore = @(Get-StartMenuMarkersForWindow -Window $stateBefore)
        $visibleBefore = (Test-StartMenuWindow -State $stateBefore -Markers $markersBefore) -and
            ($candidateHandle -ne [IntPtr]::Zero) -and
            ([ZLagStartMenu]::GetForegroundWindow() -eq $candidateHandle)
        $hostRunning = [bool](Get-Process StartMenuExperienceHost -ErrorAction SilentlyContinue) -or
            [bool](Get-Process SearchHost -ErrorAction SilentlyContinue) -or
            [bool](Get-Process SearchApp -ErrorAction SilentlyContinue)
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
        $state = Get-StartMenuWindowState
        $stateMarkers = @(Get-StartMenuMarkersForWindow -Window $state)
        $startVisible = (Test-StartMenuWindow -State $state -Markers $stateMarkers) -and
            ($candidateHandle -ne [IntPtr]::Zero) -and
            ([ZLagStartMenu]::GetForegroundWindow() -eq $candidateHandle)
        $length = if (Test-Path -LiteralPath $path) { (Get-Item -LiteralPath $path).Length } else { 0 }
        $windowEvidence = "handle=$($state.Handle) process=$($state.Process) class=$($state.ClassName) title=$($state.Title) visible=$($state.Visible) cloaked=$($state.Cloaked) iconic=$($state.Iconic) markers=$($stateMarkers -join ',')"
        if ($hostRunning -and $visibleBefore -and $startVisible -and $length -gt 1000) {
            return "CAPTURED: $path bytes=$length host=$hostRunning $windowEvidence"
        }
        return "FAIL: Start menu was not visible, uncloaked, and foreground (host=$hostRunning beforeVisible=$visibleBefore $windowEvidence bytes=$length; diagnostics=$diagnosticPath)"
    } catch {
        return "FAIL: $($_.Exception.Message)"
    } finally {
        # Do not leave the menu open for the remaining visual tests. Search can
        # own the Windows 11 Start window, so dismiss and stop all shell hosts.
        if ($typeLoaded) { [ZLagStartMenu]::Dismiss() }
        foreach ($name in @('StartMenuExperienceHost', 'SearchApp', 'SearchHost')) {
            Get-Process $name -ErrorAction SilentlyContinue |
                Stop-Process -Force -ErrorAction SilentlyContinue
        }
        Start-Sleep -Seconds 2
    }
}

if ($CaptureOnly) {
    try {
        New-Item -ItemType Directory -Path $Results -Force | Out-Null
        $captureResult = Capture-StartMenu
        Write-Check 'startMenuScreenshot' $captureResult
        if ($captureResult -notlike 'CAPTURED*') { exit 1 }
        exit 0
    } catch {
        Write-Check 'startMenuScreenshot' "FAIL: $($_.Exception.Message)"
        exit 1
    }
}

try {
    New-Item -ItemType Directory -Path $Results -Force | Out-Null
    # Include Bundle parents; the default Main/Framework-only query can hide
    # the very package that -AllUsers removal must target on Windows 11.
    $installed = @(Get-AppxPackage -AllUsers -PackageTypeFilter Bundle,Main,Framework -ErrorAction Stop)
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
