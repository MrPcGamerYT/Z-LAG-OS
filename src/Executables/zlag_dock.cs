// Z LAG Dock: our own taskbar replacement for Windows 10 and 11.
//   --dock    floating neon dock with the Z start button; hides the Windows taskbar
//   --glass   see-through File Explorer windows (violet title bar on Windows 11)
//   --stop    ask the running copy to exit and put everything back
//   --restore show the Windows taskbar again (if the dock was ever killed)
// Nothing is injected into other programs. Compiled on the PC by zlag_theme.ps1
// with the .NET Framework that ships with Windows, so it must stay C# 5.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace ZLag
{
    internal static class Native
    {
        [StructLayout(LayoutKind.Sequential)] public struct Rect { public int Left, Top, Right, Bottom; }
        [StructLayout(LayoutKind.Sequential)] public struct Pt { public int X, Y; public Pt(int x, int y) { X = x; Y = y; } }
        [StructLayout(LayoutKind.Sequential)] public struct Sz { public int W, H; public Sz(int w, int h) { W = w; H = h; } }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] public struct Blend { public byte Op, Flags, Alpha, Format; }
        [StructLayout(LayoutKind.Sequential)] public struct AppBarData
        {
            public int Size; public IntPtr Window; public int Message; public int Edge; public Rect Area; public IntPtr Param;
        }
        public delegate bool EnumProc(IntPtr window, IntPtr param);

        [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc proc, IntPtr param);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr w);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr w);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr w, StringBuilder text, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr w, StringBuilder text, int max);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] public static extern int GetWindowLong(IntPtr w, int index);
        [DllImport("user32.dll", EntryPoint = "SetWindowLongW")] public static extern int SetWindowLong(IntPtr w, int index, int value);
        [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr w, int command);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
        [DllImport("user32.dll")] public static extern void SwitchToThisWindow(IntPtr w, bool altTab);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w, int command);
        [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr w, IntPtr after, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr w, out Rect r);
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr w, out uint pid);
        [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr w, int message, IntPtr wp, IntPtr lp);
        [DllImport("user32.dll")] public static extern IntPtr SendMessageTimeout(IntPtr w, int message, IntPtr wp, IntPtr lp, int flags, int timeout, out IntPtr result);
        [DllImport("user32.dll", EntryPoint = "GetClassLongPtrW")] public static extern IntPtr GetClassLongPtr(IntPtr w, int index);
        [DllImport("user32.dll")] public static extern void keybd_event(byte key, byte scan, int flags, IntPtr extra);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool SetLayeredWindowAttributes(IntPtr w, int key, byte alpha, int flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int RegisterWindowMessage(string name);
        [DllImport("user32.dll")] public static extern bool UpdateLayeredWindow(IntPtr w, IntPtr screen, ref Pt position, ref Sz size, IntPtr source, ref Pt sourcePosition, int key, ref Blend blend, int flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int PrivateExtractIcons(string file, int index, int cx, int cy, IntPtr[] icons, int[] ids, int count, int flags);
        [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
        [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr w);
        [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr w, IntPtr dc);
        [DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr dc);
        [DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
        [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);
        [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(int access, bool inherit, uint pid);
        [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr handle);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool QueryFullProcessImageName(IntPtr process, int flags, StringBuilder name, ref int size);
        [DllImport("shell32.dll")] public static extern IntPtr SHAppBarMessage(int message, ref AppBarData data);
        [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr w, int attribute, out int value, int size);
        [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr w, int attribute, ref int value, int size);

        public static string ClassOf(IntPtr w)
        {
            StringBuilder text = new StringBuilder(256);
            GetClassName(w, text, text.Capacity);
            return text.ToString();
        }
    }

    internal static class Taskbar
    {
        private static IntPtr Window { get { return Native.FindWindow("Shell_TrayWnd", null); } }

        private static void SetAutoHide(bool autoHide)
        {
            Native.AppBarData data = new Native.AppBarData();
            data.Size = Marshal.SizeOf(typeof(Native.AppBarData));
            data.Window = Window;
            data.Param = new IntPtr(autoHide ? 1 : 2);  // ABS_AUTOHIDE : ABS_ALWAYSONTOP
            Native.SHAppBarMessage(10, ref data);        // ABM_SETSTATE
        }

        public static void Hide()
        {
            IntPtr w = Window;
            if (w != IntPtr.Zero && Native.IsWindowVisible(w)) { SetAutoHide(true); Native.ShowWindow(w, 0); }
        }

        public static void Show()
        {
            IntPtr w = Window;
            if (w != IntPtr.Zero) { Native.ShowWindow(w, 5); SetAutoHide(false); }
        }
    }

    internal sealed class Glass
    {
        private readonly HashSet<IntPtr> changed = new HashSet<IntPtr>();

        public void Apply()
        {
            Native.EnumWindows(delegate(IntPtr w, IntPtr p)
            {
                if (!changed.Contains(w) && Native.IsWindowVisible(w) && Native.ClassOf(w) == "CabinetWClass")
                {
                    Native.SetWindowLong(w, -20, Native.GetWindowLong(w, -20) | 0x80000);
                    Native.SetLayeredWindowAttributes(w, 0, 226, 2);
                    if (Environment.OSVersion.Version.Build >= 22000)
                    {
                        int caption = 0x0048101E, border = 0x00FF50A0;   // 0x00BBGGRR
                        Native.DwmSetWindowAttribute(w, 35, ref caption, 4);
                        Native.DwmSetWindowAttribute(w, 34, ref border, 4);
                    }
                    changed.Add(w);
                }
                return true;
            }, IntPtr.Zero);
        }

        public void Restore()
        {
            foreach (IntPtr w in changed)
            {
                Native.SetLayeredWindowAttributes(w, 0, 255, 2);
                int standard = -1;   // DWMWA_COLOR_DEFAULT
                Native.DwmSetWindowAttribute(w, 35, ref standard, 4);
                Native.DwmSetWindowAttribute(w, 34, ref standard, 4);
            }
            changed.Clear();
        }
    }

    internal sealed class App
    {
        public string Key, Path, Title;
        public bool Pinned, Active;
        public List<IntPtr> Windows = new List<IntPtr>();
    }

    internal sealed class Dock : Form
    {
        private readonly float scale;
        private readonly Dictionary<string, Bitmap> icons = new Dictionary<string, Bitmap>();
        private readonly List<string> pins = new List<string>();
        private readonly List<string> order = new List<string>();
        private readonly List<App> apps = new List<App>();
        private readonly List<Rectangle> slots = new List<Rectangle>();
        private readonly string pinFile = System.IO.Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Z-LAG\\dock-pins.txt");
        private readonly int taskbarCreated = Native.RegisterWindowMessage("TaskbarCreated");
        private Bitmap logo;
        private string signature = "";
        private int hover = -1, dockWidth, trayTicks;
        private bool reserved, hidden;

        public Dock()
        {
            using (Graphics g = Graphics.FromHwnd(IntPtr.Zero)) { scale = g.DpiX / 96f; }
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            TopMost = true;
            StartPosition = FormStartPosition.Manual;
            string logoPath = System.IO.Path.Combine(Application.StartupPath, "zlogo.png");
            if (File.Exists(logoPath)) { logo = new Bitmap(logoPath); }
            LoadPins();
        }

        protected override CreateParams CreateParams
        {
            get
            {
                CreateParams p = base.CreateParams;
                p.ExStyle |= 0x80000 | 0x80 | 0x08000000;   // layered, tool window, never activated
                return p;
            }
        }

        protected override bool ShowWithoutActivation { get { return true; } }

        private int S(int value) { return (int)Math.Round(value * scale); }

        // ---- pins ------------------------------------------------------------
        private void LoadPins()
        {
            if (File.Exists(pinFile)) { pins.AddRange(File.ReadAllLines(pinFile)); }
            else { pins.Add(System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe")); }
        }

        private void SavePins()
        {
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(pinFile));
            File.WriteAllLines(pinFile, pins.ToArray());
        }

        // ---- windows ---------------------------------------------------------
        private static string PathOf(IntPtr w)
        {
            uint pid;
            Native.GetWindowThreadProcessId(w, out pid);
            IntPtr process = Native.OpenProcess(0x1000, false, pid);
            if (process == IntPtr.Zero) { return ""; }
            StringBuilder name = new StringBuilder(1024);
            int size = name.Capacity;
            bool ok = Native.QueryFullProcessImageName(process, 0, name, ref size);
            Native.CloseHandle(process);
            return ok ? name.ToString() : "";
        }

        private static bool BelongsOnDock(IntPtr w)
        {
            if (!Native.IsWindowVisible(w)) { return false; }
            int style = Native.GetWindowLong(w, -20);
            bool appWindow = (style & 0x40000) != 0;
            if (!appWindow && ((style & 0x80) != 0 || Native.GetWindow(w, 4) != IntPtr.Zero)) { return false; }
            int cloaked;
            if (Native.DwmGetWindowAttribute(w, 14, out cloaked, 4) == 0 && cloaked != 0) { return false; }
            string cls = Native.ClassOf(w);
            return cls != "Progman" && cls != "WorkerW" && cls != "Shell_TrayWnd";
        }

        private void ReadWindows()
        {
            apps.Clear();
            Dictionary<string, App> byKey = new Dictionary<string, App>();
            foreach (string pin in pins)
            {
                App app = new App();
                app.Key = pin.ToLowerInvariant();
                app.Path = pin;
                app.Title = System.IO.Path.GetFileNameWithoutExtension(pin);
                app.Pinned = true;
                if (!byKey.ContainsKey(app.Key)) { byKey.Add(app.Key, app); apps.Add(app); }
            }
            IntPtr foreground = Native.GetForegroundWindow();
            int own = Process.GetCurrentProcess().Id;
            List<App> running = new List<App>();
            Native.EnumWindows(delegate(IntPtr w, IntPtr p)
            {
                uint pid;
                Native.GetWindowThreadProcessId(w, out pid);
                if (pid == own || !BelongsOnDock(w)) { return true; }
                StringBuilder title = new StringBuilder(256);
                if (Native.GetWindowText(w, title, title.Capacity) == 0) { return true; }
                string path = PathOf(w);
                string key = path.ToLowerInvariant();
                // Store apps all live in one host process, so keep them apart by title.
                if (key.Length == 0 || key.EndsWith("applicationframehost.exe")) { key = "title:" + title; }
                App app;
                if (!byKey.TryGetValue(key, out app))
                {
                    app = new App();
                    app.Key = key;
                    app.Path = path;
                    app.Title = title.ToString();
                    byKey.Add(key, app);
                    running.Add(app);
                }
                app.Windows.Add(w);
                if (w == foreground) { app.Active = true; }
                return true;
            }, IntPtr.Zero);
            // Keep running apps in the order they first appeared.
            foreach (App app in running) { if (!order.Contains(app.Key)) { order.Add(app.Key); } }
            order.RemoveAll(delegate(string key) { return !byKey.ContainsKey(key); });
            running.Sort(delegate(App a, App b) { return order.IndexOf(a.Key).CompareTo(order.IndexOf(b.Key)); });
            apps.AddRange(running);
        }

        private Bitmap IconFor(App app)
        {
            Bitmap image;
            if (icons.TryGetValue(app.Key, out image)) { return image; }
            IntPtr handle = IntPtr.Zero;
            bool owned = false;
            if (app.Path.Length > 0 && !app.Key.StartsWith("title:"))
            {
                IntPtr[] found = new IntPtr[1];
                if (Native.PrivateExtractIcons(app.Path, 0, 96, 96, found, new int[1], 1, 0) == 1) { handle = found[0]; owned = true; }
            }
            if (handle == IntPtr.Zero && app.Windows.Count > 0)
            {
                IntPtr result;
                Native.SendMessageTimeout(app.Windows[0], 0x7F, new IntPtr(1), IntPtr.Zero, 2, 100, out result);
                handle = result != IntPtr.Zero ? result : Native.GetClassLongPtr(app.Windows[0], -14);
            }
            try
            {
                using (Icon icon = handle != IntPtr.Zero ? Icon.FromHandle(handle) : (Icon)SystemIcons.Application.Clone())
                {
                    image = icon.ToBitmap();
                }
            }
            catch (ArgumentException) { image = SystemIcons.Application.ToBitmap(); }
            if (owned) { Native.DestroyIcon(handle); }
            icons[app.Key] = image;
            return image;
        }

        // ---- drawing ---------------------------------------------------------
        private static GraphicsPath Rounded(RectangleF r, float radius)
        {
            float d = radius * 2;
            GraphicsPath path = new GraphicsPath();
            path.AddArc(r.X, r.Y, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        private void Draw()
        {
            int icon = S(40), gap = S(12), pad = S(12), height = S(62), lift = S(14), clockWidth = S(78), tray = S(24);
            dockWidth = pad * 2 + (apps.Count + 1) * (icon + gap) + S(14) + tray + gap + clockWidth;
            int width = dockWidth + S(20), fullHeight = height + lift;
            Rectangle screen = Screen.PrimaryScreen.Bounds;

            using (Bitmap canvas = new Bitmap(width, fullHeight, PixelFormat.Format32bppArgb))
            {
                using (Graphics g = Graphics.FromImage(canvas))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                    RectangleF body = new RectangleF(S(10), lift, dockWidth, height - S(2));
                    using (GraphicsPath path = Rounded(body, S(20)))
                    using (SolidBrush fill = new SolidBrush(Color.FromArgb(165, 22, 10, 58)))
                    using (LinearGradientBrush neon = new LinearGradientBrush(body, Color.FromArgb(0, 183, 255), Color.FromArgb(160, 80, 255), 0f))
                    using (Pen edge = new Pen(neon, 1.6f * scale))
                    {
                        g.FillPath(fill, path);
                        g.DrawPath(edge, path);
                    }

                    slots.Clear();
                    int x = S(10) + pad, top = lift + S(9);
                    for (int i = 0; i <= apps.Count; i++)
                    {
                        Rectangle slot = new Rectangle(x, top, icon, icon);
                        slots.Add(slot);
                        Rectangle draw = slot;
                        if (i == hover) { draw = new Rectangle(x - S(5), top - S(10), icon + S(10), icon + S(10)); }
                        if (i == 0)
                        {
                            if (logo != null) { g.DrawImage(logo, Rectangle.Inflate(draw, S(4), S(4))); }
                        }
                        else
                        {
                            App app = apps[i - 1];
                            g.DrawImage(IconFor(app), Rectangle.Inflate(draw, -S(2), -S(2)));
                            if (app.Windows.Count > 0)
                            {
                                int mark = app.Active ? S(18) : S(5);
                                using (SolidBrush dot = new SolidBrush(app.Active ? Color.FromArgb(0, 200, 255) : Color.FromArgb(200, 185, 255)))
                                {
                                    g.FillRectangle(dot, x + (icon - mark) / 2, top + icon + S(3), mark, S(3));
                                }
                            }
                        }
                        x += icon + gap;
                        if (i == 0)
                        {
                            using (Pen line = new Pen(Color.FromArgb(90, 150, 130, 255), scale)) { g.DrawLine(line, x, top + S(4), x, top + icon - S(4)); }
                            x += S(14);
                        }
                    }

                    // Tray button (shows the Windows taskbar) and clock.
                    Rectangle arrow = new Rectangle(x, top, tray, icon);
                    slots.Add(arrow);
                    using (Pen pen = new Pen(hover == apps.Count + 1 ? Color.White : Color.FromArgb(190, 175, 255), 2.2f * scale))
                    {
                        int cx = arrow.X + tray / 2, cy = arrow.Y + icon / 2;
                        g.DrawLines(pen, new Point[] { new Point(cx - S(6), cy + S(3)), new Point(cx, cy - S(3)), new Point(cx + S(6), cy + S(3)) });
                    }
                    x += tray + gap;
                    Rectangle clock = new Rectangle(x, top, clockWidth, icon);
                    slots.Add(clock);
                    using (Font time = new Font("Segoe UI Semibold", 11f))
                    using (Font date = new Font("Segoe UI", 8f))
                    using (StringFormat center = new StringFormat())
                    {
                        center.Alignment = StringAlignment.Center;
                        g.DrawString(DateTime.Now.ToShortTimeString(), time, Brushes.White, new RectangleF(x, top, clockWidth, S(22)), center);
                        g.DrawString(DateTime.Now.ToShortDateString(), date, Brushes.Silver, new RectangleF(x, top + S(22), clockWidth, S(18)), center);
                    }
                }
                Push(canvas, screen.Left + (screen.Width - width) / 2, screen.Bottom - fullHeight - S(6));
            }
        }

        private void Push(Bitmap canvas, int left, int top)
        {
            IntPtr screenDc = Native.GetDC(IntPtr.Zero);
            IntPtr memory = Native.CreateCompatibleDC(screenDc);
            IntPtr bitmap = canvas.GetHbitmap(Color.FromArgb(0));
            IntPtr old = Native.SelectObject(memory, bitmap);
            Native.Pt position = new Native.Pt(left, top), origin = new Native.Pt(0, 0);
            Native.Sz size = new Native.Sz(canvas.Width, canvas.Height);
            Native.Blend blend = new Native.Blend();
            blend.Alpha = 255;
            blend.Format = 1;
            Native.UpdateLayeredWindow(Handle, screenDc, ref position, ref size, memory, ref origin, 0, ref blend, 2);
            Native.SelectObject(memory, old);
            Native.DeleteObject(bitmap);
            Native.DeleteDC(memory);
            Native.ReleaseDC(IntPtr.Zero, screenDc);
        }

        // ---- reserved screen space --------------------------------------------
        private Native.AppBarData BarData()
        {
            Native.AppBarData data = new Native.AppBarData();
            data.Size = Marshal.SizeOf(typeof(Native.AppBarData));
            data.Window = Handle;
            return data;
        }

        private void Reserve()
        {
            Native.AppBarData data = BarData();
            if (!reserved) { Native.SHAppBarMessage(0, ref data); reserved = true; }
            Rectangle screen = Screen.PrimaryScreen.Bounds;
            data.Edge = 3;   // bottom
            data.Area.Left = screen.Left;
            data.Area.Right = screen.Right;
            data.Area.Bottom = screen.Bottom;
            data.Area.Top = screen.Bottom - S(70);
            Native.SHAppBarMessage(3, ref data);
        }

        public void Release()
        {
            Taskbar.Show();   // first: nothing below may leave the PC without a taskbar
            if (reserved && IsHandleCreated && !IsDisposed)
            {
                Native.AppBarData data = BarData();
                Native.SHAppBarMessage(1, ref data);
                reserved = false;
            }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            Release();   // sign-out, shutdown, Alt+F4
            base.OnFormClosing(e);
        }

        // ---- timer -------------------------------------------------------------
        private static bool FullScreenApp()
        {
            IntPtr w = Native.GetForegroundWindow();
            if (w == IntPtr.Zero) { return false; }
            string cls = Native.ClassOf(w);
            if (cls == "Progman" || cls == "WorkerW" || cls == "Shell_TrayWnd" || cls == "Windows.UI.Core.CoreWindow") { return false; }
            Native.Rect r;
            Native.GetWindowRect(w, out r);
            Rectangle s = Screen.PrimaryScreen.Bounds;
            return r.Left <= s.Left && r.Top <= s.Top && r.Right >= s.Right && r.Bottom >= s.Bottom;
        }

        private void SetHidden(bool value)
        {
            if (hidden == value) { return; }
            hidden = value;
            Native.ShowWindow(Handle, value ? 0 : 8);
            if (!value) { Native.SetWindowPos(Handle, new IntPtr(-1), 0, 0, 0, 0, 0x13); signature = ""; }
        }

        public void Tick()
        {
            if (trayTicks > 0)
            {
                // Windows taskbar is showing: wait until the pointer has left the bottom area.
                if (Cursor.Position.Y < Screen.PrimaryScreen.Bounds.Bottom - S(320)) { trayTicks--; } else { trayTicks = 16; }
                if (trayTicks > 0) { return; }
                Reserve();
                SetHidden(false);
            }
            Taskbar.Hide();
            if (FullScreenApp()) { SetHidden(true); return; }
            SetHidden(false);
            ReadWindows();
            StringBuilder state = new StringBuilder(DateTime.Now.ToString("g"));
            foreach (App app in apps) { state.Append('|').Append(app.Key).Append(app.Windows.Count).Append(app.Active); }
            state.Append(Screen.PrimaryScreen.Bounds);
            if (state.ToString() != signature) { signature = state.ToString(); Draw(); }
        }

        // ---- input -------------------------------------------------------------
        private int SlotAt(Point point)
        {
            for (int i = 0; i < slots.Count; i++)
            {
                if (Rectangle.Inflate(slots[i], S(5), S(8)).Contains(point)) { return i; }
            }
            return -1;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            int slot = SlotAt(e.Location);
            if (slot != hover) { hover = slot; Draw(); }
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            if (hover != -1) { hover = -1; Draw(); }
        }

        private static void WinKey(byte with)
        {
            Native.keybd_event(0x5B, 0, 0, IntPtr.Zero);
            if (with != 0) { Native.keybd_event(with, 0, 0, IntPtr.Zero); Native.keybd_event(with, 0, 2, IntPtr.Zero); }
            Native.keybd_event(0x5B, 0, 2, IntPtr.Zero);
        }

        private static void Start(string file)
        {
            try { Process.Start(file); }
            catch (System.ComponentModel.Win32Exception) { }
            catch (FileNotFoundException) { }
        }

        private static void Focus(IntPtr w)
        {
            if (Native.IsIconic(w)) { Native.ShowWindow(w, 9); }
            if (!Native.SetForegroundWindow(w)) { Native.SwitchToThisWindow(w, true); }
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            int slot = SlotAt(e.Location);
            if (slot < 0) { return; }
            if (e.Button == MouseButtons.Right) { ShowMenu(slot); return; }
            if (slot == 0) { WinKey(0); }
            else if (slot <= apps.Count)
            {
                App app = apps[slot - 1];
                if (app.Windows.Count == 0 || e.Button == MouseButtons.Middle) { Start(app.Path); }
                else if (app.Active)
                {
                    if (app.Windows.Count == 1) { Native.ShowWindow(app.Windows[0], 6); }
                    else { Focus(app.Windows[app.Windows.Count - 1]); }
                }
                else { Focus(app.Windows[0]); }
            }
            else if (slot == apps.Count + 1)
            {
                trayTicks = 16;
                SetHidden(true);
                Native.AppBarData data = BarData();
                Native.SHAppBarMessage(1, ref data);
                reserved = false;
                Taskbar.Show();
            }
            else { WinKey(Environment.OSVersion.Version.Build >= 22000 ? (byte)'N' : (byte)'A'); }
        }

        private void ShowMenu(int slot)
        {
            ContextMenuStrip menu = new ContextMenuStrip();
            if (slot == 0)
            {
                menu.Items.Add("Task Manager", null, delegate { Start("taskmgr.exe"); });
                menu.Items.Add("Settings", null, delegate { Start("ms-settings:"); });
                menu.Items.Add("File Explorer", null, delegate { Start("explorer.exe"); });
                menu.Items.Add("Close Z LAG Dock", null, delegate { Application.ExitThread(); });
            }
            else if (slot <= apps.Count)
            {
                App app = apps[slot - 1];
                if (!app.Key.StartsWith("title:") && app.Path.Length > 0)
                {
                    menu.Items.Add("Open new window", null, delegate { Start(app.Path); });
                    menu.Items.Add(app.Pinned ? "Unpin from dock" : "Pin to dock", null, delegate
                    {
                        if (app.Pinned) { pins.RemoveAll(delegate(string p) { return p.ToLowerInvariant() == app.Key; }); }
                        else { pins.Add(app.Path); }
                        SavePins();
                        signature = "";
                    });
                }
                if (app.Windows.Count > 0)
                {
                    menu.Items.Add("Close", null, delegate
                    {
                        foreach (IntPtr w in app.Windows) { Native.PostMessage(w, 0x10, IntPtr.Zero, IntPtr.Zero); }
                    });
                }
            }
            if (menu.Items.Count == 0) { return; }
            Native.SetForegroundWindow(Handle);
            menu.Show(Cursor.Position, ToolStripDropDownDirection.AboveRight);
        }

        protected override void WndProc(ref Message m)
        {
            // Explorer restarted: its new taskbar must be hidden and our space re-registered.
            if (m.Msg == taskbarCreated) { reserved = false; Reserve(); signature = ""; }
            if (m.Msg == 0x007E) { if (reserved) { Reserve(); } signature = ""; }   // display changed
            base.WndProc(ref m);
        }

        public void Open()
        {
            Show();
            Reserve();
            Taskbar.Hide();
            Tick();
        }
    }

    internal static class Program
    {
        private static void Log(Exception e)
        {
            File.WriteAllText(System.IO.Path.Combine(System.IO.Path.GetTempPath(), "zlagdock.log"), e.ToString());
        }

        [STAThread]
        private static void Main(string[] args)
        {
            AppDomain.CurrentDomain.UnhandledException += delegate(object sender, UnhandledExceptionEventArgs e) { Log((Exception)e.ExceptionObject); };
            try { Run(args); }
            catch (Exception e) { Log(e); }
        }

        private static void Run(string[] args)
        {
            List<string> options = new List<string>(args);
            if (options.Contains("--restore")) { Taskbar.Show(); return; }
            using (EventWaitHandle stop = new EventWaitHandle(false, EventResetMode.ManualReset, "Local\\ZLagDockStop"))
            {
                if (options.Contains("--stop")) { stop.Set(); return; }
                bool first;
                using (new Mutex(true, "Local\\ZLagDock", out first))
                {
                    if (!first) { return; }
                    stop.Reset();
                    Native.SetProcessDPIAware();
                    Application.EnableVisualStyles();
                    // Must be set before the first window exists.
                    Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
                    Glass glass = options.Contains("--glass") ? new Glass() : null;
                    Dock dock = options.Contains("--dock") ? new Dock() : null;
                    System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
                    timer.Interval = 500;
                    timer.Tick += delegate
                    {
                        if (stop.WaitOne(0)) { Application.ExitThread(); return; }
                        if (dock != null) { dock.Tick(); }
                        if (glass != null) { glass.Apply(); }
                    };
                    // Never leave the PC without a taskbar.
                    Application.ThreadException += delegate(object sender, ThreadExceptionEventArgs e) { Log(e.Exception); Application.ExitThread(); };
                    try
                    {
                        if (dock != null) { dock.Open(); }
                        timer.Start();
                        Application.Run();
                    }
                    catch (Exception e) { Log(e); }
                    finally
                    {
                        if (dock != null) { dock.Release(); }
                        if (glass != null) { glass.Restore(); }
                    }
                }
            }
        }
    }
}
