# CI/test VM only: verify the static Shell menus through IContextMenu.
# This is intentionally read-only with respect to the registered commands.
$ErrorActionPreference = 'Stop'
if ($env:OS -ne 'Windows_NT') { throw 'This test must run on Windows.' }
if ($env:GITHUB_ACTIONS -ne 'true' -and -not $env:ZLAG_VM) {
    throw 'This test only runs on a GitHub Actions runner or test VM.'
}

# The playbook uses the classic menu so static Shell verbs are visible on Win11.
$classic = 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
New-Item -Path $classic -Force -ErrorAction Stop | Out-Null
Set-ItemProperty -Path $classic -Name '(default)' -Value '' -Type String -Force -ErrorAction Stop

# Compare the custom registration with the Shell's own CommandStore verbs. This
# is diagnostic output only; it does not alter any registration.
$commandStoreRoot = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\CommandStore\shell'
Get-ChildItem -LiteralPath $commandStoreRoot -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -like 'Windows.*' } |
    Select-Object -First 20 |
    ForEach-Object {
        $properties = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
        $default = $properties.PSObject.Properties['(default)']
        Write-Host ("COMMANDSTORE name={0} default={1} muiverb={2} model={3} implied={4}" -f $_.PSChildName, $(if ($default) { $default.Value } else { '' }), $properties.MUIVerb, $properties.MultiSelectModel, $properties.ImpliedSelectionModel)
    }

# Read exact values through the registry API as well; PowerShell's formatted
# property view does not always expose the registry default consistently.
$knownVerbs = @('Windows.delete', 'Windows.properties', 'Windows.rename', 'Windows.cut', 'Windows.copy', 'Windows.paste', 'Windows.selectall', 'Windows.selectnone', 'Windows.invertselection')
foreach ($verb in $knownVerbs) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\CommandStore\shell\' + $verb, $false)
    if ($null -ne $key) {
        try {
            $command = $key.OpenSubKey('command', $false)
            $commandValue = if ($null -eq $command) { '' } else { [string]$command.GetValue('', '') }
            if ($null -ne $command) { $command.Close() }
            Write-Host ("EXACT verb={0} default={1} muiverb={2} model={3} implied={4} command={5}" -f $verb, [string]$key.GetValue('', ''), [string]$key.GetValue('MUIVerb', ''), [string]$key.GetValue('MultiSelectModel', ''), [string]$key.GetValue('ImpliedSelectionModel', ''), $commandValue)
        } finally { $key.Close() }
    } else {
        Write-Host ("EXACT verb={0} exists=False" -f $verb)
    }
}
foreach ($root in @('HKLM:\SOFTWARE\Classes\Directory\Background\shell', 'HKLM:\SOFTWARE\Classes\DesktopBackground\shell')) {
    Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue | ForEach-Object {
        $properties = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
        if ($properties.SubCommands) {
            Write-Host ("CASCADE root={0} name={1} subcommands={2}" -f $root, $_.PSChildName, $properties.SubCommands)
        }
    }
}

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace ZLag {
    [ComImport, Guid("000214E6-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IShellFolder {
        [PreserveSig] int ParseDisplayName(IntPtr hwnd, IntPtr pbc, [MarshalAs(UnmanagedType.LPWStr)] string name, ref uint eaten, out IntPtr pidl, ref uint attributes);
        [PreserveSig] int EnumObjects(IntPtr hwnd, uint flags, out IntPtr enumerator);
        [PreserveSig] int BindToObject(IntPtr pidl, IntPtr pbc, ref Guid riid, out IntPtr value);
        [PreserveSig] int BindToStorage(IntPtr pidl, IntPtr pbc, ref Guid riid, out IntPtr value);
        [PreserveSig] int CompareIDs(IntPtr lParam, IntPtr pidl1, IntPtr pidl2);
        [PreserveSig] int CreateViewObject(IntPtr hwnd, ref Guid riid, out IntPtr value);
        [PreserveSig] int GetAttributesOf(uint count, [MarshalAs(UnmanagedType.LPArray)] IntPtr[] pidls, ref uint attributes);
        [PreserveSig] int GetUIObjectOf(IntPtr hwnd, uint count, [MarshalAs(UnmanagedType.LPArray)] IntPtr[] pidls, ref Guid riid, IntPtr reserved, out IntPtr value);
        [PreserveSig] int GetDisplayNameOf(IntPtr pidl, uint flags, IntPtr name);
        [PreserveSig] int SetNameOf(IntPtr hwnd, IntPtr pidl, [MarshalAs(UnmanagedType.LPWStr)] string name, uint flags, out IntPtr result);
    }

    [ComImport, Guid("000214E4-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IContextMenu {
        [PreserveSig] int QueryContextMenu(IntPtr menu, uint index, uint first, uint last, uint flags);
        [PreserveSig] int InvokeCommand(IntPtr info);
        [PreserveSig] int GetCommandString(uint id, uint flags, IntPtr reserved, IntPtr name, uint length);
    }

    [ComImport, Guid("000214F4-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IContextMenu2 {
        [PreserveSig] int QueryContextMenu(IntPtr menu, uint index, uint first, uint last, uint flags);
        [PreserveSig] int InvokeCommand(IntPtr info);
        [PreserveSig] int GetCommandString(uint id, uint flags, IntPtr reserved, IntPtr name, uint length);
        [PreserveSig] int HandleMenuMsg(uint message, IntPtr wParam, IntPtr lParam);
    }

    [ComImport, Guid("bcfce0a0-ec17-11d0-8d10-00a0c90f2719"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IContextMenu3 {
        [PreserveSig] int QueryContextMenu(IntPtr menu, uint index, uint first, uint last, uint flags);
        [PreserveSig] int InvokeCommand(IntPtr info);
        [PreserveSig] int GetCommandString(uint id, uint flags, IntPtr reserved, IntPtr name, uint length);
        [PreserveSig] int HandleMenuMsg(uint message, IntPtr wParam, IntPtr lParam);
        [PreserveSig] int HandleMenuMsg2(uint message, IntPtr wParam, IntPtr lParam, ref IntPtr result);
    }

    [ComImport, Guid("FC4801A3-2BA9-11CF-A229-00AA003D7352"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IObjectWithSite {
        [PreserveSig] int SetSite(IntPtr site);
        [PreserveSig] int GetSite(ref Guid riid, out IntPtr site);
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DEFCONTEXTMENU {
        public IntPtr hwnd;
        public IntPtr pcmcb;
        public IntPtr pidlFolder;
        public IntPtr psf;
        public uint cidl;
        public IntPtr apidl;
        public IntPtr punkAssociationInfo;
        public uint cKeys;
        public IntPtr aKeys;
    }

    public static class ContextMenuShell {
        private const uint KeyRead = 0x20019;
        private static readonly IntPtr HkeyClassesRoot = new IntPtr(unchecked((int)0x80000000));

        [DllImport("shell32.dll")] private static extern int SHGetDesktopFolder(out IntPtr folder);
        [DllImport("shell32.dll")] private static extern int SHCreateDefaultContextMenu(ref DEFCONTEXTMENU data, ref Guid riid, out IntPtr value);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode)]
        private static extern int RegOpenKeyEx(IntPtr key, string subkey, uint options, uint access, out IntPtr result);
        [DllImport("advapi32.dll")] private static extern int RegCloseKey(IntPtr key);
        [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] private static extern IntPtr CreatePopupMenu();
        [DllImport("user32.dll")] private static extern bool DestroyMenu(IntPtr menu);
        [DllImport("user32.dll")] private static extern int GetMenuItemCount(IntPtr menu);
        [DllImport("user32.dll")] private static extern IntPtr GetSubMenu(IntPtr menu, uint position);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetMenuString(IntPtr menu, uint id, StringBuilder text, int capacity, uint flags);

        private static void NotifyMenu(IntPtr submenu, int position, IContextMenu2 context2, IContextMenu3 context3) {
            const uint WmInitMenuPopup = 0x0117;
            IntPtr result = IntPtr.Zero;
            // WM_INITMENUPOPUP: LOWORD = item position; HIWORD = 0 for a
            // context menu (1 indicates the window/system menu).
            IntPtr lParam = new IntPtr(position);
            if (context3 != null) {
                int hr = context3.HandleMenuMsg2(WmInitMenuPopup, submenu, lParam, ref result);
                Console.WriteLine("DEBUG notify3 submenu=" + submenu + " position=" + position + " hr=0x" + hr.ToString("X8"));
            } else if (context2 != null) {
                int hr = context2.HandleMenuMsg(WmInitMenuPopup, submenu, lParam);
                Console.WriteLine("DEBUG notify2 submenu=" + submenu + " position=" + position + " hr=0x" + hr.ToString("X8"));
            }
        }

        private static void ReadMenu(IntPtr menu, int depth, List<string> output, IContextMenu2 context2, IContextMenu3 context3) {
            int count = GetMenuItemCount(menu);
            if (count < 0) { throw new InvalidOperationException("GetMenuItemCount failed"); }
            for (uint i = 0; i < (uint)count; i++) {
                var text = new StringBuilder(512);
                GetMenuString(menu, i, text, text.Capacity, 0x400); // MF_BYPOSITION
                string caption = text.ToString().Trim();
                if (caption.Length > 0) { output.Add(depth + "|" + caption); }
                IntPtr submenu = GetSubMenu(menu, i);
                int before = submenu == IntPtr.Zero ? -1 : GetMenuItemCount(submenu);
                output.Add("D|caption=" + caption + "|submenu=" + submenu + "|before=" + before);
                if (submenu != IntPtr.Zero) {
                    NotifyMenu(submenu, (int)i, context2, context3);
                    output.Add("D|after=" + GetMenuItemCount(submenu));
                    ReadMenu(submenu, depth + 1, output, context2, context3);
                }
            }
        }

        private static string[] ReadContextMenu(IntPtr contextPointer) {
            IntPtr menu = IntPtr.Zero;
            IntPtr context2Pointer = IntPtr.Zero;
            IntPtr context3Pointer = IntPtr.Zero;
            var output = new List<string>();
            try {
                var context = (IContextMenu)Marshal.GetObjectForIUnknown(contextPointer);
                IContextMenu2 context2 = null;
                IContextMenu3 context3 = null;
                Guid iid2 = new Guid("000214F4-0000-0000-C000-000000000046");
                Guid iid3 = new Guid("BCFCE0A0-EC17-11D0-8D10-00A0C90F2719");
                int hr2 = Marshal.QueryInterface(contextPointer, ref iid2, out context2Pointer);
                int hr3 = Marshal.QueryInterface(contextPointer, ref iid3, out context3Pointer);
                if (hr2 >= 0) { context2 = (IContextMenu2)Marshal.GetObjectForIUnknown(context2Pointer); }
                if (hr3 >= 0) { context3 = (IContextMenu3)Marshal.GetObjectForIUnknown(context3Pointer); }
                output.Add("D|query2=0x" + hr2.ToString("X8") + "|query3=0x" + hr3.ToString("X8"));

                menu = CreatePopupMenu();
                if (menu == IntPtr.Zero) { throw new InvalidOperationException("CreatePopupMenu failed"); }
                // Use the newest available QueryContextMenu interface. CMF_NORMAL
                // is the standard context-menu host mode; submenu messages are
                // forwarded only for actual popup handles below.
                int inserted;
                if (context3 != null) {
                    inserted = context3.QueryContextMenu(menu, 0, 1, 0x7fff, 0);
                } else if (context2 != null) {
                    inserted = context2.QueryContextMenu(menu, 0, 1, 0x7fff, 0);
                } else {
                    inserted = context.QueryContextMenu(menu, 0, 1, 0x7fff, 0);
                }
                if (inserted < 0) { throw new InvalidOperationException("QueryContextMenu failed: 0x" + inserted.ToString("X8")); }
                output.Add("D|inserted=" + inserted + "|begin");
                ReadMenu(menu, 0, output, context2, context3);
                return output.ToArray();
            } finally {
                if (menu != IntPtr.Zero) { DestroyMenu(menu); }
                if (context3Pointer != IntPtr.Zero) { Marshal.Release(context3Pointer); }
                if (context2Pointer != IntPtr.Zero) { Marshal.Release(context2Pointer); }
            }
        }

        private static IntPtr GetExplorerServiceProvider(object browser) {
            if (browser == null) { throw new ArgumentNullException("browser"); }
            IntPtr browserUnknown = Marshal.GetIUnknownForObject(browser);
            try {
                Guid iid = new Guid("6D5140C1-7436-11CE-8034-00AA006009FA");
                IntPtr site;
                int hr = Marshal.QueryInterface(browserUnknown, ref iid, out site);
                if (hr < 0) { throw new InvalidOperationException("Explorer browser does not provide IServiceProvider: 0x" + hr.ToString("X8")); }
                return site;
            } finally {
                Marshal.Release(browserUnknown);
            }
        }

        private static string[] QueryBackground(IntPtr folderPointer, IntPtr folderPidl, string[] associations, object browser) {
            IntPtr contextPointer = IntPtr.Zero;
            IntPtr keysPointer = IntPtr.Zero;
            IntPtr sitePointer = IntPtr.Zero;
            IntPtr siteMenuPointer = IntPtr.Zero;
            IObjectWithSite siteMenu = null;
            var associationKeys = new List<IntPtr>();
            try {
                // Background registry verbs ask their host site for IFolderView
                // when a cascade is initialized. Use the real Explorer site;
                // without it Windows can empty an otherwise valid submenu.
                sitePointer = GetExplorerServiceProvider(browser);
                // A background menu is associated with its class keys, not merely
                // with the folder object. Desktop Shell hosts include both the
                // DesktopBackground and Directory\\Background associations.
                foreach (string association in associations) {
                    IntPtr associationKey;
                    int keyResult = RegOpenKeyEx(HkeyClassesRoot, association, 0, KeyRead, out associationKey);
                    if (keyResult != 0) { throw new InvalidOperationException("RegOpenKeyEx(" + association + ") failed: " + keyResult); }
                    associationKeys.Add(associationKey);
                }
                keysPointer = Marshal.AllocCoTaskMem(IntPtr.Size * associationKeys.Count);
                for (int i = 0; i < associationKeys.Count; i++) {
                    Marshal.WriteIntPtr(keysPointer, i * IntPtr.Size, associationKeys[i]);
                }

                // Build the same default composite used by Shell hosts. A plain
                // CreateViewObject does not provide all registry-verb routing.
                DEFCONTEXTMENU data = new DEFCONTEXTMENU();
                data.hwnd = GetForegroundWindow();
                data.pidlFolder = folderPidl;
                data.psf = folderPointer;
                data.cidl = 0;
                data.apidl = IntPtr.Zero;
                data.punkAssociationInfo = IntPtr.Zero;
                data.cKeys = (uint)associationKeys.Count;
                data.aKeys = keysPointer;
                Guid iid = new Guid("BCFCE0A0-EC17-11D0-8D10-00A0C90F2719");
                int hr = SHCreateDefaultContextMenu(ref data, ref iid, out contextPointer);
                if (hr < 0) { throw new InvalidOperationException("SHCreateDefaultContextMenu(" + string.Join(",", associations) + ") failed: 0x" + hr.ToString("X8")); }
                Guid siteInterface = new Guid("FC4801A3-2BA9-11CF-A229-00AA003D7352");
                int siteQuery = Marshal.QueryInterface(contextPointer, ref siteInterface, out siteMenuPointer);
                if (siteQuery >= 0) {
                    siteMenu = (IObjectWithSite)Marshal.GetObjectForIUnknown(siteMenuPointer);
                    int siteSet = siteMenu.SetSite(sitePointer);
                    Console.WriteLine("DEBUG explorer site query=0x" + siteQuery.ToString("X8") + " set=0x" + siteSet.ToString("X8"));
                } else {
                    Console.WriteLine("DEBUG explorer site query=0x" + siteQuery.ToString("X8"));
                }
                return ReadContextMenu(contextPointer);
            } finally {
                if (siteMenu != null) {
                    try { siteMenu.SetSite(IntPtr.Zero); } catch { }
                }
                if (siteMenuPointer != IntPtr.Zero) { Marshal.Release(siteMenuPointer); }
                if (sitePointer != IntPtr.Zero) { Marshal.Release(sitePointer); }
                if (contextPointer != IntPtr.Zero) { Marshal.Release(contextPointer); }
                if (keysPointer != IntPtr.Zero) { Marshal.FreeCoTaskMem(keysPointer); }
                foreach (IntPtr associationKey in associationKeys) { RegCloseKey(associationKey); }
            }
        }

        public static string[] GetDesktopMenu(object browser) {
            IntPtr desktopPointer = IntPtr.Zero;
            try {
                int hr = SHGetDesktopFolder(out desktopPointer);
                if (hr < 0) { throw new InvalidOperationException("SHGetDesktopFolder failed: 0x" + hr.ToString("X8")); }
                return QueryBackground(desktopPointer, IntPtr.Zero, new[] { "DesktopBackground", @"Directory\Background" }, browser);
            } finally {
                if (desktopPointer != IntPtr.Zero) { Marshal.Release(desktopPointer); }
            }
        }

        public static string[] GetFolderMenu(string path, object browser) {
            IntPtr desktopPointer = IntPtr.Zero;
            IntPtr folderPointer = IntPtr.Zero;
            IntPtr folderPidl = IntPtr.Zero;
            try {
                int hr = SHGetDesktopFolder(out desktopPointer);
                if (hr < 0) { throw new InvalidOperationException("SHGetDesktopFolder failed: 0x" + hr.ToString("X8")); }
                var desktop = (IShellFolder)Marshal.GetObjectForIUnknown(desktopPointer);
                uint eaten = 0;
                uint attributes = 0;
                hr = desktop.ParseDisplayName(IntPtr.Zero, IntPtr.Zero, path, ref eaten, out folderPidl, ref attributes);
                if (hr < 0) { throw new InvalidOperationException("ParseDisplayName failed: 0x" + hr.ToString("X8")); }
                Guid shellFolder = new Guid("000214E6-0000-0000-C000-000000000046");
                hr = desktop.BindToObject(folderPidl, IntPtr.Zero, ref shellFolder, out folderPointer);
                if (hr < 0) { throw new InvalidOperationException("BindToObject failed: 0x" + hr.ToString("X8")); }
                return QueryBackground(folderPointer, folderPidl, new[] { @"Directory\Background" }, browser);
            } finally {
                if (folderPidl != IntPtr.Zero) { Marshal.FreeCoTaskMem(folderPidl); }
                if (folderPointer != IntPtr.Zero) { Marshal.Release(folderPointer); }
                if (desktopPointer != IntPtr.Zero) { Marshal.Release(desktopPointer); }
            }
        }
    }
}
'@

function Get-ExplorerBrowser {
    $shell = New-Object -ComObject Shell.Application
    $browser = $null
    foreach ($window in $shell.Windows()) {
        try {
            if ($window.LocationURL -like 'file:*') { $browser = $window; break }
        } catch { }
    }
    if ($null -eq $browser) {
        Start-Process explorer.exe -ArgumentList $env:SystemRoot
        Start-Sleep -Seconds 4
        foreach ($window in $shell.Windows()) {
            try {
                if ($window.LocationURL -like 'file:*') { $browser = $window; break }
            } catch { }
        }
    }
    if ($null -eq $browser) { throw 'No File Explorer browser is available to supply the background menu site.' }
    return ,$browser
}

$explorerBrowser = Get-ExplorerBrowser

$expectedLabels = @(
    'GAME BOOST (One-Click)',
    'RAM Trim / Clean',
    'Clear Standby Memory',
    'Temp Clean',
    'Recycle Bin Clean',
    'Flush DNS Cache',
    'Ping / Latency Test',
    'Activate Max FPS Power Plan',
    'System Info (Gamer View)',
    'Restart Explorer',
    'Sound Manager (Classic)',
    'Volume Mixer (Classic)'
)

function Assert-ShellMenu {
    param([string]$Name, [string[]]$Items)
    Write-Host ("::{0}::{1} menu: {2}" -f 'notice', $Name, ($Items -join ' | '))
    $parents = @($Items | Where-Object { $_ -eq '0|Z LAG TOOLBOX' })
    if ($parents.Count -ne 1) { throw "$Name menu must contain exactly one Z LAG TOOLBOX parent; found $($parents.Count)." }
    $childLabels = @($Items | Where-Object { $_ -match '^[1-9]\|' } | ForEach-Object { $_.Substring(2) })
    $missing = @($expectedLabels | Where-Object { $childLabels -notcontains $_ })
    if ($missing.Count -gt 0) { throw "$Name submenu is missing: $($missing -join ', ')" }
}

$desktopItems = @([ZLag.ContextMenuShell]::GetDesktopMenu($explorerBrowser))
Assert-ShellMenu -Name 'desktop' -Items $desktopItems
$folderItems = @([ZLag.ContextMenuShell]::GetFolderMenu($env:SystemRoot, $explorerBrowser))
Assert-ShellMenu -Name 'folder background' -Items $folderItems
Write-Host '::notice::Z LAG TOOLBOX Shell menu and all 12 submenu commands verified.'
