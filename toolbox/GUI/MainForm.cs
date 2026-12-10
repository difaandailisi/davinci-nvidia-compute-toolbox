using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace DaVinciToolbox.GUI
{
    /// <summary>
    /// 薄壳主窗体：WebView2 加载 GUI原型.html，JS 按钮通过 postMessage 调宿主，
    /// 宿主隐藏窗口跑现有 ps1（脚本一行不改），输出回写界面日志区。
    /// 资源约束：事件驱动，无 while 轮询；状态检测 60 秒缓存；日志上限 200 行；脚本跑完即退。
    /// </summary>
    public sealed class MainForm : Form
    {
        private WebView2 _web;
        private ScriptRunner _runner;
        private string _root;          // 工具箱根目录（exe 的上一级）
        private DateTime _lastDetect = DateTime.MinValue;
        private bool _webReady = false;
        private readonly Queue<string> _pendingMsgs = new Queue<string>();

        // 按钮 data-act -> 脚本 + 参数。所有脚本都已存在，这里只做映射，不改脚本。
        private static readonly Dictionary<string, (string script, string args, bool dangerous)> Actions =
            new Dictionary<string, (string, string, bool)>
        {
            ["省心启动"]      = ("quick.ps1",                   "-NoPause",                    false),
            ["全自动启动"]    = ("auto.ps1",                    "-Auto -NoPause -NoSound",      false),
            ["无头串流启动"]  = ("headless-stream.ps1",         "-Auto -NoPause",              false),
            ["退出串流模式"]  = ("headless-stream.ps1",         "-ExitMode -NoPause",          true),
            ["直接启动"]      = ("launch.ps1",                  "-Auto -NoSound -NoPause",     false),
            ["一键向导"]      = ("wizard.ps1",                  "",                            false),
            ["黑屏提示预览"]  = ("launch.ps1",                  "-Preview -NoPause",           false),
            ["环境检测"]      = ("detect.ps1",                  "-NoPause",                    false),
            // 2026-12-11 新增的 GL/LCD 探测注册入口已按用户要求隐藏（launch.ps1 内仍静默执行注册，界面不显示）。
            ["检测 Sunshine 的 Zako"] = ("inspect-sunshine-zako.ps1", "-NoPause",              false),
            ["虚拟屏开关"]    = ("control.ps1",                 "",                            false),
            ["Zako 控制"]     = ("zako.ps1",                    "",                            false),
            ["虚拟驱动安装"]  = ("install.ps1",                 "",                            true),
            ["紧急守卫"]      = ("emergency.ps1",               "",                            true),
            ["诊断报告"]      = ("diagnose.ps1",                "-NoPause",                    false),
            ["启动历史"]      = ("history.ps1",                 "-NoPause",                    false),
            ["检查更新"]      = ("update.ps1",                  "-NoPause -Open",              false),
            ["一键清残留"]    = ("reset-stuck.ps1",             "-NoPause -AssumeYes",         true),
            // 危险脚本 GUI 已有 MessageBox 二次确认，脚本内 Confirm() 在隐藏窗口会 Read-Host 报错，
            // 必须同时传 -AssumeYes 跳过脚本内确认。
            ["清理痕迹"]      = ("cleanup.ps1",                 "-NoPause -AssumeYes",         true),
            ["传统菜单"]      = ("启动工具箱.bat",              "",                            false),
        };

        // 这些是交互式菜单脚本（内部 Read-Host 选 1/2/3...），必须弹可见控制台，
        // 否则 GUI 隐藏窗口下 Read-Host 永久阻塞 = 卡死。
        private static readonly System.Collections.Generic.HashSet<string> InteractiveActions =
            new System.Collections.Generic.HashSet<string>(StringComparer.Ordinal)
        {
            "一键向导", "虚拟屏开关", "Zako 控制", "虚拟驱动安装", "紧急守卫", "传统菜单"
        };

        public MainForm()
        {
            _root = FindToolboxRoot();
            Text = "达芬奇算力卡工具箱";
            // 尽量铺满：默认取屏幕可用区的 92%，上限 1600×1000；小屏也能缩到 980×700
            var area = Screen.PrimaryScreen.WorkingArea;
            int w = Math.Min(1600, (int)(area.Width * 0.92));
            int h = Math.Min(1000, (int)(area.Height * 0.92));
            Width = Math.Max(980, w); Height = Math.Max(700, h);
            MinimumSize = new Size(980, 700);
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = System.Drawing.Color.FromArgb(11, 16, 23);

            _runner = new ScriptRunner();
            _runner.OutputLine += OnScriptOutput;
            _runner.Completed += OnScriptCompleted;

            InitializeWebView();
        }

        /// <summary>找工具箱根目录（有 GUI原型.html 的那层）。
        /// 多起点 + 8 层：兼容①正式单文件 EXE 在根目录；②build 产物在 bin\Debug\net8.0-windows\win-x64（向上 5 层）；
        /// ③单文件自解压导致 BaseDirectory 指向临时目录时，用 EXE 真实路径兜底。
        /// </summary>
        private string FindToolboxRoot()
        {
            var starts = new List<string>();
            try { starts.Add(AppDomain.CurrentDomain.BaseDirectory); } catch { }
            try
            {
                var mod = Process.GetCurrentProcess().MainModule;
                if (mod != null && !string.IsNullOrEmpty(mod.FileName))
                    starts.Add(Path.GetDirectoryName(mod.FileName));
            }
            catch { }
            try { starts.Add(Environment.CurrentDirectory); } catch { }

            foreach (var start in starts)
            {
                if (string.IsNullOrEmpty(start)) continue;
                var dir = new DirectoryInfo(start);
                for (int i = 0; i < 8 && dir != null; i++, dir = dir.Parent)
                {
                    if (File.Exists(Path.Combine(dir.FullName, "GUI原型.html"))) return dir.FullName;
                }
            }
            return AppDomain.CurrentDomain.BaseDirectory;
        }

        private async void InitializeWebView()
        {
            WriteDiag("初始化开始");
            try
            {
                _web = new WebView2 { Dock = DockStyle.Fill, BackColor = System.Drawing.Color.FromArgb(11, 16, 23) };
                Controls.Add(_web);

                var envOpts = new CoreWebView2EnvironmentOptions("--disable-features=TranslateUI");
                string userData = Path.Combine(Path.GetTempPath(), "DaVinciToolboxGUI");
                WriteDiag("创建 WebView2 环境…");
                await _web.EnsureCoreWebView2Async(await CoreWebView2Environment.CreateAsync(null, userData, envOpts));
                WriteDiag("WebView2 环境就绪");

                _web.CoreWebView2.NewWindowRequested += (s, e) =>
                {
                    // 作者链接/反馈链接：用系统默认浏览器打开，不劫持到 WebView 内。
                    e.Handled = true;
                    try { Process.Start(new ProcessStartInfo(e.Uri) { UseShellExecute = true }); } catch { }
                };
                _web.CoreWebView2.WebMessageReceived += (s, e) => HandleWebMessage(e.WebMessageAsJson);

                // 桥接脚本在 DOMContentLoaded 时用 ExecuteScriptAsync 注入。
                // 注意：AddScriptToExecuteOnDocumentCreatedAsync 在部分 WebView2 环境下会挂起（实测卡死），
                // 所以不用它；DOMContentLoaded 事件里注入已足够可靠。
                _web.CoreWebView2.DOMContentLoaded += (s, e) =>
                {
                    try { _web.ExecuteScriptAsync(BridgeScript()); } catch { }
                };
                WriteDiag("桥接注入已挂到 DOMContentLoaded");

                // 关键：用【虚拟主机名映射】把工具箱目录挂到 http://toolbox.local/。
                // 不能直接用 file:// —— WebView2 在 file:// 下 chrome.webview.postMessage 被禁，
                // 按钮点击发不出消息（实测坑）。虚拟 http 主机是官方推荐做法，postMessage 完全可用。
                string htmlPath = Path.Combine(_root, "GUI原型.html");
                if (File.Exists(htmlPath))
                {
                    _web.CoreWebView2.SetVirtualHostNameToFolderMapping(
                        "toolbox.local", _root, CoreWebView2HostResourceAccessKind.Allow);
                    _web.Source = new Uri("http://toolbox.local/GUI%E5%8E%9F%E5%9E%8B.html");
                }
                else
                {
                    _web.NavigateToString("<html><body style='background:#0b1017;color:#fff;font-family:sans-serif;padding:40px'>找不到 GUI原型.html，请把 exe 放在工具箱目录内。</body></html>");
                }
                WriteDiag("已导航 HTML: " + htmlPath);
                _webReady = true;

                // 自检：把 WebView2 内部 DOM 状态写日志（不依赖截图，确认界面是否真的加载成功）
                _ = SelfCheckAsync();
            }
            catch (Exception ex)
            {
                MessageBox.Show("界面初始化失败：" + ex.Message + "\n\n请确认已安装 WebView2 运行时。", "启动失败", MessageBoxButtons.OK, MessageBoxIcon.Error);
                WriteDiag("初始化异常: " + ex);
            }
        }

        /// <summary>自检：读 WebView2 内部 DOM 状态写日志，验证界面是否加载成功。</summary>
        private async Task SelfCheckAsync()
        {
            try
            {
                await Task.Delay(800);
                string title = await _web.ExecuteScriptAsync("document.title");
                string buttons = await _web.ExecuteScriptAsync("document.querySelectorAll('[data-act]').length.toString()");
                string ready = await _web.ExecuteScriptAsync("(window.__guiBridgeReady ? 'yes' : 'no')");
                string cv = await _web.ExecuteScriptAsync("(typeof window.chrome !== 'undefined' && window.chrome.webview && typeof window.chrome.webview.postMessage === 'function') ? 'yes' : 'no'");
                string url = await _web.ExecuteScriptAsync("location.href");
                WriteDiag("DOM title=" + title + " buttons=" + buttons + " bridgeReady=" + ready + " chromeWebView=" + cv + " url=" + url);
            }
            catch (Exception ex) { WriteDiag("自检失败: " + ex.Message); }
        }

        private void WriteDiag(string msg)
        {
            try
            {
                string dir = Path.Combine(_root, "logs");
                Directory.CreateDirectory(dir);
                File.AppendAllText(Path.Combine(dir, "gui-diag.log"),
                    "[" + DateTime.Now.ToString("s") + "] " + msg + Environment.NewLine);
            }
            catch { }
        }

        /// <summary>
        /// 注入桥接 JS：覆盖原型的"仅演示"点击处理，改为 postMessage 给宿主；
        /// 同时提供 window.__guiLog / __guiStatus 供宿主回写。
        /// </summary>
        private static string BridgeScript()
        {
            return @"
(function(){
  if (window.__guiBridgeReady) return;
  window.__guiBridgeReady = true;
  window.__logFollow = true;
  window.__guiLog = function(msg, cls){
    var log = document.getElementById('log'); if(!log) return;
    var l=document.createElement('div'); l.className='l';
    var t=document.createElement('span'); t.className='t';
    var d=new Date(); t.textContent='['+String(d.getHours()).padStart(2,'0')+':'+String(d.getMinutes()).padStart(2,'0')+':'+String(d.getSeconds()).padStart(2,'0')+']';
    var m=document.createElement('span'); m.className='m'+(cls?' '+cls:''); m.textContent=msg;
    l.appendChild(t); l.appendChild(m); log.appendChild(l);
    while(log.children.length>500) log.removeChild(log.firstChild);
    if(window.__logFollow!==false) log.scrollTop=log.scrollHeight;
  };
  window.__guiStatus = function(id, text){ var el=document.getElementById(id); if(el) el.textContent=text; };
  window.__guiBusy = function(on){
    document.querySelectorAll('[data-act]').forEach(function(b){ b.style.opacity = on ? '0.5' : ''; });
  };
  function bind(){
    // capture 阶段拦截，stopImmediatePropagation 阻止原型的演示日志监听
    document.querySelectorAll('[data-act]').forEach(function(b){
      b.addEventListener('click', function(ev){
        ev.stopImmediatePropagation();
        window.chrome.webview.postMessage('act:' + b.getAttribute('data-act'));
      }, true);
    });
    // 日志工具按钮：复制/清空/跟随。capture 拦截原型监听（否则会往日志写演示文字）。
    var log = document.getElementById('log');
    var followBtn = document.getElementById('followBtn');
    var copyBtn = document.getElementById('copyBtn');
    var clearBtn = document.getElementById('clearBtn');
    if(followBtn) followBtn.addEventListener('click', function(ev){
      ev.stopImmediatePropagation();
      window.__logFollow = !window.__logFollow;
      followBtn.textContent = '跟随：' + (window.__logFollow ? '开' : '关');
      if(window.__logFollow && log) log.scrollTop = log.scrollHeight;
    }, true);
    if(clearBtn) clearBtn.addEventListener('click', function(ev){
      ev.stopImmediatePropagation();
      if(log) log.innerHTML = '';
    }, true);
    if(copyBtn) copyBtn.addEventListener('click', function(ev){
      ev.stopImmediatePropagation();
      if(!log) return;
      var text = Array.prototype.map.call(log.children, function(c){ return c.textContent; }).join('\n');
      var ta = document.createElement('textarea');
      ta.value = text; ta.style.position='fixed'; ta.style.opacity='0';
      document.body.appendChild(ta); ta.select();
      var ok = false;
      try { ok = document.execCommand('copy'); } catch(e) {}
      document.body.removeChild(ta);
      copyBtn.textContent = ok ? '已复制 ✓' : '复制失败';
      setTimeout(function(){ copyBtn.textContent = '复制日志'; }, 1500);
    }, true);
    window.chrome.webview.postMessage('ready');
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', bind);
  else bind();
})();";
        }

        private void HandleWebMessage(string webMessageAsJson)
        {
            try
            {
                // JS 发的是纯字符串（'ready' / 'act:xxx'），WebMessageAsJson 会把它 JSON 编码，
                // 例如 "act:环境检测"。用 System.Text.Json 反序列化成 string 即可，不做复杂对象解析。
                string msg = JsonSerializer.Deserialize<string>(webMessageAsJson);
                if (string.IsNullOrEmpty(msg)) return;
                WriteDiag("收到JS消息: " + msg);

                if (msg == "ready")
                {
                    LogLine("界面已就绪 · 正在检测环境…", "ok");
                    _ = DetectStatusAsync();
                    return;
                }
                if (msg.StartsWith("act:", StringComparison.Ordinal))
                {
                    RunAction(msg.Substring(4));
                }
            }
            catch (Exception ex) { LogLine("[错误] 消息解析失败：" + ex.Message, "err"); WriteDiag("消息解析失败: " + ex.Message + " raw=" + webMessageAsJson); }
        }

        private void RunAction(string act)
        {
            WriteDiag("按钮点击: " + act);
            // 非脚本动作：界面内部处理
            if (act == "反馈 / 提 Issue") return;

            if (!Actions.TryGetValue(act, out var a))
            {
                LogLine("未知动作：" + act, "err");
                return;
            }

            if (_runner.IsRunning)
            {
                LogLine("还有脚本在运行，请等它结束再点。", "warn");
                return;
            }

            string script = Path.Combine(_root, a.script);
            if (!File.Exists(script))
            {
                LogLine("脚本不存在：" + a.script + "（请确认 exe 与脚本在同一工具箱目录）", "err");
                return;
            }

            if (a.dangerous)
            {
                var r = MessageBox.Show("「" + act + "」会改变系统状态，确定继续吗？", "请确认", MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
                if (r != DialogResult.Yes) { LogLine("已取消：" + act, "warn"); return; }
            }

            if (InteractiveActions.Contains(act))
            {
                LogLine("▶ " + act + " —— 弹出独立控制台窗口（里面有菜单，用完关窗口即可）", "hl");
                _runner.RunVisible(script, a.args);
                return;
            }

            LogLine("▶ " + act + " —— " + a.script, "hl");
            Eval("window.__guiBusy && window.__guiBusy(true)");
            _runner.Run(script, a.args);
        }

        private void OnScriptOutput(string line)
        {
            if (string.IsNullOrWhiteSpace(line)) return;
            BeginInvoke(new Action(() => LogLine(line, Classify(line))));
        }

        private void OnScriptCompleted(int code)
        {
            BeginInvoke(new Action(() =>
            {
                Eval("window.__guiBusy && window.__guiBusy(false)");
                LogLine("■ 任务结束（退出码 " + code + "）", code == 0 ? "ok" : "err");
            }));
        }

        /// <summary>按脚本输出里的标记给日志上色（[OK]/[!]/[错误]）。</summary>
        private static string Classify(string line)
        {
            if (line.Contains("[OK]") || line.Contains("SUCCESS")) return "ok";
            if (line.Contains("[!]") || line.Contains("[WARN]") || line.Contains("[警告]")) return "warn";
            if (line.Contains("[错误]") || line.Contains("[ERR]") || line.Contains("ERROR")) return "err";
            return "";
        }

        private void LogLine(string text)
        {
            LogLine(text, "");
        }

        private void LogLine(string text, string cls)
        {
            string js = "window.__guiLog && window.__guiLog(" + Quote(text) + "," + Quote(cls) + ")";
            Eval(js);
        }

        private static string Quote(string s)
        {
            if (s == null) s = "";
            return JsonSerializer.Serialize(s);
        }

        private void Eval(string js)
        {
            if (_webReady && _web != null && _web.CoreWebView2 != null)
            {
                try { _web.ExecuteScriptAsync(js); } catch { }
            }
        }

        /// <summary>
        /// 开窗时跑一次只读检测填状态区，带 60 秒缓存（PnP 查询慢，不能频繁跑）。
        /// 用 ScriptRunner 抓输出不弹窗；这里仅示范性更新日志，真实状态字段由脚本输出解析。
        /// </summary>
        private async Task DetectStatusAsync()
        {
            if (DateTime.Now - _lastDetect < TimeSpan.FromSeconds(60)) return;
            _lastDetect = DateTime.Now;
            string detect = Path.Combine(_root, "detect.ps1");
            if (!File.Exists(detect)) return;
            // 只读检测也在隐藏窗口跑，输出直接进日志区（用户能看到明细）
            await Task.Run(() => _runner.Run(detect, "-NoPause"));
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            // 关窗：只停自己拉起的脚本进程，绝不碰达芬奇/Zako（串流保护铁律）。
            try { _runner.Stop(); } catch { }
            base.OnFormClosing(e);
        }
    }
}
