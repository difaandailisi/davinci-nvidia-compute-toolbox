# 达芬奇算力卡工具箱 · 原生版（Rust）最终指令

> 给接手 AI 的自包含指令。前面所有讨论已整合进这份文档，不用翻聊天记录。
> 用户上下文有限——**不要问用户能自己查到的问题，不要反复确认已定的事**。
>
> ⚠️ **优先级声明**：本文件是**最终版**。若与仓库里其他三份"给AI看"文档冲突，**以本文件为准**——
> 尤其是《Windows原生软件开发规范》里的"单个 wbh.exe / 7 功能合一 / 不拆 exe"那套已作废，
> 最终形态是**拆多 exe + wbh-core 共享库分层**（见本文件第 1 节）。行为铁律和 Windows 合规规则仍然有效。

---

## 0. 一句话现状与任务

现状：`wbh-core` 共享库已经写过一部分（`license.rs` / `drivermode.rs` / `setupapi.rs` / `gdi.rs` / `gpu.rs` / `paths.rs` / `lib.rs` / `types.rs` 等），`wbh-detect.exe` 原型已在做。

任务：**继续把它做完**，按下面锁定的架构和判据，不再改方案。

---

## 1. 最终形态（已锁定，别再改）

**多个单职责 exe + `wbh-core` 共享库分层**。（曾经考虑过的"单个 wbh.exe 7 功能合一"已作废，别再提。）

### 1.1 两层架构

```
wbh-core（共享库，重复能力只写一次，所有 exe 调用）
├─ 检测：SetupAPI 找卡 / GDI 判出屏 / 6 条判据 / 两种模式识别
│        / 虚拟驱动状态 / 达芬奇路径 / Sunshine 串流日志判断
├─ 授权：Studio 两级判据（Resolve_License.txt + dongle 弱判 / 1144 端口强判）
├─ 驱动模式：nvidia-smi 查 WDDM/TCC
├─ 基础设施：日志 / 配置 / 状态文件 / CLI 参数解析框架
│           / 子进程封装（nvidia-smi、nefconw）/ W 版 API / 字符串路径工具
└─ 数据结构：对齐 detect.ps1 的 $report 字段

每个 exe（薄壳，只写自己特有的，其余全调 core）
├─ wbh-detect.exe     检测（只读，验证切片，先做）
├─ wbh-launch.exe     一键启动（检测→配屏→启动→等判据→恢复→清屏）
├─ wbh-zako.exe       虚拟屏控制（绑卡/出屏/解绑/交还）
├─ wbh-emergency.exe  紧急恢复（热键守卫）
├─ wbh-headless.exe   无头串流（模式 B）
└─ wbh-cleanup.exe    清残留
```

**关于/介绍**（软件说明、作者主页、版本更新）不做独立 exe，做成每个 exe 里共享的 about 模块（源码放 `wbh-core`，各 exe 调用）。

### 1.2 硬性要求

- **检测判据只存在 `wbh-core` 一份**，任何 exe 不许复制粘贴。
- 每个 exe 的 `main.rs` 尽量薄：只做"解析参数 → 调 core → 输出结果"。
- 发现两个 exe 写了相同代码 → 立刻下沉到 `wbh-core`。
- **双模式**：无参数出 GUI，带参数走 CLI。CLI 和 GUI 共用 core，行为一致。
- 所有 exe 不签名；全程 W 版 API；中文路径实测不乱码；单实例 Mutex。

### 1.3 拆多带来的两个必做题（别忽略）

1. **跨 exe 状态**：守卫/看门狗/`stream-mode` 标志不再同进程共享。
   用 `%APPDATA%\wbh\state\` 下的状态文件传递，读写加锁，别用全局变量或 IPC 复杂化。
2. **提权**：`emergency` 的热键守卫因 UIPI 必须与达芬奇同权限 → 单独 `requireAdministrator`
   或按需提权 helper；其余 exe 保持 `asInvoker`。这个例外写进 README。

---

## 2. 检测模块怎么实现（核心，最易错）

### 2.1 取数分工——SetupAPI 认硬件，GDI 判出屏

- **SetupAPI 枚举 PCI 设备**（显示适配器 GUID）：只管"系统里有几张 GPU、硬件 ID、厂商、是不是 NVIDIA"。
  看 PCI 总线，跟驱动模式无关——Tesla V100 在 TCC 模式下 DXGI/EnumDisplayDevices 都可能看不到，
  SetupAPI 按硬件 ID 一定能枚举到。毫秒级。
- **判"哪张卡在出屏"用 GDI**：`EnumDisplayDevicesW` + `EnumDisplaySettingsExW(ENUM_CURRENT_SETTINGS)`
  读当前分辨率，等价脚本版 `CurrentHorizontalResolution>0`，毫秒级。
  GDI 的 DeviceID 是 SetupAPI InstanceId 的前缀，用 `device_ids_match` 关联。
  SXM2 无物理输出口、GDI 读不到 → 正好判"无活动输出 = 算卡"，**但这 ≠ TCC**。
- **不用 WMI 做主检测**：慢（200ms～2 秒、首次更久），开窗即检测卡顿。
  WMI 只作辅助：补 SetupAPI/GDI 给不了的——设备状态/问题码、驱动日期。
- **不用 EnumDisplayDevices 判"有没有算卡"**：可见性随驱动模式变，WDDM 下无接口卡可能作为
  无 output 的 adapter 出现，TCC 下完全看不到，还混入镜像驱动/伪设备。

### 2.2 "照搬"的含义（别误解）

"照搬脚本版" = 照抄它的**判据规则**，不是用脚本语言写。
- 规则（分辨率>0 算有屏、仅虚拟屏按非 NVIDIA 推断、Zako 以 IOCTL 为准、绑卡三重证据）
  = 几个 if 判断，跟语言无关，照抄，别自己发明。
- 代码 = 全部用 Rust + Win32 自己写，脚本一个都不调。
- 不照抄规则的后果：自己去猜就会用窗口标题/进程名判断，这些都是实测踩过的坑。

### 2.3 判据规则——照抄 common.ps1，逐条对齐（一个别改）

1. **算卡判定**（`Get-ComputeGpu` :106）：NVIDIA 卡且无活动分辨率 = 无物理接口的算卡（IsCompute=true）；
   有活动分辨率 = 挂着物理屏的显示卡。
   脚本注释明确 `Get-PnpDevice + Get-PnpDeviceProperty` 在本机要几十秒，别再用。
2. **排除虚拟适配器**：命中 VirtualAdapterPattern 的卡一律跳过，不把 MTT/Zako 虚拟屏当物理卡或算卡。
3. **双显卡拓扑**（`Test-TargetTopology` :123）：
   - compute = NVIDIA 且无活动分辨率；display = 有活动分辨率的卡（任意厂商）；
     ready = compute>0 且 display>0。
   - 边界：仅虚拟屏模式下物理分辨率可能为空 → display 按"非 NVIDIA 的实体适配器"型号推断，
     并注明"物理显示器可能离线，显示卡按型号推断"（:135-139）。这条必须有，否则误判。
4. **单卡无头拓扑**（`Test-HeadlessTopology` :758）：compute==1 且 display==0 才 ready；
   compute>1 提示"按单卡设计请确认"；display>0 提示"有物理屏其实用全自动更好"。
5. **Zako 出屏判据**（:397-401）：以 CREATEMONITOR 的 IOCTL 成功为准，
   不能只靠 `Win32_DesktopMonitor`——它对 Zako 枚举不稳定。
   MTT 出屏才用 `Get-VirtualMonitors` 里 Kind=MTT 且 Status=OK 判。
6. **Zako 绑卡验证**（`Get-ZakoBindingVerified` :782）：三重证据才算真绑上——
   配置 friendlyname 命中目标算卡 + 设备在线 +（若有 monitor）屏在线；目标算卡缺省取第一张 IsCompute 卡。

### 2.4 两种合法模式（别写死成双显卡）

- **模式 A · 双显卡「假 FULL」修复**：一张带接口显示卡 + 一张无接口 NVIDIA 算卡，
  走虚拟屏方案，启动瞬间骗 GL context 落到算卡。
- **模式 B · 单卡无头串流**：只有一张无接口 NVIDIA 算卡、无物理屏，
  那张卡天然是 GL 落点，无需虚拟屏，绑卡+启达芬奇+串流即可——是"绕开"不是"修复"，合法。

"能不能用"的判定按两种模式分别给结论，都不满足才报"不支持"。
原型的双显卡横幅是提示，不是"单卡不支持"的硬性拒绝，别写成一刀切。

### 2.5 型号优先级链（SXM2 关键）

`GDI DeviceString > SetupAPI DeviceDesc > 注册表 DriverDesc（winreg）> 泛化 "NVIDIA"`

**关键**：SXM2 在 GDI 里读不到名字，必须走 SetupAPI/注册表补准确型号
（如 "NVIDIA Tesla V100 SXM2 32GB"），绝不退回泛化 "NVIDIA"。
驱动版本：SetupAPI `DEVPKEY_Device_DriverVersion` 优先，注册表 `DriverVersion` 兜底（winreg）。
物理卡（AMD）不在 `compute_gpu`（只收 NVIDIA），单独用 `display_gpus` 采集，
否则 GUI"物理卡驱动"会显示"—"。

### 2.6 驱动模式 WDDM/TCC

- **只信 `nvidia-smi -q` 的 Driver Model → Current**。实测这版 smi 不支持 `--query-gpu=driver_mode`
  字段（exit=2），所以别用它。
- 辅助证据：注册表 `TCCSupported`（是否支持）、`VgaCompatible`（有无 VGA 口），winreg 读。
- **绝不从 GDI 可见性反推模式**（SXM2 WDDM 无物理口 ≠ TCC）。
- nvidia-smi 只调一次（NVML 不支持并发，重复调用第二次 exit=5 stdout 空），
  带 6 秒超时 + 按序找绝对路径（System32 → NVSMI → 注册表 → 裸命令）；
  调用失败写真实错误到日志，界面显示"未知"，**不报"没卡"**。

### 2.7 Sunshine 串流状态

读日志尾部 `Starting/Stopping streaming session` 事件，
**不用进程名判断**（Sunshine 是常驻服务，进程一直都在——这是历史"卡死+虚拟屏残留"的根因）。
日志路径对比 `detect.ps1` 时确认。

### 2.8 Studio 授权两级判据（多显卡必须 Studio）

免费版 Win/Linux 只支持单 GPU，多显卡必须 Studio 激活，启动前预检。

1. **离线弱判**：`%PROGRAMDATA%\Blackmagic Design\DaVinci Resolve\Support\Resolve_License.txt`
   + USB dongle（驱动文件 + 服务，winreg 原生）。
2. **启动后强判**：连 `127.0.0.1:1144`（脚本 API 端口，仅 Studio + External scripting=Local 才监听）
   → 连得上 = Studio 实锤。
   - 端口不通要区分：装了 Studio 但没开脚本权限（提示去 Preferences→General 开）
     vs 根本没 Studio（提示激活）。
   - Resolve 21.1+ 免费版彻底没脚本能力，判据更干净。

`detect --license` 命令专查此项；`multigpu_gate` 字段在多显卡非 Studio 时给出"别白黑屏"警告。

---

## 3. 原生优先原则（不可破的底线）

默认一切逻辑用 Rust + Win32/标准库原生实现，编译进 exe。非原生手段只在三类情况允许：

1. **白名单**：驱动安装（nefconw + Sunshine install-vdd.bat）、硬件查询（nvidia-smi）。
2. **原生做不到或成本极高**。
3. **实测原生方案慢/错/不稳**。

**绝对禁止**：
- ps1 / Python / WebView2 承载核心业务逻辑。
- reg.exe / netstat / findstr / tasklist 等文本胶水命令（用 winreg / TcpStream / API 原生替代）。
- 子进程无超时、无失败降级。
- 用"API 难用/类型坑"当理由退胶水——那是封装问题，写辅助函数或用封装库解决。

每次用非原生手段，必须在交付报告写：用了什么、为什么原生不行、怎么验证的。

### 3.1 已知遗留（接手后优先替换）

- `tasklist` 查进程（Resolve/Sunshine）——文本胶水，改用 windows crate 的
  `CreateToolhelp32Snapshot` 原生枚举（加 `Win32_System_Diagnostics_ToolHelp` feature）。
- 读文件版本信息用 PowerShell 子进程——改用 windows crate 的 `GetFileVersionInfo` 原生实现，
  去掉这个例外。若实测确实做不了，写清具体报错再保留。

---

## 4. 开发依赖（封装库，别裸写 windows crate）

别裸写 windows crate 的 raw FFI——慢且类型坑多（PWSTR/PCWSTR）。用它：

```bash
cargo add eframe --features glow          # GUI（glow 后端体积小）
# 备选：cargo add native-windows-gui      # 纯 Win32 原生控件，观感更 Windows
cargo add winsafe                          # Win32 安全封装，核心——消灭类型坑
cargo add windows --features Win32_Foundation,Win32_Devices_DeviceAndDriverInstallation,Win32_System_Registry,Win32_UI_WindowsAndMessaging,Win32_Graphics_Dxgi,Win32_System_Threading,Win32_Storage_FileSystem,Win32_Networking_WinSock,Win32_System_Diagnostics_ToolHelp
cargo add winreg                           # 注册表
cargo add sysinfo                          # 系统信息/进程
cargo add serde --features derive
cargo add serde_json
cargo add ureq                             # 检查更新（比 reqwest 轻）
cargo add log
cargo add env_logger
```

**分工**：日常 Win32 走 `winsafe`，特殊 API（SetupAPI 属性、DXGI、DeviceIoControl）才用 `windows crate`，
注册表走 `winreg`。都是编译期依赖，编译进 exe，不破坏单 exe 零运行时。

体积优化：

```toml
[profile.release]
opt-level = "z"
lto = true
strip = true
panic = "abort"
codegen-units = 1
```

镜像：先测速再选最快的，别写死。编译机上跑：

```powershell
curl.exe -s -o NUL -w "rsproxy  %{time_total}s  %{http_code}`n" --max-time 8 "https://rsproxy.cn/index/config.json"
curl.exe -s -o NUL -w "tuna     %{time_total}s  %{http_code}`n" --max-time 8 "https://mirrors.tuna.tsinghua.edu.cn/crates.io-index/config.json"
curl.exe -s -o NUL -w "ustc     %{time_total}s  %{http_code}`n" --max-time 8 "https://mirrors.ustc.edu.cn/crates.io-index/config.json"
curl.exe -s -o NUL -w "official %{time_total}s  %{http_code}`n" --max-time 8 "https://index.crates.io/config.json"
```

写入 `~/.cargo/config.toml`（rsproxy 例）：

```toml
[source.crates-io]
replace-with = "rsproxy-sparse"
[source.rsproxy-sparse]
registry = "sparse+https://rsproxy.cn/index/"
[net]
git-fetch-with-cli = true
```

换镜像后删 `~/.cargo/registry/index/` 下旧缓存再 build。测速快 ≠ 能用，能完整 `cargo build` 才算可用。

---

## 5. 提速规则（用户上下文有限，按这个走）

1. **先只做检测**：跑通"原生取数 → 判据 → JSON 输出 → 和 detect.ps1 对比一致"闭环，再逐个加 exe。
2. **先 CLI 后 GUI**：所有逻辑先在命令行跑对，GUI 最后套，不参与逻辑。判据没过之前，GUI 一行都别写。
3. **判据直接用第 2 节给的**，别自己读 800 行源码找。
4. **写自动对比脚本**：`detect.ps1` vs `wbh-detect.exe --json`，四项结论自动比对，改一次跑一次。
5. **同一处报错重试超过 3 次**：必须换方案并报告，不许死磕。

---

## 6. 编译环境（用户机器实测踩坑）

用户机器**没有 Visual Studio / Windows SDK**，用 GNU toolchain + 完整 MinGW-w64 便携版：

```bash
export PATH="/c/Users/33607/.cargo/bin:$PATH"
# rustup 自带 self-contained 工具链缺 as.exe，dlltool 会 CreateProcess 失败；
# 必须用完整 MinGW（WinLibs 便携版解压在 C:/wbh-build/mingw/mingw64）
export PATH="/c/wbh-build/mingw/mingw64/bin:$PATH"
cd "C:/Users/33607/Documents/达芬奇 计算卡 full修复 工具箱"

# ⚠️ CARGO_TARGET_DIR 必须指到纯 ASCII 路径！
# 否则 MinGW 的 ld 无法处理中文目录名，报 "cannot open output file ...\xb4\xef\xb7\xd2..."
CARGO_TARGET_DIR="C:/wbh-build/target" cargo +stable-x86_64-pc-windows-gnu build --release
```

其他已踩的坑（别踩回去）：
- `wmi 0.13 API`：`con.query::<T>()` 不接受 SQL 参数，类名从 `#[serde(rename)]` 推导。
- `egui 0.29 API`：`Widgets` 无 `selected` 字段；`ui.columns()` 给 `&mut Ui`；`rect.center()` 是方法。
- Rust orphan rule：不能给外部 crate 的类型写 inherent impl，改自由函数。
- egui 默认字体无中文字形，必须加载 `C:/Windows/Fonts/Deng.ttf`。
- crates.io 403 / github.com CONNECT 502：配 rsproxy-sparse 镜像；release 资产下载走 `api.github.com` 拿 URL 再 curl。

---

## 7. 验收标准

### 7.1 判据验收（第一关，过了才往下）

```
wbh-detect.exe --json
```

和原 `detect.ps1` 对比**四项结论**（不是字面格式）：
- 能不能用（Verdict）
- 缺什么（reasons）
- count 值
- 绑卡状态

原脚本基准（用户机器 2026-12-07 实测）：拓扑 OK（AMD RX 580 + Tesla V100）、
达芬奇在 **E 盘**（不能写死盘符）、MTT-ONLY、Verdict=READY-MTT。

已知差异（不影响四项结论）：原脚本 Python 来自工具箱自带 `tools\python\python.exe`；
新程序目录独立，原生版回退到系统 Python 探测。

### 7.2 交付清单

- 每个 exe 的路径 + 功能说明。
- `wbh-core` 模块清单 + 接口设计。
- 四项结论对比结果（逐条）。
- 界面截图（美观、分层、无渐变发光——照 `GUI原型.html` 配色还原）。
- **明确标注哪些没在真机验证过——不要假装都测了**。

### 7.3 铁律（违反会出事）

- **只读**（detect）：绝不改任何系统状态。
- **串流判据**：读日志尾部事件，绝不用进程名。
- **驱动模式判据**：只信 nvidia-smi / 注册表，绝不从 GDI 可见性反推。
- **多 GPU 启动门禁**：非 Studio 时启动前必须提示，别让用户白黑屏。
- **原生优先**：不调 ps1/Python/WebView2 承载核心逻辑；不用文本胶水；非原生手段必须有超时+降级+写清理由。
- asInvoker（emergency 例外）、不签名。
- 界面还原 `GUI原型.html`：深色、分层、无渐变发光、中文不乱码。

---

## 8. 界面（最后做）

照 `toolbox/GUI原型.html` 还原（`<style>` 段和页面结构必须读，配色是从真实 CSS 抄的）：
- 三页：主页（警告横幅 + 硬件结构卡 + 环境状态表）/ 工具页 / 关于页。
- 状态用彩色圆点 + 键值对；mini-tag 标危险级（`只读`/`需确认`/`需管理员`）。
- 全局日志坞：时间戳 + 颜色分级、跟随/复制/清空、500 行上限、文字可选中。
- **视觉照搬、功能重组**：原型的"更多工具 14 项"是旧菜单残留，按 1.1 节的 exe 划分，别照抄。
- 关于页做实：软件介绍 + 版本 + B 站主页 `space.bilibili.com/629073869`（主阵地）
  + GitHub 仓库 `davinci-nvidia-compute-toolbox` + 姊妹仓库 `v100-resolve-blackscreen`
  + 反馈入口。这些都是可点击链接。
- 调试面板：可展开显示硬件/驱动状态详情、启动判据实时值、最近错误摘要。平时收起。

---

## 9. 相关文档（仓库里，可读）

- `原生小软件开发指南-给AI看.md` — 形态总纲
- `达芬奇工具箱-原生小软件改造建议-给AI看.md` — 项目现状与路径
- `Windows原生软件开发规范-给AI看.md` — Windows 平台合规（0.4/0.5/10.4/10.5 节重点）

冲突时优先级：Windows 硬性规则 > 行为铁律 > 本文件的实现建议 > 你的判断。
`GUI原型.html` 和 `common.ps1` 是行为对齐的准绳，以源码为准。
