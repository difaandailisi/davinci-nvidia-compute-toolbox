# Windows 原生软件开发规范（给另一个 AI 看）

> 这份文档是**自包含**的：你不需要看过之前的对话也能照着做。  
> 它讲的是「在 Windows 上写一个原生桌面软件，哪些规则是硬的、哪些是最佳实践、具体怎么做」。  
> 面向的是本项目：达芬奇算力卡工具箱的原生化改造（Rust + egui 单 exe）。

---

## 0. 读前必知

### 0.1 三份文档的关系与优先级

| 文档                         | 讲什么                        | 你什么时候用它      |
| -------------------------- | -------------------------- | ------------ |
| 《原生小软件开发指南-给AI看.md》        | 通用小软件的形态定义（单职责、单 exe、无运行时） | 决定「做成什么样」    |
| 《达芬奇工具箱-原生小软件改造建议-给AI看.md》 | 本项目现状、铁律、坑、改造路径            | 决定「怎么改、别踩什么」 |
| **本文件**                    | Windows 平台的所有硬性规则与工程规范     | 写代码时「怎么写才合规」 |

**冲突时的优先级**：本文件的 Windows 硬性规则 > 改造建议文档的行为铁律 > 你的判断。  
例如「默认 asInvoker」与「热键守卫需常驻高权限」冲突时，按本文件第 1.4 节处理，并在 README 记录取舍。

### 0.2 标记约定

- 🔴 **硬性**：违反会导致装不上 / 跑不起来 / 被系统拦截 / 测试必挂。没有商量余地。
- 🟡 **强建议**：不违反也能跑，但会留下明显隐患（误报、维护困难、用户困惑）。
- ⚪ **取舍**：两种做法都合规，按产品形态选一个，并在 README 说明。

### 0.3 本项目背景速览（30 秒）

双显卡机器（一张带接口的显示卡 + 一张无接口的 NVIDIA 算卡）上跑达芬奇会「假 FULL」：  
CUDA 落在算卡、OpenGL 落在显示卡，跨卡 `cuGraphicsGLRegisterImage` 握手失败。  
解法是靠虚拟显示器在启动瞬间骗过 GL context 固化，让 OpenGL 也落到算卡上。  
现有实现是 30 个 PowerShell 脚本 + C# WinForms(WebView2) GUI，要重写成一个 Rust + egui 单 exe。  
关键约束：启动判据、串流检测、自带 VDD、不签名——细节在另两份文档，本文件只管 Windows 规范。

### 0.4 🔴 头号警告：重写的是「功能」，不是照搬 bat 的菜单和脚本

**这是最容易翻车的地方，先读这段再动手。**

现有工具箱是一个中文菜单，14 个选项 + 30 个 ps1 脚本，里面**有大量重复入口**——同一个能力被做成好几个选项。  
原生化要做的是**按职责把功能分离出来，重复的合并掉**，而不是把 14 个菜单项一比一翻成 14 个按钮，  
更不是把 30 个 ps1 一个个翻译成 30 个 exe 或 30 个 Rust 模块。那不叫重写，叫「把 bat 重新实现一遍」，  
既违背了小软件的单职责原则，又把原项目的重复和混乱原样继承了下来。

**正确做法：14 个菜单项合并成 7 个功能，每个功能只保留一个入口。**

| 合并后的功能   | 原菜单里被合并的项                    | 说明                                  |
| -------- | ---------------------------- | ----------------------------------- |
| ① 检测（只读） | 1 检测状态 + 11 检测 Zako 安装       | 只读，不改任何系统状态                         |
| ② 一键启动   | 2 向导 + 3 手动 + 9 全自动 + 10 省心  | 做成全自动一条路径；「播完是否清理虚拟屏」做成启动时的选项，不单列入口 |
| ③ 虚拟屏控制  | 4 启用/禁用 + 5 Zako 控制 + 6 安装引导 | 绑卡 / 出屏 / 解绑 / 交还等聚到一处              |
| ④ 紧急恢复   | 8 热键守卫 + 紧急恢复.bat            | 同一功能两个入口，合一                         |
| ⑤ 无头串流   | 12                           | 单卡无头串流模式                            |
| ⑥ 清残留    | 14                           | 一键清理残留状态                            |
| ⑦ 关于 / 介绍 | 原 13 检查更新 + 软件介绍 + 主页链接    | **不是低价值项**——软件的对外展示窗口，详见下方      |

- **⑦「关于 / 介绍」必须保留，且要做实**。原菜单 13 只是「检查更新」，太窄；原生版把它扩充成一个完整的「关于」功能，承载：
  - **软件介绍**：这是什么、解决什么问题、怎么用——对应仓库 README 的中英双语介绍，二者内容保持一致；
  - **个人主页 / 源码链接**：作者 **B 站主页「水芙的达芬奇」**（`https://space.bilibili.com/629073869`，主阵地，别漏）、GitHub 主页 `https://github.com/difaandailisi`、本仓库 `davinci-nvidia-compute-toolbox`、姊妹仓库 `v100-resolve-blackscreen`，全部做成可点击跳转；具体布局照仓库 `GUI原型.html` 的关于页（见 10.5 节）；
  - **版本与检查更新**：显示当前版本，检查 GitHub Release 是否有新版本（无网时优雅降级，不报错弹窗）。
  - 对开源项目，这是用户了解作者和项目、建立信任的入口，属于**刚需**，不许当成「价值低」砍掉或敷衍成一句版本号。
- 每个能力**只有一个入口**，不要把同一个功能做成多个按钮（这是原项目最大的毛病）。
- GUI 就是这 7 个功能按钮 + 日志区 + 状态显示；CLI 的命令面也按这 7 个功能组织（见第 11 节）。
- 7 个功能运行在**同一个进程**、共用同一套核心库——不拆成 7 个 exe（拆开要引入 IPC 和提权矛盾，见第 7、1.4 节）。
- 重写时**按功能对齐行为**（读源码是为了搞清每个功能到底做什么），不是按脚本文件对齐结构。
- **视觉照搬、功能重组**：界面视觉直接照仓库 `toolbox/GUI原型.html` 还原（见 10.4、10.5 节），
  那份原型的配色和三页结构已经用户认可；但它的「更多工具 14 项」是旧菜单残留，**分类和数量按上面的 7 职责来**，别一起抄过去。

### 0.5 原型阶段例外说明（读指令前先看，避免和 detect 指令打架）

本节专门解释「最终形态」与「验证切片」的关系，防止接手 AI 拿到两份材料得出相反结论。

- **最终形态不变**：一个 exe（`wbh.exe`），7 个功能，共用核心库，跑在同一进程（见 0.4 节）。
  第 11 节的 CLI 命令面（`wbh.exe detect --json` 等）描述的是**最终形态**。

- **原型阶段允许独立 detect.exe**：为了低风险验证「不调 ps1 的原生检测到底能不能做对」，
  第一步会临时做一个独立的 `wbh-detect.exe` 原型——这是**验证切片，不是最终产品**。
  它不是对「单 exe」原则的否定，而是先切一小块证明路走得通。
  - **命名**：原型阶段叫 `wbh-detect.exe`，最终 exe 叫 `wbh.exe`，两者不冲突，前者是临时名。
  - **禁止死代码**：`wbh-detect.exe` 里的检测逻辑**必须抽成独立的核心库（crate）**，
    例如 `wbh-core`，最终 `wbh.exe` 直接复用它。不要把检测逻辑写死在原型 exe 里然后丢弃——
    那样原型就成了一次性代码，最终还得重写一遍，白做。
  - **验证通过后的去向**：原型证明可行后，把 `wbh-core` 接入最终 `wbh.exe` 的 `detect` 子命令，
    按 7 职责继续做其余功能。原型 exe 本身可以留作对照，但核心库必须复用。

- **读源码的例外**：本文件和另两份文档的「按分级清单读源码」约束下，**`toolbox/GUI原型.html` 是允许读且必须读的**
  （至少 `<style>` 段和页面结构），因为 10.4、10.5 节要求照它还原视觉——配色是从真实 CSS 变量抄的，
  不读就会瞎猜、违背用户美学要求。这与「省 token 不读源码」不矛盾：**只读这一个 HTML 的样式和结构，其余源码按分级清单按需读**。

---

## 1. 权限与 UAC（最小权限原则）

### 1.1 🔴 默认必须是 `asInvoker`

manifest 里写：

```xml
<requestedExecutionLevel level="asInvoker" uiAccess="false" />
```

**为什么**：整程序 `requireAdministrator` 会让双击必弹 UAC，且导致无法拖放文件到窗口、企业环境部署受限。现代 Windows 规范要求「平时普通权限，只在真正需要改系统时提权」。

### 1.2 🟡 需要提权时，用独立的按需提权动作

三种正规做法，选一种：

| 做法                                                               | 适用                              | 要点                                  |
| ---------------------------------------------------------------- | ------------------------------- | ----------------------------------- |
| COM elevation（`ICredentialProvider` / ShellExecute 的 `runas` 动词） | 单个动作（改驱动、写 Program Files、建设备节点） | 提权的是**那个动作**，不是整个程序                 |
| 独立 helper exe + manifest `requireAdministrator`                  | 需要复杂逻辑的提权操作                     | helper 只做一件事，主程序 `CreateProcess` 调它 |
| `ShellExecuteExW(..., "runas", ...)`                             | 临时拉起一个提权命令                      | 会弹 UAC，无法静默                         |

**不要**声称「静默提权」。除漏洞外，任何程序都绕不过 UAC 弹窗——bat 和 exe 一样。

### 1.3 🟡 提权后的写入要有边界

提权动作只做「必须高权限」的那一小段，做完立刻回到普通权限进程。不要把整个业务流程都放进提权上下文。

### 1.4 🔴 UIPI（用户界面特权隔离）——本项目最大的权限坑

**规则**：Windows Vista 起，低完整性级别（IL）进程**不能向高 IL 窗口发送窗口消息**。  
标准用户进程 = Medium IL，提权进程 = High IL。

**本项目的具体坑**：全局热键 `Ctrl+Shift+Alt+Q`（紧急恢复）用 `RegisterHotKey` 实现。  
如果主程序是普通权限（Medium），而达芬奇 / Resolve 是管理员权限（High）运行，  
热键和窗口消息会被 UIPI 挡掉——**守卫在最需要工作的时候失效**。

**怎么处理（三选一，必须选一个并写进 README）**：

1. 热键守卫单独做成**常驻 High IL**（manifest `requireAdministrator` 的 helper），承认这与「默认 asInvoker」冲突，并在 README 说明理由；
2. 改用不依赖窗口消息的通知方式（命名事件 / 管道 / 文件标志轮询），绕开 UIPI；
3. 放弃全局热键，只保留 GUI 里的「立即恢复」按钮（功能降级，需用户同意）。

**不要**假装没冲突。文档改造建议第 5.5.1 节已记录，这里再强调一次：这是已知矛盾。

### 1.5 🔴 `uiAccess="true"` 不是逃生舱

只有 UIA 自动化 / 辅助技术才该用，且要求：exe 必须**代码签名** + 放在受信任位置（如 Program Files）。  
本项目明确不签名，所以 `uiAccess` 必须是 `false`。

---

## 2. manifest（必须写全）

manifest 是 exe 的「身份证」，缺失或写错会直接影响权限、DPI、兼容性。用 `windres` 或 Rust 的 `winres` crate 嵌入。

### 2.1 完整模板（可直接抄）

```xml
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly manifestVersion="1.0" xmlns="urn:schemas-microsoft-com:asm.v1">
  <assemblyIdentity type="win32" name="WBH.Toolbox" version="1.0.0.0" processorArchitecture="amd64"/>

  
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3">
    <security>
      <requestedPrivileges>
        <requestedExecutionLevel level="asInvoker" uiAccess="false"/>
      </requestedPrivileges>
    </security>
  </trustInfo>

  
  <application xmlns="urn:schemas-microsoft-com:asm.v3">
    <windowsSettings>
      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true/pm</dpiAware>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2, PerMonitor</dpiAwareness>
      <longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
    </windowsSettings>
  </application>

  
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/> 
      <supportedOS Id="{1f676c76-80e1-4239-95bb-83d0f6d0da78}"/> 
    </application>
  </compatibility>
</assembly>
```

### 2.2 🔴 DPI 感知必须声明

`PerMonitorV2` 需要 Win10 1607+。不声明的话，Windows 会对窗口做位图缩放，  
结果是**界面模糊 + 鼠标坐标错位**——对有日志区和按钮的工具软件是明显缺陷。  
egui 自身有 DPI 缩放支持，但 manifest 仍必须声明，否则初始窗口尺寸和坐标就是错的。

### 2.3 🟡 最低 Windows 版本要写进 README

本项目最低：**Windows 10 1607（64 位）**。原因：

- `PerMonitorV2` / `longPathAware` 从 1607 起支持；
- 64 位 Win10 1607+ 强制驱动签名（见第 8 节）。

用了更高版本才有的 API 时，运行时用 `LoadLibraryExW` / `GetProcAddress` 动态获取，  
取不到就走降级路径，不要直接硬调用导致启动崩溃。

### 2.4 🟡 长路径

`longPathAware=true` + 尽量用 `\\?\` 前缀的路径。句式：  
`\\?\C:\very\long\path\...`。注意 `\\?\` 路径不支持 `/` 分隔符、不支持 `.`/`..` 相对段。

---

## 3. 文件系统规范

### 3.1 🔴 程序数据写到正确的位置

| 数据种类             | 位置                          | 用哪个 API                                         |
| ---------------- | --------------------------- | ----------------------------------------------- |
| 用户配置（漫游）         | `%APPDATA%\<公司>\<产品>\`      | `SHGetKnownFolderPath(FOLDERID_RoamingAppData)` |
| 日志、缓存、临时状态（不漫游）  | `%LOCALAPPDATA%\<公司>\<产品>\` | `SHGetKnownFolderPath(FOLDERID_LocalAppData)`   |
| 所有用户共享的配置 / 状态文件 | `%PROGRAMDATA%\<公司>\<产品>\`  | `SHGetKnownFolderPath(FOLDERID_ProgramData)`    |
| 装完就不改的程序自带资源     | exe 所在目录                    | `std::env::current_exe()`                       |

**不要**把运行时生成的东西写到 exe 旁边——Program Files 下的写入对标准用户会失败或被 UAC 虚拟化到 VirtualStore（一个隐藏的影子目录），表现为「配置保存了但下次读不到」。

### 3.2 🔴 不要写其他程序的安装目录（本项目的已知例外）

原脚本会写 `C:\Program Files\Sunshine\config\vdd_settings.xml`。这是**原项目的不规范做法**，原生版不要照搬：

1. 优先走 Sunshine 的官方配置接口 / 官方提供的工具；
2. 实在绕不开时，明确标注为**已知合规例外**：只在提权动作里写、写前备份、写后校验、失败时告诉用户「需要手动改哪个文件」，并在 README 写清原因。

### 3.3 🟡 路径处理细节

- 全部用宽字符 API（`CreateFileW` / `GetModuleFileNameW`），Rust 侧 `windows` crate 默认就是 W 版；
- 创建目录用 `CreateDirectoryW` 或 `std::fs::create_dir_all`，不要假设父目录存在；
- 保留设备名 `CON` / `PRN` / `AUX` / `NUL` / `COM1`–`COM9` / `LPT1`–`LPT9` 不能当文件名；
- 路径里不要出现 `?`、`<`、`>`、`|`、控制字符；
- 中文路径必须能正常工作——这是本项目的硬要求（用户报过乱码问题）。

---

## 4. 注册表规范

### 4.1 🔴 HKCU 与 HKLM 分清

- 当前用户配置 → `HKEY_CURRENT_USER`（普通权限可写）；
- 全机器设置 → `HKEY_LOCAL_MACHINE`（需提权）；
- 本项目**不需要**写 HKLM，除非做开机自启的机器级服务。

### 4.2 🟡 32/64 位视图

64 位进程写 HKLM\Software 默认进 64 位视图；32 位进程会被重定向到 `Wow6432Node`。  
本项目是 64 位 exe（`processorArchitecture="amd64"`），不会踩这个坑，但**如果以后加 32 位 companion**，必须显式用 `KEY_WOW64_64KEY` / `KEY_WOW64_32KEY`。

### 4.3 ⚪ 能不写注册表就不写

配置优先放第 3.1 节的文件里（JSON/TOML），可读可diff可备份。  
注册表只用于「必须与系统机制集成」的场景：卸载信息、文件关联、开机自启——本项目基本用不到。

---

## 5. 错误处理与日志

### 5.1 🔴 不静默吞错

任何 `Result::Err` / `HRESULT` 失败都要做三件事：记录日志、给用户可读提示、向上返回失败状态。  
禁止 `let _ = result;` 这类静默丢弃（除了确实无关紧要的清理动作，且要注释说明）。

### 5.2 🔴 `GetLastError` 必须立刻调用

Win32 API 返回失败后，`GetLastError()` 必须**紧接着**调用——中间任何 API 调用都可能覆盖它。  
Rust `windows` crate 的 `win32_error()` 通常已帮你处理，手写 FFI 时要小心。

### 5.3 🟡 错误信息面向用户

错误提示要说清「什么操作失败、可能原因、建议动作」：

```
✗ 无法加载虚拟显示驱动
  可能原因：驱动未安装，或系统启用了驱动签名强制（DSE）
  建议：运行「检测」确认 MTT 驱动状态；若缺失，先执行静默补装
  详情：日志 %LOCALAPPDATA%\wbh\logs\run.log
```

不要把内部栈、地址、原始 HRESULT 数字直接糊给用户——放日志里。

### 5.4 🟡 日志规范（本项目已定）

- 固定位置：`%LOCALAPPDATA%\wbh\logs\run.log`（CLI 同时输出到 stderr）；
- 记录：启动 / 退出、每条 CLI 命令及参数、关键操作、错误、未捕获异常；
- 轮转：超过 5MB 归档旧文件，不无限增长；
- 脱敏：不记录密码、token、PATH 里的敏感路径；
- CLI 的 `--json` 检测结果里带 `log_path` 字段，方便 AI 定位；
- 任何路径都不要写死为 `C:\Users\<用户名>\...`。

### 5.5 🔴 未捕获异常兜底

main 外层 `catch_unwind`，写崩溃日志（`crash-YYYYMMDD.log`：时间、版本、命令、最后几步），  
然后以非 0 退出码退出。**不要静默崩溃**——AI 自动化测试时，静默崩溃等于无从排查。

---

## 6. Unicode 与中文

### 6.1 🔴 全程宽字符（W 版 API）

Win32 的 A 版 API 用系统 ANSI 代码页（中文系统一般是 GBK），W 版用 UTF-16。  
混用会导致中文路径乱码。规则：

- 所有 Win32 调用用 `XxxW` 版本；
- Rust 侧用 `std::ffi::OsString` / `windows::core::PWSTR` 传递路径，不要手工 `to_string_lossy()` 后拼路径；
- 从 W 版拿到的 UTF-16 字符串用 `String::from_utf16_lossy` 转换。

### 6.2 🔴 中文路径必须实测

本项目的常见路径 `C:\Program Files\Sunshine\...`、中文用户名目录、中文安装路径都要能跑通。  
测试时特意建一个中文用户名 / 中文路径的目录验证，不要只在英文路径上测。

### 6.3 ⚪ 控制台输出编码

CLI 在中文 Windows 的默认代码页是 936（GBK）。若要输出中文到控制台：

```rust
// 方案：设置为 UTF-8 代码页（Win10 1903+）
unsafe { SetConsoleOutputCP(65001); }
```

`--json` 输出建议全 ASCII（中文值用 `\uXXXX` 转义），避免 AI 解析时踩编码坑。

---

## 7. 进程与生命周期

### 7.1 🔴 单实例

用命名 Mutex 防重复启动，名字带全局唯一标识：

```rust
// 名字形如 Local\WBH_Toolbox_<GUID>
CreateMutexW(None, true, w!("Local\\WBH_Toolbox_7f3a..."))
```

拿到后 `GetLastError() == ERROR_ALREADY_EXISTS` 就说明已有实例，弹提示后退出。  
**注意**：用 `Local\` 前缀（每会话隔离）还是 `Global\`（跨会话）要按需求选——本项目用 `Local\`。

### 7.2 🔴 干净退出

- GUI 关闭走 `WM_CLOSE` / `WM_QUERYENDSESSION`，主动停看门狗、清 flag、关日志句柄；
- 不要用 `TerminateProcess` 杀自己；
- 退出码：0 成功、非 0 失败，CLI 尤其要明确。

### 7.3 🔴 子进程不能变孤儿（本项目的守卫/看门狗）

原脚本用「启动一个隐藏 PowerShell 当看门狗」的模式，重写时最大的风险是**主程序退出后留下孤儿进程**。规则：

1. 优先把守卫做成主进程内的线程，而不是子进程；
2. 必须用子进程时，用 **Job Object** 绑定：`CreateJobObjectW` + `AssignProcessToJobObject` + `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`，主进程退出时子进程自动被杀；
3. 每个子进程写 `.pid` 文件，退出时删；启动时检查残留 pid 并清理；
4. 看门狗必须**空闲零 CPU**（事件等待，不是轮询 sleep 循环）。

### 7.4 🟡 子进程启动参数

`CreateProcessW` 的 `lpCommandLine` 必须是**可写缓冲区**（不是只读字符串常量），  
且带空格的路径要用引号包住。用 Rust `std::process::Command` 可避开这个坑。

---

## 8. 驱动与内核（DSE）

### 8.1 🔴 64 位 Windows 强制驱动签名

从 Win10 1607 起，内核模式驱动必须有效签名（EV 证书经 WHQL 或 attestation signing），  
否则 DSE（Driver Signature Enforcement）**直接拒绝加载**，没有任何提示。

### 8.2 🔴 本项目的立场：驱动是官方的，你不用买 EV

MTT / Zako(Sunshine) 驱动由官方签名。你只负责：

- 用工具箱自带的 `本地驱动/` 原厂包（`.inf` / `.dll` / `.cat` / 原始 `vdd_settings.xml` / 原始 zip），**不要自己上网找驱动、不要改版本号**；
- 建设备节点用 `tools/nefconw.exe`（MIT，随包自带），逻辑对齐 `mtt-install.ps1`；
- 确认在 DSE 开启、Secure Boot 开启的目标机器上驱动能加载；
- 若加载失败，给出排查步骤，**不要教用户长期禁用 DSE / 开测试模式**（那是重大安全降级）。

### 8.3 🟡 虚拟屏默认状态

MTT 虚拟屏 `count=0`（只装驱动不出屏），启动按需改 1，播完回 0。  
所有「恢复默认」入口必须走同一个函数，避免多处写不一致。

---

## 9. 代码签名与 SmartScreen

### 9.1 🔴 本项目决定：exe 不签名

用户已明确决定「尽量不签名」。默认路径就是不买证书、不签名。不要自作主张买证书。


### 9.2 🟡 不签名的代价与免费缓解办法

| 现象                                                       | 免费缓解                         |
| -------------------------------------------------------- | ---------------------------- |
| SmartScreen「未知发布者」拦截                                     | README 写清：点「更多信息 → 仍要运行」，附截图 |
| 杀软误报（本软件改驱动、写 Program Files、提权、建设备节点，行为像恶意软件，误报率远高于普通工具） | 加白名单；给源码地址；靠 GitHub 开源可审计背书  |
| 双击显示「未知发布者」                                              | README 说明这是未签名导致的，属预期        |

### 9.3 ⚪ 万一以后改主意：只买 OV，不买 EV

- 2024 年 3 月起微软取消了 EV 证书的「SmartScreen 即时信任」特权——OV 和 EV 新签文件的信誉都从零开始累积。普通桌面 exe 买 OV 就够。
- 2026 参考价（仅备案，不是默认行动）：Certum OV 约 800–1200 元/年、GlobalSign OV 约 2300–2800 元/年。
- 签名必须加**时间戳**，否则证书过期后签名失效。

---

## 10. GUI 规范

### 10.1 🔴 不能阻塞 UI 线程

黑屏等待 1–2 分钟、8 秒沉降、检测扫描都是长操作，必须放后台线程，  
主线程只负责渲染和消息泵。UI 卡死 = 用户以为崩了 = 强制关窗口 = 服务半死。

### 10.2 🟡 高 DPI 实测

在 125% 和 150% 缩放的机器上各跑一遍：按钮可点、文字不糊、日志区可滚动、窗口不超屏。  
egui 有 DPI 缩放，但仍需实测（见 2.2 节）。

### 10.3 🟡 窗口与托盘

- 窗口标题含产品名和版本，方便用户识别；
- 任务栏图标与窗口图标一致（嵌入 `.ico` 资源）；
- 本项目**不做常驻托盘**（单职责工具，用完即走），除非后来明确要开机自启。

### 10.4 🔴 界面设计——直接照仓库里的 `toolbox/GUI原型.html` 还原

**不要自己重新设计界面**。仓库里已有用户认可的 `GUI原型.html`（深色、分层、无渐变发光），
原生版（egui）的任务是**忠实还原这套视觉语言**，而不是另起炉灶或套 egui 默认仪表盘风格。
先读那个 HTML 的 `<style>` 和页面结构，再动手。以下是必须还原的要点：

**配色（用 CSS 变量里的色值，egui 里定义成常量）**：

| 用途 | 色值 | 用途 | 色值 |
|---|---|---|---|
| 背景 `--bg` | `#0e1420` | 面板 `--panel` | `#151d2b` |
| 卡片 `--card` | `#1b2534` | 卡片高亮 `--card-hi` | `#223044` |
| 边框 `--border` | `#2a3a4f` | 边框强调 `--border-strong` | `#3a5170` |
| 主文字 `--text` | `#e8eef7` | 次文字 `--dim` | `#93a4bb` |
| 弱文字 `--faint` | `#64748b` | 强调色 `--accent` | `#5ac8fa` |
| 正常 `--ok` | `#4ade80` | 警告 `--warn` | `#fbbf24` |
| 关闭/未知 `--off` | `#64748b` | 错误 `--err` | `#f87171` |

字体 `Segoe UI / Microsoft YaHei / PingFang SC`；圆角统一 `10px`；**无渐变、无发光、无阴影堆砌**。
日志区用等宽字体（Consolas / Cascadia Code），底色 `#0b111c`。

**三页结构**（对应 0.4 节的 7 个功能，分页承载）：

1. **主页 `pageMain`**：顶部警告横幅（「需要双显卡」）→ 硬件结构卡（开窗自动检测，4 列网格：
   物理显示卡 / 物理卡驱动 / NVIDIA 算卡 / 算卡驱动+权限）→ 主体两栏（左：常用功能按钮；右：环境状态表）。
2. **工具页 `pageTools`**：从主页「更多工具」进入，分组展示次要功能，顶部有「← 返回」。
   ⚠️ **注意**：原型工具页里有 14 个小工具（传统菜单 / 清理痕迹 / 诊断报告 / 启动历史…），
   这是旧菜单思维的残留——**功能组织按 0.4 节的 7 职责重组，不要把 14 项照搬成 14 个按钮**。
   视觉风格（分组、卡片、mini-tag）照搬，分类和数量按 7 职责来。
3. **关于页 `pageAbout`**：见 10.5 节。

**状态可视化**：环境状态表用**彩色圆点 + 键值对**（`.dot.ok/.warn/.off/.err`），
一眼看出每项状态（达芬奇安装/授权、MTT VDD、Zako、Sunshine、配对设备、串流会话、Zako 绑定、Python、黑屏耗时）。
危险/特殊操作用 mini-tag 标注：`只读`（ro，绿）、`需确认`（cf，黄）、`需管理员`——**原生版必须在 UI 上保留这类标记**，
并且 `需确认`/`需管理员` 对应点击时的二次确认（与 CLI 的 `--yes` 是同一套逻辑，见 11.1）。

**全局日志坞（所有页面常驻最底部）**：
- 常驻日志区，带时间戳 `[HH:MM:SS]` + 颜色分级（普通 / ok 绿 / hl 蓝 / warn 黄 / err 红）；
- 三个按钮：**跟随**（新日志自动滚到底，可开可关）、**复制日志**（全部到剪贴板）、**清空**（只清显示，不影响运行）；
- 日志上限 500 行，超出丢最旧的（原型 JS 里的 `while>500 removeChild`）；
- 日志文字可选中、可复制（`user-select:text`）——排查问题的关键，别做成不可选的图片。

**底栏状态条**：显示热键 `Ctrl+Shift+Alt+Q`、守卫/看门狗数量、关于/反馈入口。

### 10.5 🔴 关于页必须做实（原型已给出样板，照抄结构）

仓库原型的 `pageAbout` 已经是现成样板，原生版照抄这个结构、换掉「原型演示」文案即可：

- **关于软件**：软件介绍文字（假 FULL 问题 + 原理，与 README 一致）、版本号、特性标签
  （双显卡专用 / MTT+Zako 双驱动 / 全自动零输入 / Sunshine 兼容）、「查看完整使用说明」按钮（内嵌 `工具说明.md` 预览）。
- **关于作者（个人主页）**：⚠️ 这里必须是**可点击跳转的真实链接**，原型里已给出——
  - **B 站主页「水芙的达芬奇」**：`https://space.bilibili.com/629073869`（这是作者主阵地，别漏）；
  - **GitHub 仓库**：`https://github.com/difaandailisi/davinci-nvidia-compute-toolbox`（开源/更新地址）。
- **反馈入口**：「反馈 / 提 Issue」按钮，跳转 `https://github.com/difaandailisi/davinci-nvidia-compute-toolbox/issues`。
- 这些是 0.4 节第 ⑦ 项「关于/介绍」的具体落地，**不许做成一句干巴巴的版本号**。

---

## 11. CLI 规范（给 AI / 脚本调用）

### 11.1 🔴 非交互是铁律

CLI 模式必须：

- 绝不弹 `MessageBox`；
- 绝不 `Read-Host` / 等键盘输入；
- 绝不 `pause`；
- 危险操作必须显式 `--yes` 才执行。

原因：改造建议文档铁律 6 记录过「GUI 调脚本忘了 `-NoPause` 会永久卡死」，  
CLI 模式同理——AI 自动化调用时，一个弹窗就是死锁。

### 11.2 🔴 结构化输出与退出码

- `detect --json` 输出固定字段的 JSON（能不能用 / 缺什么 / count / 绑卡 / 串流状态 / log_path）；
- 每条命令返回明确退出码：0 成功、非 0 失败；
- 错误写 stderr，正常结果写 stdout，不要混在一起；
- `--verbose` 输出详细过程到 stderr，供 AI 调试。

### 11.3 ⚪ CLI 与 GUI 共用同一套核心库

不要两套实现——否则行为必然分叉。核心库（检测 / 找卡 / 找达芬奇 / 读驱动状态）只写一份，  
GUI 和 CLI 都调它。

### 11.4 推荐的命令面

```
wbh.exe                       → GUI
wbh.exe detect --json         → 只读检测，结构化输出
wbh.exe launch --dry-run      → 只输出将执行的步骤，不真动系统
wbh.exe launch --yes          → 真执行全自动启动
wbh.exe zako bind|out|unbind|return
wbh.exe emergency             → 立即恢复
wbh.exe headless --enter|--exit
wbh.exe cleanup --yes
```



---

## 12. 分发形态

### 12.1 ⚪ 绿色单 exe vs MSIX

| 形态                 | 优点            | 代价                                 |
| ------------------ | ------------- | ---------------------------------- |
| **绿色单 exe**（本项目选择） | 双击即用、无安装、易分发  | 无自动卸载/回滚、无企业部署管理、SmartScreen 信誉需累积 |
| MSIX               | 有卸载、回滚、企业部署规范 | 需要打包/签名，形态变重                       |

用户选了绿色单 exe，是有意牺牲 MSIX 的部署便利——README 里说明这个取舍即可。

### 12.2 🔴 干净机器验证

交付前必须做：把 exe 拷到一台没装 Rust / .NET / Python / WebView2 的干净 Windows，  
只拷 exe（和它明确声明的外部数据），双击能跑。这是「零运行时依赖」的唯一证明。

---

## 13. 安全

### 13.1 🔴 不硬编码密钥 / token

任何凭据都不进源码和仓库。用环境变量 / 用户配置 / Windows Credential Manager。

### 13.2 🟡 防 DLL 劫持

- 加载外部 DLL 用绝对路径；
- 调用 `SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32)`；
- 不要从 exe 所在目录自动加载同名 DLL（尤其当 exe 在可写目录时）。

### 13.3 🟡 输入验证

CLI 参数、配置文件内容、读到的日志尾部都要校验长度和格式，防止畸形输入导致 panic 或越界。  
Rust 的内存安全帮你挡住大部分，但逻辑边界（数组索引、路径拼接）仍要自己把关。

---

## 14. Windows 合规验证清单（交付前逐条打勾）

| #  | 检查项                                                                                 | 判定 |
| -- | ----------------------------------------------------------------------------------- | -- |
| 0  | 功能按 7 个职责合并（含「关于/介绍」）、每个能力只有一个入口；未照搬 14 菜单 / 30 脚本                             | 🔴 |
| 1  | manifest 齐备：asInvoker + uiAccess=false + PerMonitorV2 + longPathAware + supportedOS | 🔴 |
| 2  | 只在需要时提权；热键守卫的 UIPI 冲突已选方案并写进 README                                                 | 🔴 |
| 3  | 配置/日志写在 %APPDATA% / %LOCALAPPDATA%，不写 exe 旁边                                        | 🔴 |
| 4  | Sunshine Program Files 写入是「已知例外」且标注 + 备份 + 提权写                                      | 🔴 |
| 5  | 全程 W 版 API；中文路径实测通过                                                                 | 🔴 |
| 6  | 单实例 Mutex 生效；重复启动有提示                                                                | 🔴 |
| 7  | 主线程不阻塞；看门狗/守卫自退、无孤儿进程、零 CPU                                                         | 🔴 |
| 8  | CLI 非交互：无弹窗、无 pause、退出码明确、--json 字段固定                                               | 🔴 |
| 9  | 未捕获异常有兜底日志 + 非 0 退出码                                                                | 🔴 |
| 10 | 驱动用自带包 + nefconw；DSE/Secure Boot 开启下能加载                                             | 🔴 |
| 11 | 不签名；README 有 SmartScreen / 杀软误报说明                                                   | 🔴 |
| 12 | 干净机器只拷 exe 能跑（无 .NET / Python / WebView2）                                           | 🔴 |
| 13 | 125% / 150% 高 DPI 实测；界面符合「美观、分层、无渐变发光」                                              | 🟡 |
| 14 | 日志轮转、脱敏、log_path 字段齐全                                                               | 🟡 |
| 15 | 未实测项明确标注，不声称「全部实测」                                                                  | 🔴 |



---

## 15. 一句话总结

**先按 7 个职责合并功能（含「关于/介绍」）、别照搬 14 菜单；默认普通权限 + 按需提权、manifest 写全、数据写对位置、  
全程宽字符、子进程不留孤儿、CLI 非交互、驱动用自带、exe 不签名、干净机器能跑、未测项如实标注。**

这些不是「优化建议」，是 Windows 桌面软件的基本合规线。逐条对照第 14 节清单验收，  
任何 🔴 项没过，都不要交付。
