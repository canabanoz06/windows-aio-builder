// Windows AIO Builder - başlatıcı
// Gömülü AIO-Builder.ps1 betiğini geçici klasöre çıkarır ve gizli PowerShell ile çalıştırır.
// Yönetici yetkisi app.manifest (requireAdministrator) ile istenir.
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("Windows AIO Builder")]
[assembly: AssemblyDescription("Windows 7/8/8.1/10/11 all-in-one ISO builder")]
[assembly: AssemblyProduct("Windows AIO Builder")]
[assembly: AssemblyCompany("Can Abanoz")]
[assembly: AssemblyCopyright("Copyright (c) 2026 Can Abanoz · MIT License")]
[assembly: AssemblyVersion("1.5.0.0")]
[assembly: AssemblyFileVersion("1.5.0.0")]

static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        string tmp = null;
        try
        {
            Assembly asm = Assembly.GetExecutingAssembly();
            string exe = asm.Location;
            string dir = Path.GetDirectoryName(exe);

            tmp = Path.Combine(Path.GetTempPath(), "WindowsAIOBuilder_" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(tmp);
            string ps1 = Path.Combine(tmp, "AIO-Builder.ps1");
            using (Stream s = asm.GetManifestResourceStream("AIO-Builder.ps1"))
            {
                if (s == null) throw new Exception("Embedded script not found.");
                using (FileStream f = File.Create(ps1)) { s.CopyTo(f); }
            }
            // Tek dosya: gömülü araçlar (oscdimg, önyükleme dosyaları) geçici klasördeki tools\ altına açılır
            bool hasTools = false;
            foreach (string name in asm.GetManifestResourceNames())
            {
                if (!name.StartsWith("tools/")) continue;
                string dest = Path.Combine(tmp, name.Replace('/', '\\'));
                Directory.CreateDirectory(Path.GetDirectoryName(dest));
                using (Stream s = asm.GetManifestResourceStream(name))
                using (FileStream f = File.Create(dest)) { s.CopyTo(f); }
                hasTools = true;
            }
            // Gömülü araç yoksa exe'nin yanındaki tools\ klasörü kullanılır
            string appDir = hasTools ? tmp : dir;

            // 32-bit süreçte bile 64-bit PowerShell'i kullan (DISM için önemli)
            string sys = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string sub = (Environment.Is64BitOperatingSystem && !Environment.Is64BitProcess) ? "Sysnative" : "System32";
            string psexe = Path.Combine(sys, sub + @"\WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(psexe)) psexe = "powershell.exe";

            string arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File \"" + ps1 + "\"" +
                               " -AppDir \"" + appDir.TrimEnd('\\') + "\" -AppIcon \"" + exe + "\"";
            // Ek argümanlar (ör. -Snapshot <klasör>) betiğe aynen iletilir
            foreach (string a in args) arguments += " \"" + a.Replace("\"", "") + "\"";
            ProcessStartInfo psi = new ProcessStartInfo(psexe, arguments);
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WorkingDirectory = dir;
            using (Process p = Process.Start(psi))
            {
                p.WaitForExit();
                return p.ExitCode;
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show("Could not start the program:\n\n" + ex.Message, "Windows AIO Builder",
                            MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
        finally
        {
            if (tmp != null) { try { Directory.Delete(tmp, true); } catch { } }
        }
    }
}
