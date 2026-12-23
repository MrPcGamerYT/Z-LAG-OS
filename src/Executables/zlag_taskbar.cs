// Z LAG taskbar tint for Windows 10: a translucent deep-violet acrylic taskbar.
// Compiled on the PC by zlag_theme.ps1 (.NET Framework, C# 5).
// Windows 11 uses a different taskbar, which this API does not affect.
using System;
using System.Runtime.InteropServices;
using System.Threading;

internal static class ZLagTaskbar
{
    [StructLayout(LayoutKind.Sequential)]
    private struct AccentPolicy
    {
        public int State;
        public int Flags;
        public uint Color;      // 0xAABBGGRR
        public int Animation;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CompositionData
    {
        public int Attribute;
        public IntPtr Data;
        public int Size;
    }

    [DllImport("user32.dll")]
    private static extern int SetWindowCompositionAttribute(IntPtr window, ref CompositionData data);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string title);

    private const int AccentPolicyAttribute = 19;
    private const int Blur = 3;
    private const int Acrylic = 4;          // Windows 10 1803 and later

    private static void Tint(IntPtr window, IntPtr buffer, int size)
    {
        CompositionData data = new CompositionData();
        data.Attribute = AccentPolicyAttribute;
        data.Data = buffer;
        data.Size = size;
        SetWindowCompositionAttribute(window, ref data);
    }

    private static void TintAll(string className, IntPtr buffer, int size)
    {
        IntPtr window = IntPtr.Zero;
        while ((window = FindWindowEx(IntPtr.Zero, window, className, null)) != IntPtr.Zero)
        {
            Tint(window, buffer, size);
        }
    }

    private static void Main()
    {
        bool first;
        using (new Mutex(true, "Local\\ZLagTaskbar", out first))
        {
            if (!first) { return; }

            AccentPolicy policy = new AccentPolicy();
            policy.State = Environment.OSVersion.Version.Build >= 17134 ? Acrylic : Blur;
            policy.Flags = 2;
            policy.Color = 0x993C0814;

            int size = Marshal.SizeOf(typeof(AccentPolicy));
            IntPtr buffer = Marshal.AllocHGlobal(size);
            Marshal.StructureToPtr(policy, buffer, false);

            // Explorer resets the taskbar now and then, so re-apply a few times a second.
            while (true)
            {
                TintAll("Shell_TrayWnd", buffer, size);
                TintAll("Shell_SecondaryTrayWnd", buffer, size);
                Thread.Sleep(150);
            }
        }
    }
}
