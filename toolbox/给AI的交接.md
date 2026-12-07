# 给接手 AI 的交接（读这一份即可，不用通读全部源码）

> 本文件是**唯一入口**。目标：让另一个 AI 用最少 token 理解项目、知道改哪里、避开已知的坑。
> 用户偏好：**不要全读源码**；按需读下方「分级阅读清单」指定的文件。

---

## 1. 一句话定位

解决双显卡机器上达芬奇的「假 FULL」报错：让 CUDA 和 OpenGL 都落在**无物理接口的 NVIDIA 算卡**上。
根因：CUDA 在算卡、OpenGL 在物理显示卡 → 跨卡 interop 握手失败 → 达芬奇误译成 "GPU memory is full"。
破局：**启动瞬间只留虚拟屏（挂在算卡上）→ GL context 固化到算卡 → 主界面就绪后恢复物理屏**。context 一旦建好就不会变。

**适用前提（不满足就没救，别硬改）**：一块带物理接口的显示卡 + 一块无物理接口的 NVIDIA 算卡（Tesla V100 等）。单卡、两卡都有接口、第二卡非 NVIDIA → 不支持。

**成功判据**（写日志/判定必须用这个）：`GL_LANDED_ON=NVIDIA Tesla V100` + `INTEROP=initialized` + `FULL_ERROR=False` + 日志出现 `Launching project manager`。

---

## 2. 分级阅读清单（省 token 的关键）

| 级别 | 文件 | 行数 | 什么时候读 |
|---|---|---|---|
| **必读** | `给AI的交接.md`（本文件） | ~150 | 永远先读 |
| **必读** | `lib/common.ps1` | 799 | 所有检测/配置/路径/守卫的公共函数都在这，改任何脚本前先读它 |
| **必读** | `launch.ps1` | 477 | 核心启动时序，假 FULL 修复的主逻辑 |
| 按需 | `GUI/MainForm.cs` | 387 | 改 GUI 按钮/日志区/窗口尺寸时 |
| 按需 | `GUI原型.html` | 381 | 改界面外观时（WebView2 加载它，改它不用重新编译壳） |
| 按需 | `lib/screen-clean.ps1` / `play-clean.ps1` / `vdd-exit-guard.ps1` / `emergency.ps1` | 92/128/120/215 | 改清屏/守卫逻辑时 |
| 按需 | `headless-stream.ps1` | 223 | 改单卡无头串流模式时 |
| 按需 | `lib/timing.ps1` + `launch-timing.json` | 127 | 改黑屏等待/耗时标定时 |
| 跳过 | `*.log` `*.txt`(结果) `*.pid` `*.flag` `launch-history.jsonl` | — | 运行产物/历史，不是源码 |
| 跳过 | `GUI/编译说明.txt` `工具说明.md` | — | 面向用户的说明，本文件已覆盖技术要点 |

**整个项目约 6000 行；上面两个"必读"加起来约 1300 行就够了。**

---

## 3. 目录结构

```
VDD工具箱/
├─ 入口：启动工具箱.bat / 全自动启动.bat / 省心启动.bat / 紧急恢复.bat（纯 ASCII）
├─ 主程序：达芬奇算力卡工具箱.exe（68.7MB，.NET 运行时自包含，但**不含脚本**——必须与下面源码同目录才能运行）
├─ GUI原型.html          ← 界面本体（WebView2 加载，改它不用编译）
├─ GUI/                  ← C# 薄壳源码（MainForm/ScriptRunner/Program/csproj/manifest）
├─ lib/common.ps1        ← 公共库（核心）
├─ lib/*.ps1             ← 配屏/清屏/守卫/计时/安装/窗口 等子模块
├─ lib/zako-ctl.py       ← Zako 驱动 IOCTL 控制（需 Python）
├─ tools/nefconw.exe     ← 装 MTT VDD 用（自带，免联网）
├─ tools/python/         ← 自带绿色 Python 3.13（zako-ctl.py 用；Find-PythonExe 优先找它）
└─ *.ps1                 ← 各功能脚本（menu/launch/auto/quick/zako/... ）
```

---

## 4. 架构与数据流

- **入口层**：BAT 提权 → `menu.ps1`（中文菜单）或各功能脚本；GUI exe → WebView2 加载 `GUI原型.html` → JS `postMessage` → C# `MainForm.RunAction` → 隐藏窗口跑 ps1 → 输出回写日志区。
- **GUI 协议**：JS 只发**纯字符串** `'ready'` / `'act:按钮名'`；C# 用 `JsonSerializer.Deserialize<string>` 解析。**不要改成 JSON 对象**（WebMessageAsJson 对对象兼容有问题）。
- **WebView2 加载方式**：`SetVirtualHostNameToFolderMapping("toolbox.local", root)` → 导航 `http://toolbox.local/GUI原型.html`。**不能用 file://**（postMessage 被禁）。
- **公共库**：几乎所有脚本 `. common.ps1`；脚本用 `if ($MyInvocation.InvocationName -ne '.')` 保护交互菜单，dot-source 时不进菜单。
- **配置**：MTT 在 `C:\VirtualDisplayDriver\vdd_settings.xml`；Zako 在 `C:\Program Files\Sunshine\config\vdd_settings.xml`（**仅管理员可写**，普通权限清理会报"配置恢复失败"）。默认 `count=0`（只装驱动不出屏），启动按需改 1，播完回 0。

---

## 5. 铁律（违反会出事，别自作聪明改）

1. **绝不禁用物理显卡驱动**（设备管理器里禁用 = 物理屏黑）。切屏只用 `DisplaySwitch /external` / `/extend`。
2. **虚拟屏驱动本身绝不禁用/卸载**（会拖死系统）。
3. **串流保护**：只有 `Test-SunshineStreaming` 判定**真有活动会话**或 `stream-mode.flag` 置位时才不碰 Zako；**不能用"Sunshine 进程在不在"判断**（它是常驻服务，进程一直在）——这是历史上"卡死 + 虚拟屏残留"的根因，已修。
4. **串流中绝不碰 Zako**（不改配置/不 RELOAD/不 DESTROY），但无会话时必须正常清理，否则残留占用。
5. **守卫/看门狗必须自退**：按 ENTER / 点 X / 达芬奇退出后都要收干净，不留孤儿进程。
6. **GUI 调脚本一律带 `-NoPause`**（无控制台 Read-Host 会永久卡死）；危险脚本还要带 `-AssumeYes`（GUI 已有 MessageBox 确认）。
7. **BAT 纯 ASCII**；ps1 一律 UTF-8 **BOM**；Qt/编码坑别踩回去。
8. **黑屏等待用实测值**：`launch-timing.json` measuredSeconds=67.1（实测最小成功值），waitSeconds=128 是上限。**别写死 10~15 秒**。

---

## 6. 当前状态（已验证）

- 30 个 ps1 语法 0 错误；BAT 全 ASCII；exe 68.7MB 自包含 .NET 运行时（但**界面和按钮都依赖同目录的 GUI原型.html + ps1 + lib + tools**，单独 exe 双击打不开界面，这是设计如此不是 bug）。
- GUI 实测：正规桌面启动正常，二级页底部日志坞常驻，日志可滚动/复制/清空/跟随，窗口铺满屏幕 92%。
- 检测更新地址：`https://github.com/difaandailisi/davinci-nvidia-compute-toolbox`（**当前无正式 Release**，API 返回 404 时脚本会优雅显示仓库地址）。作者 B站「水芙的达芬奇」。
- 已知环境：RX580（物理）+ Tesla V100-SXM2-16GB（算卡）；Sunshine Foundation 杂鱼分支；配对 3 台设备。

---

## 7. 踩过的坑（别重犯）

- `PublishTrimmed` + WinForms 不兼容（NETSDK1175）→ 用 `EnableCompressionInSingleFile` 压体积（157MB→68MB）。
- C# verbatim string `@"..."` 内的 JS 文字**禁止 ASCII 双引号**（会提前闭合字符串，编译报一堆 CS1002/CS1012）；用单引号/中文标点。
- WebView2 桥接：不能用 `AddScriptToExecuteOnDocumentCreatedAsync`（本机挂起），改在 `DOMContentLoaded` 里 `ExecuteScriptAsync` 注入。
- 脚本输出必须 `[Console]::OutputEncoding=UTF8`，否则中文变 GBK 乱码。
- 提权 GUI 进程占着 exe 时普通权限杀不掉、也覆盖不了 → `Rename-Item` 旧 exe 再 Copy 新 exe 可绕过。
- 清残留标志：重启后 PID 文件里的进程早没了，但标志还在会让菜单误报"Zako 被占用" → 清理时按 PID 存在性判断，过期就删。

---

## 8. 未完成 / 待办（接手优先看）

1. 真机 UAC 提权后的完整链路、真实平板/手机 Moonlight 串流未实机验证（自动化环境权限不够）。
2. GitHub 仓库目前无 Release，将来发版后 `update.ps1` 会自动对比版本（本地版本在 `version.txt`，当前 v1.0）。
3. Zako IOCTL 需要管理员权限（写 `C:\Program Files\Sunshine\config` + 驱动控制口），普通权限会报 `err=5`，这是设计使然不是 bug。

---

## 9. 改代码的最短路径

- 改**界面/按钮外观** → 只改 `GUI原型.html`，不用编译。
- 改**按钮做什么** → `GUI/MainForm.cs` 的 `Actions` 字典（按钮名 → 脚本 + 参数）。
- 改**启动时序/判据** → `launch.ps1`。
- 改**检测/公共函数** → `lib/common.ps1`。
- 改完**必须**：`dotnet publish`（用 `C:\Users\33607\AppData\Local\Temp\dotnet-sdk-portable\dotnet.exe`，`SelfContained=true`）→ 替换根目录 exe；ps1 语法校验 `[System.Management.Automation.Language.Parser]::ParseFile`；BAT 纯 ASCII 校验。
