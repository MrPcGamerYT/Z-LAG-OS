// One-file installer for Z LAG Dock: unpacks itself and runs install.ps1.
using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Windows.Forms;

static class Setup
{
    [STAThread]
    static int Main(string[] args)
    {
        bool quiet = Array.IndexOf(args, "/quiet") >= 0;
        if (!quiet && MessageBox.Show(
            "Install Z LAG Dock?\n\n" +
            "It replaces the Windows taskbar, notification popups and the Windows 10 Start menu.\n" +
            "To get them back, uninstall it in:\n" +
            "Control Panel > Appearance and Personalization > Z LAG Dock",
            "Z LAG Dock Setup", MessageBoxButtons.OKCancel, MessageBoxIcon.Information) != DialogResult.OK) { return 2; }

        string work = Path.Combine(Path.GetTempPath(), "zlag-dock-setup-" + Guid.NewGuid().ToString("N"));
        string log = Path.Combine(Path.GetTempPath(), "zlag-dock-setup.log");
        int code = 1;
        try
        {
            Directory.CreateDirectory(work);
            string zip = Path.Combine(work, "payload.zip");
            using (Stream from = Assembly.GetExecutingAssembly().GetManifestResourceStream("payload.zip"))
            using (FileStream to = File.Create(zip)) { from.CopyTo(to); }
            string files = Path.Combine(work, "files");
            ZipFile.ExtractToDirectory(zip, files);

            ProcessStartInfo info = new ProcessStartInfo(
                Path.Combine(Environment.SystemDirectory, "WindowsPowerShell\\v1.0\\powershell.exe"),
                "-NoProfile -ExecutionPolicy Bypass -File \"" + Path.Combine(files, "install.ps1") + "\"");
            info.UseShellExecute = false;
            info.CreateNoWindow = true;
            info.RedirectStandardOutput = true;
            using (Process run = Process.Start(info))
            {
                File.WriteAllText(log, run.StandardOutput.ReadToEnd());
                run.WaitForExit();
                code = run.ExitCode;
            }
        }
        catch (Exception error) { File.WriteAllText(log, error.ToString()); }
        finally { try { Directory.Delete(work, true); } catch { } }

        if (!quiet)
        {
            if (code == 0) { MessageBox.Show("Z LAG Dock is installed and running.", "Z LAG Dock Setup"); }
            else { MessageBox.Show("Z LAG Dock was not installed.\n\nDetails: " + log, "Z LAG Dock Setup", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }
        return code;
    }
}
