using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;

internal static class Program
{
    private static readonly string[] ResourceFiles = new[]
    {
        "QuotaMonitor.ps1",
        "index.html",
        "QuotaMonitor.ico",
        "README.txt"
    };

    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string instDir = Path.Combine(localAppData, "QuotaMonitor");
            Directory.CreateDirectory(instDir);

            Assembly asm = Assembly.GetExecutingAssembly();
            foreach (string name in ResourceFiles)
            {
                using (Stream stream = asm.GetManifestResourceStream(name))
                {
                    if (stream == null) continue;
                    byte[] data = new byte[stream.Length];
                    int read = 0;
                    while (read < data.Length)
                    {
                        int n = stream.Read(data, read, data.Length - read);
                        if (n <= 0) break;
                        read += n;
                    }
                    string target = Path.Combine(instDir, name);
                    if (!FilesEqual(target, data))
                    {
                        File.WriteAllBytes(target, data);
                    }
                }
            }

            string scriptPath = Path.Combine(instDir, "QuotaMonitor.ps1");
            string psExe = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.System),
                @"WindowsPowerShell\v1.0\powershell.exe"
            );

            var sb = new StringBuilder();
            sb.Append("-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File ");
            sb.Append('"').Append(scriptPath).Append('"');
            foreach (string a in args)
            {
                if (!string.IsNullOrWhiteSpace(a))
                {
                    sb.Append(' ').Append(QuoteArg(a));
                }
            }

            var psi = new ProcessStartInfo
            {
                FileName = psExe,
                Arguments = sb.ToString(),
                WorkingDirectory = instDir,
                UseShellExecute = false,
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden
            };

            Process.Start(psi);
            return 0;
        }
        catch (Exception ex)
        {
            System.Windows.Forms.MessageBox.Show(
                "Failed to start Quota Monitor:\n\n" + ex.Message,
                "Quota Monitor",
                System.Windows.Forms.MessageBoxButtons.OK,
                System.Windows.Forms.MessageBoxIcon.Error
            );
            return 1;
        }
    }

    private static bool FilesEqual(string path, byte[] expected)
    {
        if (!File.Exists(path)) return false;
        try
        {
            byte[] existing = File.ReadAllBytes(path);
            if (existing.Length != expected.Length) return false;
            for (int i = 0; i < existing.Length; i++)
            {
                if (existing[i] != expected[i]) return false;
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static string QuoteArg(string arg)
    {
        if (arg.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return arg;
        return "\"" + arg.Replace("\"", "\\\"") + "\"";
    }
}
