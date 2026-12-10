# auto.ps1 - 全自动模式：零输入，自动完成全部准备 + 启动 + 恢复
# 设计目标：用户不需要回答任何 Y/N，不需要选 A/B，不需要选屏幕编号。
# 唯一要做的：看着黑屏发生，等达芬奇打开，最后进项目点播放。
param([switch]$NoSound, [switch]$Auto, [switch]$NoPause)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
# 2026-12-11：启动前只读体检（设备/ICD指向/GL落点/Resolve进程），不改启动路线
. (Join-Path $PSScriptRoot 'lib\preflight.ps1')
try { Show-Preflight } catch { Warn ('启动前体检异常（忽略，不影响启动）：' + $_.Exception.Message) }

$root = Get-ToolboxRoot
function L { param([string]$m) Write-Host ('[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m) }
# GUI 隐藏窗口调用时绝不能 Read-Host（无控制台会永久卡死）
function Pause-BeforeExit {
    param([string]$m = '按回车返回菜单...')
    if ($NoPause) { return }
    Write-Host ''
    Read-Host ('  ' + $m) | Out-Null
}

HR
Say '       全 自 动 模 式   （零 输 入）'
HR
Info '本模式不需要你输入任何东西：不回答 Y/N、不选 A/B、不选屏幕编号。'
Info '我自动完成：硬件判定 → 选已绑算卡的虚拟屏 → 只留这一块屏 → 启动达芬奇 → 等它彻底打开 → 恢复物理屏。'
Info '物理屏会黑屏一段时间（宁可慢也要稳）。黑屏时请勿关机；卡死请按 Ctrl+Shift+Alt+Q。'
Info 'Zako 由 Sunshine 开着也能用：本模式会接管它绑到算卡，达芬奇退出后自动解绑交还 Sunshine（不用来回手动切）。'
Info '接管 Zako 会中断 Sunshine 当前串流；串流结束后 Sunshine 会自动重建虚拟屏。'
Info '守卫退出时机：热键守卫(Ctrl+Shift+Alt+Q)和"退出达芬奇后清虚拟屏"守卫，在你按回车返回菜单时自动结束；'
Info '中途卡死随时按热键恢复；若直接点窗口 X 关掉，看门狗会兜底自动收守卫，不留孤儿进程占资源。'
HR

# ---------- 1) 硬件前提：不满足就直接停，不询问（问了也不是全自动） ----------
$topo = Test-TargetTopology
if (-not $topo.Ready) {
    Show-TopologyWarning
    Err '硬件不满足前提，全自动模式已停止。本方案只支持「带物理接口显卡 + 无物理接口 NVIDIA 算卡」双显卡结构。'
    Pause-BeforeExit '按回车返回菜单...'
    return
}
Ok ('硬件结构 OK：显示卡 ' + ($topo.DisplayGpus -join '/') + ' ；算卡 ' + ($topo.ComputeGpus -join '/'))
$computeName = [string]@($topo.ComputeGpus)[0]

# ---------- 2) 达芬奇路径 ----------
$resolve = (Find-ResolveExe | Select-Object -First 1)
if (-not $resolve) {
    Err '找不到 Resolve.exe。请先安装达芬奇，或先用菜单 1 检测。'
    Pause-BeforeExit '按回车返回菜单...'
    return
}
Ok ('达芬奇：' + $resolve)

# ---------- 3/4) 一键配屏（与菜单 2/3 共用同一套逻辑）----------
# 看哪块驱动真的出了屏就直接用它；自动绑卡、启用目标、禁用冲突屏。
Info '正在自动配屏（选已出屏且已绑算卡的那块，关掉冲突屏）...'
$prep = Ensure-VddReady
foreach ($a in $prep.Actions) { Info ('  ' + $a) }
if (-not $prep.Ok) {
    Err '自动配屏失败：' + ($prep.Actions -join '；')
    Info '请先走菜单 6 安装虚拟显示驱动，或用菜单 5 手动绑卡。'
    Pause-BeforeExit '按回车返回菜单...'
    return
}
Ok ('虚拟屏已就绪：只用 ' + $prep.Target + '（已绑 ' + $prep.Compute + '）')

# ---------- 5) 交给核心时序，全自动执行（不询问、不等回车） ----------
L '准备完成 → 进入全自动启动时序（不询问，直接执行）'
& (Join-Path $root 'launch.ps1') -Auto -NoPause -NoSound:$NoSound

L '全自动流程结束。最后一步仍需你手动：在达芬奇里进项目 → 点播放 → 确认不弹 FULL 且画面在动。'
Pause-BeforeExit '按回车返回菜单...'
