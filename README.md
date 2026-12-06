# 达芬奇算力卡工具箱

> Tesla V100 等**无头计算卡**（没有视频输出接口）跑 DaVinci Resolve 的工具、脚本与排障资料整理。
> 这里解释一个反直觉的现象：**显存只用了 3G，达芬奇却报 "GPU memory is full"**——这个报错是假的。

## 一、先给结论

无头计算卡（V100 / Tesla / SXM2 这类）跑达芬奇报的 "FULL"，**不是显存真的满了**，而是达芬奇把另一个失败**错误翻译**成了这句话：

> CUDA 在 A 卡算帧，OpenGL 在 B 卡画预览，两者必须在**同一张卡**上握手（interop），跨卡失败 → Windows 返回 `cudaErrorOperatingSystem` → 达芬奇把它显示成 "GPU memory is full"。

一句话：**FULL 不是病，是症状；病根是"算"和"显"握不上手。**

## 二、为什么无头计算卡特别容易中招

一台机器两张卡，分工天生错位：

| 卡 | 角色 | 特点 |
|---|---|---|
| **V100（算力卡）** | CUDA 工厂：解码 / 调色 / 降噪 | 算力强，但**没有 HDMI/DVI，接不了显示器**，只能算不能画 |
| **RX580（显示卡）** | OpenGL 画师：把帧画进预览窗 | 有接口、挂着物理屏，所以 OpenGL 工位**天然长在这块卡上** |

达芬奇播放一帧要走两条流水线：CUDA 算帧 + OpenGL 画进预览窗，两者交接叫 **interop**（底层 `cuGraphicsGLRegisterImage`）。

**铁律：interop 要求算和显是同一张卡。** 无头卡的问题就在于——它能算（CUDA），却天生没法画（没有显示输出，OpenGL 不会落在它上面）。于是：

- 工厂（CUDA）在 V100，画师（OpenGL）在 RX580，跨了厂商；
- 传送带一开，Windows 返回 `cudaErrorOperatingSystem`；
- 达芬奇错误处理把这个失败**误译成 "GPU memory is full"**；
- 于是你看到 FULL、黑屏、停播，可任务管理器里 **16G 显存只用了 3G**。

图解见 [diagram-1-fake-full.svg](diagram-1-fake-full.svg)（图1 · 假 FULL 的真实原因）：

![图1 · 假 FULL 的真实原因](diagram-1-fake-full.svg)

## 三、破局点：GL 落点由"启动那一秒的屏"决定

十几小时实验最有价值的发现：决定 OpenGL context 落在哪块卡上的，是 **Resolve 启动瞬间系统里在线的显示器挂在哪块卡上**——而**不是**：

- ❌ 窗口位置（把窗口搬到虚拟屏 → 已证伪，落点在启动瞬间就定了）
- ❌ GPUDetect 的主 GPU 标记（它认 V100 为主时，GL 照样落 RX580）

两套方案就是在这一点上分道扬镳：

| 方案 | 做法 | 代价 |
|---|---|---|
| **UU 虚拟显示器** | 禁用 RX580 驱动，让整块物理卡退出系统，画面靠远程合成 | 屏幕模式一抖动（防窥切换 / 主屏切换），拓扑变了、context 与窗口失配 → 黑屏 |
| **本仓库方案（DisplaySwitch）** | RX580 驱动一直启用，只用 `DisplaySwitch /external` 让物理屏暂时离线；启动时只剩虚拟屏，日志 `Detected 0 monitors` → GL 钉在 V100 → 等第 4 个共享 context 建完 → `/extend` 恢复物理屏 | 需严格按顺序，且**别禁用虚拟显示驱动本身**（会把系统拖死） |

一句话：**UU 让卡消失，我们让屏离线。** context 在启动那一秒一次性固化，之后切屏不改它。

## 四、三方时序与失败路

- **我们（脚本）**：先切仅屏 → 启动 Resolve → 等 GL 落 V100 → 等第 4 个 context → 恢复双屏；全程不要重启 Resolve。
- **Windows**：只管屏的在线状态（`/external` 退出、`/extend` 恢复），不参与 GPU 选型。
- **达芬奇**：只在启动那一秒枚举显示器 → GPUDetect 回落 V100 → 建 GL context → 建 4 个共享 context → interop 同源就绪，建完不再变。

四条已踩过的失败路：禁用 RX580（能播但物理屏黑）／搬窗口到虚拟屏（运行中改不了已建 context）／重启指望记住位置（达芬奇不记窗口位置）／切回双屏太早 18:52（撞上双屏初始化中途崩溃）。**19:07 等第 4 个 context 建完才切，成功。** 成败分界线在"启动那一秒"，不在播放时。

## 五、适用前提

1. 一块**无显示接口**的算卡（V100 / Tesla / SXM2）跑 CUDA，另有一块有接口的卡管显示；
2. 虚拟显示驱动要伪装成算卡型号（`vdd_settings.xml` 的 `friendlyname`），否则达芬奇认屏就错；
3. **绝不禁用虚拟显示驱动本身**——本机 Honor 虚拟显示服务会崩，把系统拖死；
4. 顺序不可颠倒：切仅屏 → 启动 → 确认 GL 落 V100 → 等第 4 个 context → 恢复双屏。

边界：**适用条件不是"算卡有没有 HDMI"，而是"启动那一刻，在线屏是不是挂在跑 CUDA 的那块卡上"。** 算卡自带 HDMI 且物理屏就接在算卡上时，GL 与 CUDA 天然同源，本来就不会报 FULL，不需要这套方案。

## 六、本仓库文件

| 文件 | 内容 |
|---|---|
| [START-HERE.md](START-HERE.md) | 启动卡：阅读顺序、素材路径、别重踩的坑、工具状态 |
| [HANDOFF.md](HANDOFF.md) | 交接状态：任务目标、已完成工作、关键决策、未决问题 |
| [VIDEO-CONTENT.md](VIDEO-CONTENT.md) | 内容本体：完整串讲逐字稿（L 节）、表达红线（M 节）、边界问答（N 节）、日志原文（I 节） |
| [SCRIPT-STORYBOARD.md](SCRIPT-STORYBOARD.md) | 6–8 分钟深度版逐字稿 + 分镜表（已定稿） |
| [diagram-1-fake-full.svg](diagram-1-fake-full.svg) | 图1：假 FULL 的真实原因（interop 跨卡握手失败） |

> 另有三张图解（图2 分支 / 图3 时序 / 图4 失败路）与六段式情绪曲线图尚未上传，见 `VIDEO-CONTENT.md` C 节描述。

## 七、出处与许可

本仓库整理的方法来自 B 站 UP 主「水芙的达芬奇」的三条视频，链接与 BibTeX 引用见 [VIDEO-CONTENT.md](VIDEO-CONTENT.md)。**本仓库不发明任何方法**，只做结构化整理、逐帧核对，并把"为什么报 FULL"讲清楚。文字内容 CC BY-SA 4.0（原视频与截图版权归原作者）。
