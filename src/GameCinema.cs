using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;

[assembly: AssemblyTitle("Game Cinema — режим кино")]
[assembly: AssemblyDescription("Универсальный режим кино для игры и фильма на втором мониторе")]
[assembly: AssemblyProduct("Game Cinema")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]

namespace GameCinema
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            string baseDir = AppDomain.CurrentDomain.BaseDirectory;
            string script = Path.Combine(baseDir, "tools", "GameCinemaGui.ps1");
            if (!File.Exists(script))
            {
                MessageBox.Show(
                    "Не найден файл интерфейса:\r\n" + script + "\r\n\r\nЗапускайте GameCinema.exe из папки game-cinema-mode (папку целиком не перемещайте).",
                    "Game Cinema",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return 1;
            }

            string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                @"System32\WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(psExe))
            {
                MessageBox.Show("Не найден Windows PowerShell: " + psExe,
                    "Game Cinema", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return 1;
            }

            string arguments = "-NoProfile -ExecutionPolicy Bypass -Sta -WindowStyle Hidden -File \"" + script + "\"";
            foreach (string a in args)
            {
                if (string.Equals(a, "-SelfTest", StringComparison.OrdinalIgnoreCase))
                {
                    arguments += " -SelfTest";
                }
            }

            try
            {
                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = psExe;
                psi.Arguments = arguments;
                psi.WorkingDirectory = baseDir;
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                Process.Start(psi);
                return 0;
            }
            catch (Exception ex)
            {
                MessageBox.Show("Не удалось запустить окно Game Cinema:\r\n" + ex.Message,
                    "Game Cinema", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }
    }
}