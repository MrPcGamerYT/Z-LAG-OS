// Z LAG Dock settings, opened from its Control Panel item.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Windows.Forms;

namespace ZLag
{
    internal static class Settings
    {
        public static readonly string Folder = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Z-LAG");
        public static readonly string File_ = Path.Combine(Folder, "settings.txt");

        public static int Get(string name, int fallback)
        {
            if (!File.Exists(File_)) { return fallback; }
            foreach (string line in File.ReadAllLines(File_))
            {
                int value;
                if (line.StartsWith(name + "=") && int.TryParse(line.Substring(name.Length + 1), out value)) { return value; }
            }
            return fallback;
        }

        // The running dock restarts itself when this changes.
        public static DateTime Stamp { get { return File.GetLastWriteTimeUtc(File_); } }
    }

    internal sealed class SettingsForm : Form
    {
        private readonly ComboBox size, glass, popup;
        private readonly CheckBox alwaysHide, tray, status, recent;
        private static readonly int[] Sizes = { 85, 100, 120 };
        private static readonly int[] Alphas = { 255, 240, 226, 205 };
        private static readonly int[] Seconds = { 5, 7, 10, 20 };
        private int row = 64;

        public SettingsForm()
        {
            Text = "Z LAG Dock";
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            Font = new Font("Segoe UI", 9f);
            AutoScaleDimensions = new SizeF(96f, 96f);
            AutoScaleMode = AutoScaleMode.Dpi;
            ClientSize = new Size(460, 500);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Color.White;

            Label title = new Label();
            title.Text = "Customise the taskbar, Start menu, notifications and File Explorer";
            title.ForeColor = Color.FromArgb(0, 51, 153);
            title.Font = new Font("Segoe UI", 11f);
            title.SetBounds(20, 14, 420, 44);
            Controls.Add(title);

            Heading("Taskbar");
            size = Choice("Size", new string[] { "Small", "Medium", "Large" }, Sizes, Settings.Get("size", 100));
            alwaysHide = Tick("Always hide (show at the bottom edge of the screen)", Settings.Get("alwayshide", 0) == 1);
            tray = Tick("Show app icons (tray)", Settings.Get("showtray", 1) == 1);
            status = Tick("Show network, volume and battery", Settings.Get("showstatus", 1) == 1);
            row += 8;
            Heading("Start menu (Windows 10)");
            recent = Tick("Show recently opened files", Settings.Get("showrecent", 1) == 1);
            row += 8;
            Heading("File Explorer");
            glass = Choice("See-through windows", new string[] { "Off", "Light", "Medium", "Strong" }, Alphas, Settings.Get("glass", 226));
            Heading("Notifications");
            popup = Choice("Popups stay for", new string[] { "5 seconds", "7 seconds", "10 seconds", "20 seconds" }, Seconds, Settings.Get("popup", 7));

            Button reset = Push("Reset Start pins", 20, 456);
            reset.Click += delegate
            {
                File.Delete(Path.Combine(Settings.Folder, "start-pins.txt"));
                Save();
            };
            Button remove = Push("Uninstall...", 140, 456);
            remove.Click += delegate
            {
                if (MessageBox.Show(this, "Remove Z LAG Dock and go back to the Windows taskbar, popups and File Explorer look?",
                                    Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) { return; }
                try { Process.Start(Path.Combine(Application.StartupPath, "Remove Z LAG Dock.cmd")); Close(); }
                catch (System.ComponentModel.Win32Exception) { }
            };
            Button ok = Push("OK", 240, 456), cancel = Push("Cancel", 344, 456);
            ok.Width = 96;
            cancel.Width = 96;
            ok.Click += delegate { Save(); Close(); };
            cancel.Click += delegate { Close(); };
            AcceptButton = ok;
            CancelButton = cancel;
        }

        private void Heading(string text)
        {
            Label label = new Label();
            label.Text = text;
            label.Font = new Font("Segoe UI Semibold", 9.5f);
            label.SetBounds(20, row, 400, 22);
            Controls.Add(label);
            row += 26;
        }

        private CheckBox Tick(string text, bool on)
        {
            CheckBox box = new CheckBox();
            box.Text = text;
            box.Checked = on;
            box.SetBounds(36, row, 400, 24);
            Controls.Add(box);
            row += 28;
            return box;
        }

        private ComboBox Choice(string text, string[] names, int[] values, int current)
        {
            Label label = new Label();
            label.Text = text;
            label.SetBounds(36, row + 3, 160, 22);
            ComboBox box = new ComboBox();
            box.DropDownStyle = ComboBoxStyle.DropDownList;
            box.Items.AddRange(names);
            box.SelectedIndex = Math.Max(0, Array.IndexOf(values, current));
            box.SetBounds(210, row, 180, 24);
            Controls.Add(label);
            Controls.Add(box);
            row += 36;
            return box;
        }

        private Button Push(string text, int x, int y)
        {
            Button button = new Button();
            button.Text = text;
            button.FlatStyle = FlatStyle.System;
            button.SetBounds(x, y, 112, 28);
            Controls.Add(button);
            return button;
        }

        private void Save()
        {
            Directory.CreateDirectory(Settings.Folder);
            File.WriteAllLines(Settings.File_, new string[]
            {
                "size=" + Sizes[size.SelectedIndex], "alwayshide=" + (alwaysHide.Checked ? 1 : 0),
                "showtray=" + (tray.Checked ? 1 : 0), "showstatus=" + (status.Checked ? 1 : 0), "showrecent=" + (recent.Checked ? 1 : 0),
                "glass=" + Alphas[glass.SelectedIndex], "popup=" + Seconds[popup.SelectedIndex]
            });
        }
    }
}
