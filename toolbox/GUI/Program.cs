using System;
using System.Threading;
using System.Windows.Forms;

namespace DaVinciToolbox.GUI
{
    internal static class Program
    {
        private static Mutex _single;

        [STAThread]
        private static void Main()
        {
            // 单实例：重复双击不开第二个窗口，避免多份 WebView2 占资源。
            bool createdNew;
            _single = new Mutex(true, "DaVinciToolbox.GUI.SingleInstance", out createdNew);
            if (!createdNew)
            {
                MessageBox.Show("工具箱已经在运行了。", "提示", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            Application.EnableVisualStyles();
            Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
            Application.SetCompatibleTextRenderingDefault(false);

            // 全局异常兜底：出错写日志 + 友好提示，不让界面直接消失。
            Application.ThreadException += (s, e) => Fatal(e.Exception);
            AppDomain.CurrentDomain.UnhandledException += (s, e) => Fatal(e.ExceptionObject as Exception);

            Application.Run(new MainForm());
            GC.KeepAlive(_single);
        }

        private static void Fatal(Exception ex)
        {
            try
            {
                string dir = System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "logs");
                System.IO.Directory.CreateDirectory(dir);
                string log = System.IO.Path.Combine(dir, "gui-error.log");
                System.IO.File.AppendAllText(log,
                    "[" + DateTime.Now.ToString("s") + "] " + (ex == null ? "未知错误" : ex.ToString()) + Environment.NewLine);
                MessageBox.Show("程序遇到错误，但已记录到 logs\\gui-error.log。\n界面可继续使用；如果异常反复出现请反馈。",
                    "出错了", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            catch { }
        }
    }
}
