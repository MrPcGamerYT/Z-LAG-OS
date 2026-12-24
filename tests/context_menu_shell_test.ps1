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
        [PreserveSig] int CreateViewObject(IntPtr hwnd, Guid riid, out IntPtr value);
        [PreserveSig] int GetAttributesOf(uint count, [MarshalAs(UnmanagedType.LPArray)] IntPtr[] pidls, ref uint attributes);
        [PreserveSig] int GetUIObjectOf(IntPtr hwnd, uint count, [MarshalAs(UnmanagedType.LPArray)] IntPtr[] pidls, ref Guid riid, IntPtr reserved, out IntPtr value);
        [PreserveSig] int GetDisplayNameOf(IntPtr pidl, uint flags, IntPtr name);
        [PreserveSig] int SetNameOf(IntPtr hwnd, IntPtr pidl, [MarshalAs(UnmanagedType.LPWStr)] string name, uint flags, out IntPtr result);
    }

    [ComImport, Guid("000214F4-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IContextMenu {
        [PreserveSig] int QueryContextMenu(IntPtr menu, uint index, uint first, uint last, uint flags);
        [PreserveSig] int InvokeCommand(IntPtr info);
        [PreserveSig] int GetCommandString(uint id, uint flags, IntPtr reserved, IntPtr name, uint length);
    }

    public static class ContextMenuShell {
        [DllImport("shell32.dll")] private static extern int SHGetDesktopFolder(out IntPtr folder);
        [DllImport("user32.dll")] private static extern IntPtr CreatePopupMenu();
        [DllImport("user32.dll")] private static extern bool DestroyMenu(IntPtr menu);
        [DllImport("user32.dll")] private static extern int GetMenuItemCount(IntPtr menu);
        [DllImport("user32.dll")] private static extern IntPtr GetSubMenu(IntPtr menu, uint position);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetMenuString(IntPtr menu, uint id, StringBuilder text, int capacity, uint flags);

        private static void ReadMenu(IntPtr menu, int depth, List<string> output) {
            int count = GetMenuItemCount(menu);
            if (count < 0) { throw new InvalidOperationException("GetMenuItemCount failed"); }
            for (uint i = 0; i < (uint)count; i++) {
                var text = new StringBuilder(512);
                GetMenuString(menu, i, text, text.Capacity, 0x400); // MF_BYPOSITION
                string caption = text.ToString().Trim();
                if (caption.Length == 0) { continue; }
                output.Add(depth + "|" + caption);
                IntPtr submenu = GetSubMenu(menu, i);
                if (submenu != IntPtr.Zero) { ReadMenu(submenu, depth + 1, output); }
            }
        }

        private static string[] Query(IShellFolder folder) {
            Guid iid = new Guid("000214F4-0000-0000-C000-000000000046");
            IntPtr contextPointer = IntPtr.Zero;
            IntPtr menu = IntPtr.Zero;
            try {
                // Zero selected items requests the folder/background menu.
                int hr = folder.GetUIObjectOf(IntPtr.Zero, 0, null, ref iid, IntPtr.Zero, out contextPointer);
                if (hr < 0) { throw new InvalidOperationException("GetUIObjectOf failed: 0x" + hr.ToString("X8")); }
                var context = (IContextMenu)Marshal.GetObjectForIUnknown(contextPointer);
                menu = CreatePopupMenu();
                if (menu == IntPtr.Zero) { throw new InvalidOperationException("CreatePopupMenu failed"); }
                int inserted = context.QueryContextMenu(menu, 0, 1, 0x7fff, 0);
                if (inserted < 0) { throw new InvalidOperationException("QueryContextMenu failed"); }
                var output = new List<string>();
                ReadMenu(menu, 0, output);
                return output.ToArray();
            } finally {
                if (menu != IntPtr.Zero) { DestroyMenu(menu); }
                if (contextPointer != IntPtr.Zero) { Marshal.Release(contextPointer); }
            }
        }

        public static string[] GetDesktopMenu() {
            IntPtr desktopPointer = IntPtr.Zero;
            try {
                int hr = SHGetDesktopFolder(out desktopPointer);
                if (hr < 0) { throw new InvalidOperationException("SHGetDesktopFolder failed: 0x" + hr.ToString("X8")); }
                var desktop = (IShellFolder)Marshal.GetObjectForIUnknown(desktopPointer);
                return Query(desktop);
            } finally {
                if (desktopPointer != IntPtr.Zero) { Marshal.Release(desktopPointer); }
            }
        }

        public static string[] GetFolderMenu(string path) {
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
                var folder = (IShellFolder)Marshal.GetObjectForIUnknown(folderPointer);
                return Query(folder);
            } finally {
                if (folderPidl != IntPtr.Zero) { Marshal.FreeCoTaskMem(folderPidl); }
                if (folderPointer != IntPtr.Zero) { Marshal.Release(folderPointer); }
                if (desktopPointer != IntPtr.Zero) { Marshal.Release(desktopPointer); }
            }
        }
    }
}
'@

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
    if ($Items -notcontains '0|Z LAG TOOLBOX') { throw "$Name menu does not contain Z LAG TOOLBOX." }
    $childLabels = @($Items | Where-Object { $_ -match '^[1-9]\|' } | ForEach-Object { $_.Substring(2) })
    $missing = @($expectedLabels | Where-Object { $childLabels -notcontains $_ })
    if ($missing.Count -gt 0) { throw "$Name submenu is missing: $($missing -join ', ')" }
}

$desktopItems = @([ZLag.ContextMenuShell]::GetDesktopMenu())
Assert-ShellMenu -Name 'desktop' -Items $desktopItems
$folderItems = @([ZLag.ContextMenuShell]::GetFolderMenu($env:SystemRoot))
Assert-ShellMenu -Name 'folder background' -Items $folderItems
Write-Host '::notice::Z LAG TOOLBOX Shell menu and all 12 submenu commands verified.'
