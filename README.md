> [!CAUTION]
> ⚠️ **重大使用警告（旧版脚本工具箱）**：本工具箱消除"假的 GPU memory is full"的**关键前提**是——**必须让 AI 识别当前设备标识并更改**：把虚拟显示驱动伪装成算卡型号（即 `vdd_settings.xml` 里的 `friendlyname`），**使 OpenGL 回落到计算卡上运行**。算（CUDA）与显（OpenGL）若不在同一张卡，跨卡 interop 握手失败，会直接导致**黑屏、红字 / 大字错误警告、假的显存已满**。完成该设备标识更改前请勿盲目启动，否则可能一开就黑屏。
>
> ⚠️ **CRITICAL USAGE WARNING (legacy script edition)**: The key prerequisite for fixing the fake "GPU memory is full" error is to **have AI identify and change the current device identifier** — spoof the virtual display driver as the compute-card model (`friendlyname` in `vdd_settings.xml`) so that **OpenGL falls back onto the compute card**. If CUDA and OpenGL land on different cards, cross-card interop fails and you get **black screen, red / large error warnings, and a fake "VRAM full"**. Do not launch blindly before this identifier change is made, or the screen may go black immediately.

> [!IMPORTANT]
> 💡 **优先推荐：先用 `select_default_GPU` 把你的计算卡注册为 OpenGL / LCD 卡**：在按本工具箱启动前，强烈建议先借助开源项目 [select_default_GPU](https://github.com/nethe-GitHub/select_default_GPU) 把计算卡设为默认 OpenGL 渲染卡与显示（LCD）卡。做法：下载仓库里的 `select_default_GPU.bat`，**右键以管理员身份运行**，按提示选择你的计算卡，工具会生成对应的批处理文件（文件名以显卡描述首字母结尾，如 `select_GL_*.bat` / `select_DX_*.bat`），直接运行即可把 OpenGL / DirectX 默认卡指向该卡。
> - OpenGL 脚本会改注册表，需管理员权限，且**首次修改后要重启**才生效；
> - 若装了 OpenCL™/OpenGL® 兼容包（GLOn12），它优先级更高、需先卸载，否则此法的 ICD 备选不生效；
> - 该方法无法加载 Intel 核显的 OpenGL ICD（对 Tesla / CMP 计算卡不受影响）。
>
> 💡 **Highly recommended first step — register your compute card as the OpenGL / LCD GPU with `select_default_GPU`**: Before launching this toolbox, first use the open-source [select_default_GPU](https://github.com/nethe-GitHub/select_default_GPU) to set your compute card as the default OpenGL renderer and display (LCD) GPU. Download `select_default_GPU.bat`, **run it as Administrator**, pick your compute card, and it generates matching batch files (named after the first letter of the GPU description, e.g. `select_GL_*.bat` / `select_DX_*.bat`); run them to point OpenGL / DirectX at that card.
> - The OpenGL batch edits the registry (admin required) and needs a **reboot on first use**;
> - Uninstall the OpenCL™/OpenGL® Compatibility Pack (GLOn12) first, or the ICD fallback won't work;
> - It cannot load Intel iGPU OpenGL ICD this way (no impact on Tesla / CMP compute cards).

> 🚀 **新版已迁移**：C# .NET 8 重写版在 [new-net8-davinci-nvidia-compute-toolbox](https://github.com/difaandailisi/new-net8-davinci-nvidia-compute-toolbox)。本仓库保留脚本版作为存档，继续可用。
>
> ---
>

<div align="center">

# 达芬奇算力卡工具箱 · DaVinci Compute Card Toolbox

**Tesla V100 等无头计算卡跑 DaVinci Resolve 的工具、脚本与排障资料**
**Tools, scripts and troubleshooting notes for running DaVinci Resolve on headless compute cards (Tesla V100 etc.)**

<a href="#chinese">🇨🇳 中文</a> · <a href="#english">🇬🇧 English</a>

</div>

---

<a id="chinese"></a>

## 中文

> 🧰 **可直接用的工具箱已开源**：完整 BAT/ps1/GUI 源码在 [`toolbox/`](toolbox/) 目录。
> 双显卡（物理显示卡 + headless NVIDIA 算卡）机器上一键消除假 FULL：自动配屏 → 启动达芬奇 → 就绪后恢复物理屏 → 播完清屏。
> 新手看 [`工具说明.md`](toolbox/工具说明.md)，开发者/AI 看 [`给AI的交接.md`](toolbox/给AI的交接.md)（含分级阅读清单，省 token）。

这是一份关于**无头计算卡（没有视频输出接口）跑达芬奇**的整理：一张 V100 负责算、一张显示卡负责显，两者错位就会弹出假的 "GPU memory is full"。本仓库收录完整的成因分析、解决方案、真实日志证据，以及一条 6–8 分钟科普视频的逐字稿与分镜。

> 一句话定位：**FULL 不是病，是症状——"算"和"显"没握上手。**
> 📌 **前提来源**：本仓库的原理整理建立在 [v100-resolve-blackscreen](https://github.com/difaandailisi/v100-resolve-blackscreen) 之上——那份仓库记录了 Tesla V100 配亮机卡在 Windows 下黑屏的成因与三种解法，是这里"假 FULL"分析的起点。
> 整理自 B 站 UP 主「水芙的达芬奇」的三条视频，本仓库不发明方法，只做结构化整理与逐帧核对。

### 一、可直接用的工具箱（toolbox/）

> 🧰 **脚本版 + 脚本+GUI 版是同一套工具箱，放在同一个文件夹里互相调用**——不是两个项目，是一种方案的两种用法。

仓库 [`toolbox/`](toolbox/) 收录了完整可运行的工具箱：底层是一组 BAT/ps1 脚本，上层是一个可选的 GUI 外壳。GUI 只是脚本的"漂亮外壳"——脚本一行没改；点按钮 → 隐藏窗口跑对应 ps1 → 输出回写到界面日志区。两者共用同一套脚本与配置，**必须放在一起，不能拆开**。 The single exe alone won't open the UI. 从 Release 下载时，exe 和脚本包 zip 要解压到同一文件夹；**单独一个 exe 打不开界面**。

**它解决什么**：双显卡机器（一张带物理接口的显示卡 + 一张无物理接口的 NVIDIA 算卡，如 Tesla V100）上达芬奇的"假 FULL"。原理是启动瞬间只留挂在算卡上的虚拟屏，逼 OpenGL context 固化到算卡，等达芬奇主界面真正就绪再恢复物理屏——GL context 一旦建好就不会变，播完清屏不影响本次播放。

**三种用法**（任选其一）：

| 入口 | 适合谁 | 特点 |
|---|---|---|
| [`全自动启动.bat`](toolbox/全自动启动.bat) | 新手，零输入 | UAC 点是后全自动跑完：自动配屏 → 启动 → 就绪恢复 → 清屏，中途不弹 Y/N |
| [`达芬奇算力卡工具箱.exe`](toolbox/) | 想要图形界面 | WebView2 渲染界面，三个大按钮 + 实时日志区；约 68.7 MB，**需与 toolbox 里的脚本/lib/tools 放同一目录**才能双击打开；单独 exe 用不了 |
| [`启动工具箱.bat`](toolbox/启动工具箱.bat) | 想看懂每一步 | 中文菜单 1–14，逐步确认（检测 / 向导 / 手动启动 / Zako 控制 / 清残留等） |

**虚拟显示驱动**：MTT VDD 或 Sunshine 自带的 Zako，至少有一个；缺 MTT 时全自动会用自带 `nefconw` 静默补装（无需联网）。Zako 与 Sunshine 串流互为影响，工具箱会自动接管 / 交还，另提供单卡无头串流模式（选项 12）。

**成功判据**：日志出现 `Launching project manager` + 沉降 8 秒后恢复物理屏，配合 `GL_LANDED_ON=NVIDIA Tesla V100`、`INTEROP=initialized`、`FULL_ERROR=False`。典型黑屏 1–2 分钟——这是刻意的"宁慢勿稳"，提前撤屏会让后续 context 建错卡。

**文档入口**（按需读，不必通读源码）：

| 文件 | 给谁看 |
|---|---|
| [`给AI的交接.md`](toolbox/给AI的交接.md) | 开发者 / AI：技术入口、分级阅读清单、铁律与已知坑 |
| [`工具说明.md`](toolbox/工具说明.md) | 用户：硬件前提、每个菜单项、串流共存、故障排查 |
| [`GUI/编译说明.txt`](toolbox/GUI/编译说明.txt) | 要重新编译 GUI 的人：.NET 8 SDK、命令、技术坑 |

**前提与边界**：只适用于"一张带物理接口的显示卡 + 一张无接口的 NVIDIA 算卡"。单卡、两张卡都有接口、第二张卡非 NVIDIA 都不适用——这是方案原理决定的，不是脚本 bug。与 [v100-resolve-blackscreen](https://github.com/difaandailisi/v100-resolve-blackscreen) 是同一问题的两面：那份记录黑屏成因与三种解法，这里是"假 FULL"的可运行工具箱。

### 二、为什么无头计算卡会出现达芬奇 full 报错

**先给结论：** 这个 FULL 不是显存真的满了（16G 显存往往只用了 3G），而是达芬奇把另一个失败**错误翻译**成了这句话。

无头计算卡（V100 / Tesla / SXM2）没有 HDMI/DVI，只能算不能画；物理屏挂在显示卡（如 RX580）上，OpenGL 工位天然长在那块卡。达芬奇播放一帧要走两条流水线——CUDA 算帧（解码/调色/降噪）+ OpenGL 画进预览窗——两者交接叫 **interop**（底层 `cuGraphicsGLRegisterImage`）。

**铁律：算和显必须是同一张卡，interop 才握手成功。** 工厂（CUDA）在 V100、画师（OpenGL）在 RX580，跨了厂商，Windows 返回 `cudaErrorOperatingSystem`，达芬奇把它误译成 "GPU memory is full"。于是你看到 FULL、黑屏、停播，显存却一点没满。

**图1 · 假 FULL 的真实原因**（CUDA 在 V100、OpenGL 在 RX580，interop 跨卡握手失败）：

![图1 · 假 FULL 的真实原因](video-handoff/diagram-1-fake-full.svg)

**破局点：GL 落点由"启动那一秒的屏"决定。** 实验证明决定权既不在窗口位置（搬窗口已证伪），也不在 GPUDetect 的主 GPU 标记（认 V100 为主时 GL 照样落 RX580），而在 Resolve 启动瞬间在线的显示器挂在哪块卡上。两套方案在此分道扬镳：

| 方案 | 做法 | 代价 |
|---|---|---|
| **UU 虚拟显示器** | 禁用 RX580 驱动，让整块卡退出系统，画面靠远程合成 | 屏幕模式一抖（防窥切换/主屏切换），context 与窗口失配 → 黑屏 |
| **本仓库方案** | RX580 驱动一直启用，只用 `DisplaySwitch /external` 让物理屏暂时离线；`Detected 0 monitors` → GL 钉在 V100 → 等第 4 个 context → `/extend` 恢复 | 须严格按顺序，且别禁用虚拟显示驱动本身 |

一句话：**UU 让卡消失，我们让屏离线。** context 在启动那一秒一次性固化，之后切屏不改它。

**图2 · UU 与本方案的分叉**（启动那一刻的拓扑）：

![图2 · UU 与本方案的分叉](video-handoff/diagram-2-branch.svg)

**三方时序与四条失败路。** 我们（脚本）控制顺序：切仅屏 → 启动 → 等 GL 落 V100 → 等第 4 个 context → 恢复双屏；Windows 只管屏在不在线；达芬奇只在启动那一秒建好 context，之后不再变。四条失败路：禁用 RX580（物理屏黑）、搬窗口（运行中改不了已建 context）、重启记位置（达芬奇不记）、切回双屏太早 18:52（撞上双屏初始化中途崩溃）；19:07 等第 4 个 context 建完才切，成功。**成败分界线在"启动那一秒"，不在播放时。**

**图3 · 启动那一刻三方时序**：

![图3 · 启动那一刻三方时序](video-handoff/diagram-3-timeline.svg)

**图4 · 四条失败路与最终成功**：

![图4 · 四条失败路与最终成功](video-handoff/diagram-4-failures.svg)

**适用四前提：** ① 一块无显示接口的算卡跑 CUDA + 一块有接口的卡管显示；② 虚拟显示驱动伪装成算卡型号（`vdd_settings.xml` 的 `friendlyname`）；③ 绝不禁用虚拟显示驱动本身（会拖死系统）；④ 顺序不可颠倒，全程不重启达芬奇。**边界：** 适用条件不是"算卡有没有 HDMI"，而是"启动那一刻在线屏是否挂在跑 CUDA 的那块卡上"——算卡自带 HDMI 且屏幕就接在它上面时，本来就不会报 FULL。

### 三、文档与素材（video-handoff/）

| 文件 | 内容 |
|---|---|
| [START-HERE.md](video-handoff/START-HERE.md) | 启动卡：阅读顺序、素材路径、别重踩的坑、工具状态 |
| [HANDOFF.md](video-handoff/HANDOFF.md) | 交接状态：任务目标、完成工作、关键决策、未决问题 |
| [VIDEO-CONTENT.md](video-handoff/VIDEO-CONTENT.md) | 内容本体：逐字稿（L 节）、表达红线（M 节）、边界问答（N 节）、日志原文（I 节） |
| [SCRIPT-STORYBOARD.md](video-handoff/SCRIPT-STORYBOARD.md) | 6–8 分钟深度版逐字稿 + 分镜表（已定稿） |
| [diagram-1-fake-full.svg](video-handoff/diagram-1-fake-full.svg) | 图1：假 FULL 的真实原因 |
| [diagram-2-branch.svg](video-handoff/diagram-2-branch.svg) | 图2：UU 与本方案的分叉 |
| [diagram-3-timeline.svg](video-handoff/diagram-3-timeline.svg) | 图3：启动那一刻三方时序 |
| [diagram-4-failures.svg](video-handoff/diagram-4-failures.svg) | 图4：四条失败路与最终成功 |

### 四、出处与许可

方法来自 B 站 UP 主「水芙的达芬奇」的三条视频，链接与 BibTeX 引用见 [VIDEO-CONTENT.md](video-handoff/VIDEO-CONTENT.md)。**本仓库不发明任何方法**，只做结构化整理、逐帧核对，并把"为什么报 FULL"讲清楚。

- **代码**（`toolbox/` 下的 ps1 / bat / py / C# 源码及 GUI）：**MIT License**，见仓库根目录 [LICENSE](LICENSE)。
- **文字内容**（README、文档、逐字稿、分镜）：**CC BY-SA 4.0**（原视频与截图版权归原作者）。
- **第三方驱动与工具**：本工具箱不打包、不修改下列项目的代码，仅在运行时调用或引导安装；它们各自独立授权：
  - [MTT VDD](https://github.com/VirtualDrivers/Virtual-Display-Driver) — MIT
  - [Zako VDD](https://github.com/qiin2333/zako-vdd) — MIT
  - `nefconw`（用于静默补装 MTT）— MIT，许可全文见 [toolbox/tools/nefcon-LICENSE.txt](toolbox/tools/nefcon-LICENSE.txt)
  - Sunshine / Foundation Sunshine、WebView2、DaVinci Resolve 等外部项目各遵循其原协议，不因本仓库授权而改变。

### 五、致谢 · 虚拟显示器上游

本工具箱支持两种虚拟显示器方案，分别站在两个优秀开源项目的肩膀上。感谢它们让"无显示输出算力卡 + 虚拟屏"成为可能：

- **改版路线**：虚拟显示器来自 [Zako VDD](https://github.com/qiin2333/zako-vdd)，由 [Foundation Sunshine](https://github.com/AlkaidLab/foundation-sunshine) 内置集成。感谢二者对 HDR 虚拟显示与串流共存的支持。
- **官方路线**：虚拟显示器来自 [MTT VDD](https://github.com/VirtualDrivers/Virtual-Display-Driver)，配合官方原版 [Sunshine](https://github.com/LizardByte/Sunshine) 使用。感谢二者提供独立、通用的虚拟显示器方案。

---

<a id="english"></a>

## English

> 🧰 **Ready-to-use toolbox is open-sourced**: full BAT/ps1/GUI source in [`toolbox/`](toolbox/).
> For dual-GPU machines (display card + headless NVIDIA compute card): one-click fix for fake FULL — auto virtual display → launch Resolve → restore physical screen when ready → clean up after playback.
> Users: [`工具说明.md`](toolbox/工具说明.md). Developers/AI: [`给AI的交接.md`](toolbox/给AI的交接.md) (tiered reading list, saves tokens).

A hands-on collection about **running DaVinci Resolve on headless compute cards** (GPUs with no video output). One V100 does the computing, a display card does the drawing — when they are mismatched, Resolve pops up a fake "GPU memory is full". This repo documents the root cause, the fix, real log evidence, and the script/storyboard for a 6–8 minute explainer video.

> In one line: **FULL is not the disease, it's a symptom — "compute" and "display" failed to shake hands.**
> 📌 **Source**: This repo builds on [v100-resolve-blackscreen](https://github.com/difaandailisi/v100-resolve-blackscreen), which documents why Resolve goes black on a Tesla V100 with a display card on Windows and the three workarounds — the starting point for the "fake FULL" analysis here.
> Condensed from three videos by Bilibili creator 水芙的达芬奇. This repo invents no method; it only structures and frame-checks the original material.

### 1. The ready-to-use toolbox (toolbox/)

> 🧰 **The script version and the script+GUI version are one toolbox living in the same folder, calling each other** — not two projects, but two ways to drive the same solution.

[`toolbox/`](toolbox/) contains a complete, runnable toolbox: a set of BAT/ps1 scripts underneath and an optional GUI shell on top. The GUI is just a "pretty face" for the scripts — not a single line of script was changed; clicking a button runs the matching ps1 in a hidden window and writes its output back into the on-screen log area. Both share the same scripts and config, so **they must stay together and must not be split**.

**What it fixes**: the fake "GPU memory is full" error in DaVinci Resolve on dual-GPU machines (one display card with a physical output + one headless NVIDIA compute card such as a Tesla V100). The trick: at startup leave only a virtual display attached to the compute card, forcing the OpenGL context to settle there; once Resolve's main window is truly ready, restore the physical screen. The GL context never changes once created, so clearing the virtual display after playback doesn't affect that session.

**Three ways in** (pick any):

| Entry | For | Notes |
|---|---|---|
| [`全自动启动.bat`](toolbox/全自动启动.bat) | Beginners, zero input | After the UAC prompt, runs everything: auto display setup → launch → restore when ready → clean up; no Y/N questions |
| [`达芬奇算力卡工具箱.exe`](toolbox/) | Those who want a GUI | WebView2-rendered UI, three big buttons + a live log dock; ~68.7 MB, **must sit beside the toolbox scripts/lib/tools**; the exe alone won't open |
| [`启动工具箱.bat`](toolbox/启动工具箱.bat) | Those who want to see every step | Chinese menu 1–14 with step-by-step confirmation (detect / wizard / manual launch / Zako control / clear stuck state, etc.) |

**Virtual display driver**: either MTT VDD or Sunshine's bundled Zako — at least one is required. When MTT is missing, full-auto silently installs it with the bundled `nefconw` (no internet needed). Zako and Sunshine streaming affect each other in both directions; the toolbox automatically takes over and hands it back, and also offers a single-card headless streaming mode (option 12).

**Success criteria**: the log shows `Launching project manager` and the physical screen is restored after an 8-second settle, together with `GL_LANDED_ON=NVIDIA Tesla V100`, `INTEROP=initialized`, and `FULL_ERROR=False`. A typical black screen lasts 1–2 minutes — deliberately "slow but safe"; restoring the screen too early makes later contexts land on the wrong card.

**Doc entry points** (read on demand, no need to skim all source):

| File | For |
|---|---|
| [`给AI的交接.md`](toolbox/给AI的交接.md) | Developers / AI: technical entry point, tiered reading list, iron rules and known traps |
| [`工具说明.md`](toolbox/工具说明.md) | Users: hardware prerequisites, every menu item, streaming coexistence, troubleshooting |
| [`GUI/编译说明.txt`](toolbox/GUI/编译说明.txt) | Anyone recompiling the GUI: .NET 8 SDK, commands, technical traps |

**Prerequisites and limits**: only applies to "one display card with a physical output + one headless NVIDIA compute card". A single card, two cards both with outputs, or a second card that is not NVIDIA — none of these work. This follows from the method's principle, not a script bug. It is the other side of the same coin as [v100-resolve-blackscreen](https://github.com/difaandailisi/v100-resolve-blackscreen): that repo records the black-screen cause and three workarounds; this one is the runnable toolbox for the "fake FULL" case.

### 2. Why headless compute cards trigger the fake "GPU memory is full" error

**Bottom line:** the FULL is not real memory exhaustion (a 16 GB card is often using only 3 GB). It is DaVinci **mistranslating** a different failure into that message.

A headless card (V100 / Tesla / SXM2) has no HDMI/DVI — it can compute but cannot draw. The physical monitor hangs off a display card (e.g. RX580), so the OpenGL context naturally lives there. Playing one frame takes two pipelines — CUDA computes it (decode / grade / denoise) and OpenGL draws it into the preview window — and their handoff is called **interop** (internally `cuGraphicsGLRegisterImage`).

**Iron rule: compute and display must be the same card for interop to succeed.** The factory (CUDA) is on the V100, the painter (OpenGL) on the RX580 — different vendors. Windows returns `cudaErrorOperatingSystem`, and DaVinci misreports it as "GPU memory is full". You get FULL, black screen, playback stop — while memory is nowhere near full.

**Diagram 1 · The real cause of fake FULL** (CUDA on V100, OpenGL on RX580, cross-card interop handshake fails):

![Diagram 1 · The real cause of fake FULL](video-handoff/diagram-1-fake-full.svg)

**The breakthrough: the GL landing spot is decided by "which screens are online at the moment of startup".** Experiments ruled out window position (moving the window doesn't help) and the GPUDetect primary-GPU flag (GL still lands on RX580 even when V100 is marked primary). What matters is which GPU the online monitors are attached to when Resolve starts. The two approaches diverge here:

| Approach | Method | Cost |
|---|---|---|
| **UU virtual display** | Disables the RX580 driver so the whole card leaves the system; the physical screen is remotely composited | Any display-mode jitter (privacy-screen toggle / main-screen switch) desyncs context and window → black screen |
| **This repo's approach** | Keeps the RX580 driver enabled; only uses `DisplaySwitch /external` to temporarily take the physical screen offline → `Detected 0 monitors` → GL pinned to V100 → wait for the 4th context → `/extend` restores the screen | Order is strict; never disable the virtual display driver itself |

In one line: **UU makes the card disappear; we make the screen go offline.** The context is fixed once at startup; switching screens later doesn't change it.

**Diagram 2 · Where UU and our approach diverge** (topology at startup):

![Diagram 2 · Where UU and our approach diverge](video-handoff/diagram-2-branch.svg)

**Three-party timeline and four failure paths.** We (the script) control the order: single-screen → launch → wait for GL on V100 → wait for the 4th context → restore dual screens. Windows only manages whether screens are online. DaVinci decides everything in that one startup second, then never changes. Four failed paths: disabling RX580 (physical screen black), moving the window (can't change an existing context), rebooting to remember position (Resolve doesn't), restoring dual screens too early at 18:52 (crashed into dual-screen initialization); at 19:07 we waited for the 4th context and succeeded. **The line between success and failure is "that one second at startup", not playback time.**

**Diagram 3 · Three-party timeline at startup**:

![Diagram 3 · Three-party timeline at startup](video-handoff/diagram-3-timeline.svg)

**Diagram 4 · Four failure paths and the eventual success**:

![Diagram 4 · Four failure paths and the eventual success](video-handoff/diagram-4-failures.svg)

**Four prerequisites:** ① one headless card for CUDA + one card with an output for display; ② the virtual display driver must impersonate the compute card model (`friendlyname` in `vdd_settings.xml`); ③ never disable the virtual display driver itself (it will crash the system); ④ the order is fixed and Resolve must not be restarted. **Boundary:** what matters is not "whether the compute card has HDMI", but "whether the online screen at startup is attached to the card running CUDA" — if the card has HDMI and the monitor is plugged into it, FULL wouldn't occur in the first place.

### 3. Documents and assets (video-handoff/)

| File | Contents |
|---|---|
| [START-HERE.md](video-handoff/START-HERE.md) | Start card: reading order, asset paths, pitfalls, tool status |
| [HANDOFF.md](video-handoff/HANDOFF.md) | Handoff status: goal, completed work, key decisions, open questions |
| [VIDEO-CONTENT.md](video-handoff/VIDEO-CONTENT.md) | Content pack: full transcript (L), expression red lines (M), boundary Q&A (N), raw logs (I) |
| [SCRIPT-STORYBOARD.md](video-handoff/SCRIPT-STORYBOARD.md) | 6–8 min deep-dive script + storyboard (final) |
| [diagram-1-fake-full.svg](video-handoff/diagram-1-fake-full.svg) | Diagram 1: real cause of fake FULL |
| [diagram-2-branch.svg](video-handoff/diagram-2-branch.svg) | Diagram 2: UU vs our approach |
| [diagram-3-timeline.svg](video-handoff/diagram-3-timeline.svg) | Diagram 3: three-party timeline at startup |
| [diagram-4-failures.svg](video-handoff/diagram-4-failures.svg) | Diagram 4: four failure paths and success |

### 4. Credit and license

The method comes from three videos by Bilibili creator 水芙的达芬奇; links and BibTeX citations are in [VIDEO-CONTENT.md](video-handoff/VIDEO-CONTENT.md). **This repo invents no method** — it only structures and frame-checks the material, and explains "why FULL happens".

- **Code** (ps1 / bat / py / C# sources and GUI under `toolbox/`): **MIT License**, see [LICENSE](LICENSE) at the repository root.
- **Text content** (README, docs, transcript, storyboard): **CC BY-SA 4.0** (original videos and screenshots remain the property of the original author).
- **Third-party drivers and tools**: This toolbox does not bundle or modify their code; it only invokes or guides their installation at runtime. Each keeps its own license:
  - [MTT VDD](https://github.com/VirtualDrivers/Virtual-Display-Driver) — MIT
  - [Zako VDD](https://github.com/qiin2333/zako-vdd) — MIT
  - `nefconw` (used to silently install MTT) — MIT, full text at [toolbox/tools/nefcon-LICENSE.txt](toolbox/tools/nefcon-LICENSE.txt)
  - Sunshine / Foundation Sunshine, WebView2, DaVinci Resolve and other external projects follow their original licenses, unaffected by this repository's license.

### 5. Credits · virtual display upstreams

This toolbox supports two virtual display options, each standing on the shoulders of great open-source projects. Thanks to them for making "headless compute card + virtual screen" possible:

- **Fork track**: the virtual display comes from [Zako VDD](https://github.com/qiin2333/zako-vdd), bundled inside [Foundation Sunshine](https://github.com/AlkaidLab/foundation-sunshine) — thanks to both for HDR virtual displays and streaming coexistence.
- **Official track**: the virtual display comes from [MTT VDD](https://github.com/VirtualDrivers/Virtual-Display-Driver), paired with upstream [Sunshine](https://github.com/LizardByte/Sunshine) — thanks to both for a standalone, general-purpose virtual display.
