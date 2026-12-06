using System;
using System.Diagnostics;
using System.Text;
using System.Threading.Tasks;

namespace DaVinciToolbox.GUI
{
    /// <summary>
    /// 在隐藏窗口里跑一个 PowerShell 脚本，逐行抓输出，退出后回收进程。
    /// 设计约束（用户明确要求）：零常驻、无轮询、日志有上限、UTF-8 解码。
    /// - 用 BeginOutputReadLine 事件驱动，不占 CPU；
    /// - 进程退出即释放句柄，不留后台进程；
    /// - 强制 [Console]::OutputEncoding=UTF8，避免中文被 GBK 解码成乱码。
    /// </summary>
    internal sealed class ScriptRunner
    {
        public event Action<string> OutputLine;
        public event Action<int> Completed;

        private Process _proc;
        private readonly StringBuilder _buffer = new StringBuilder();
        private const int MaxBufferLines = 200;

        /// <summary>当前是否有脚本在跑（防止重复点击）</summary>
        public bool IsRunning => _proc != null && !_proc.HasExited;

        /// <summary>停止当前脚本及它派生的子进程树</summary>
        public void Stop()
        {
            var p = _proc;
            if (p == null || p.HasExited) return;
            try { p.Kill(entireProcessTree: true); } catch { }
        }

        /// <summary>
        /// 在【可见控制台窗口】运行交互脚本（向导/开关/安装等需要 Read-Host 选菜单的）。
        /// 用完窗口自动关闭；不重定向输出，用户直接看屏幕操作。
        /// 关键：交互脚本走隐藏窗口会卡死（无控制台 Read-Host 永久阻塞），必须可见。
        /// </summary>
        public void RunVisible(string scriptPath, string extraArgs = "")
        {
            if (IsRunning) return;
            string escaped = scriptPath.Replace("'", "''");
            string cmd = "& '" + escaped + "'";
            if (!string.IsNullOrWhiteSpace(extraArgs)) cmd += " " + extraArgs;
            // 主程序已提权（app.manifest requireAdministrator），子进程继承令牌即可，
            // 不要 Verb=runas（会二次弹 UAC）。脚本自带菜单循环/Pause，结束后窗口自动关，
            // 所以不加 -NoExit。
            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                UseShellExecute = true,
                CreateNoWindow = false,
                WindowStyle = ProcessWindowStyle.Normal,
                Arguments = "-NoProfile -ExecutionPolicy Bypass -Command " + Quote(cmd)
            };
            try
            {
                var p = Process.Start(psi);
                if (p != null)
                {
                    _proc = p;   // 纳入 IsRunning 防抖 + Stop() 管理，关 GUI 时不留孤儿窗口
                    p.EnableRaisingEvents = true;
                    p.Exited += (s, e) =>
                    {
                        int code = 0;
                        try { code = p.ExitCode; } catch { }
                        try { p.Dispose(); } catch { }
                        _proc = null;
                        Completed?.Invoke(code);
                    };
                }
            }
            catch (Exception ex)
            {
                Push("[错误] 无法启动交互窗口：" + ex.Message);
                Completed?.Invoke(-1);
            }
        }

        private static string Quote(string s)
        {
            if (s == null) s = "";
            return "\"" + s.Replace("\"", "\\\"") + "\"";
        }

        /// <summary>
        /// 运行脚本。scriptPath 绝对路径；extraArgs 不含脚本名，例如 "-Auto -NoPause -NoSound"。
        /// </summary>
        public void Run(string scriptPath, string extraArgs = "")
        {
            if (IsRunning) return;

            var psi = new ProcessStartInfo
            {
                FileName = "powershell.exe",
                UseShellExecute = false,
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = new UTF8Encoding(false),
                StandardErrorEncoding = new UTF8Encoding(false)
            };

            // 关键：先设 UTF-8 输出编码，再 & 脚本。否则 Windows PowerShell 5.1 默认按 OEM(GBK) 输出。
            // 用 ArgumentList 逐项传参，避免路径含空格时的引号地狱。
            string escaped = scriptPath.Replace("'", "''");
            string cmd = "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; $OutputEncoding=[System.Text.Encoding]::UTF8; & '" + escaped + "'";
            if (!string.IsNullOrWhiteSpace(extraArgs)) cmd += " " + extraArgs;

            psi.ArgumentList.Add("-NoProfile");
            psi.ArgumentList.Add("-NonInteractive");
            psi.ArgumentList.Add("-ExecutionPolicy");
            psi.ArgumentList.Add("Bypass");
            psi.ArgumentList.Add("-Command");
            psi.ArgumentList.Add(cmd);

            var p = new Process { StartInfo = psi, EnableRaisingEvents = true };
            _proc = p;
            _buffer.Clear();

            p.OutputDataReceived += (s, e) => Push(e.Data);
            p.ErrorDataReceived += (s, e) => Push(e.Data);

            p.Exited += (s, e) =>
            {
                int code = -1;
                try { code = p.ExitCode; } catch { }
                try { p.Dispose(); } catch { }
                _proc = null;
                Completed?.Invoke(code);
            };

            try
            {
                p.Start();
                p.BeginOutputReadLine();
                p.BeginErrorReadLine();
            }
            catch (Exception ex)
            {
                Push("[错误] 无法启动脚本：" + ex.Message);
                _proc = null;
                Completed?.Invoke(-1);
            }
        }

        private void Push(string line)
        {
            if (line == null) return;
            OutputLine?.Invoke(line);
        }
    }
}
