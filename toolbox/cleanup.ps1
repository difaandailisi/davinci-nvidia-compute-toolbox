# cleanup.ps1 - 清理工具箱痕迹 / 恢复默认（需确认）
# 做三件事：① 停掉所有工具箱守卫进程（零残留）② 恢复虚拟驱动配置为默认不出屏
#           ③ 清掉工具箱自己的标志文件。不卸载驱动、不改 Sunshine 配置、不动达芬奇。
# 串流保护：Sunshine 在串流 / stream-mode.flag 置位时，Zako 一律不碰。
# 用法：cleanup.ps1 [-NoPause] [-AssumeYes]
param([switch]$NoPause, [switch]$AssumeYes)

. (Join-Path $PSScriptRoot 'lib\common.ps1')

$gp = Get-GuardPaths

HR
Say '清理工具箱痕迹 / 恢复默认'
HR
Info '会做：停守卫进程、恢复虚拟驱动默认不出屏（count=0）、清工具箱标志文件。'
Info '不会做：卸载驱动、改 Sunshine 配置、关闭达芬奇、动串流中的 Zako。'
HR

if (-not $AssumeYes) {
    if (-not (Confirm '确定清理吗？')) { Info '已取消'; if (-not $NoPause) { Pause-BeforeExit }; return }
}

# 1) 停守卫（复用现成的 Stop-OwnedGuards，它按 pid 文件精确停，不误伤）
try {
    $stopped = @(Stop-OwnedGuards -Quiet)
    if ($stopped.Count) { Ok ('已结束守卫进程：' + ($stopped -join '、')) }
    else { Info '没有运行中的守卫进程' }
} catch { Warn ('停守卫时出错：' + $_.Exception.Message) }

# 2) 恢复配置为默认不出屏。串流模式下 Zako 完全不碰。
$streaming = $false
try { $streaming = (Test-SunshineStreaming).Streaming } catch { }
$streamMode = Test-StreamMode

$mttCfg = Find-MttConfig
if ($mttCfg) {
    if (Reset-VddDefaultNoMonitor -ConfigPath $mttCfg) { Ok 'MTT 配置已恢复默认（count=0 / friendlyname=default）' }
} else { Info '未装 MTT 驱动，跳过' }

$zakoCfg = Find-ZakoConfig
if ($zakoCfg) {
    if ($streamMode -or $streaming) {
        Warn '串流模式/串流中：Zako 配置完全不碰（避免中断 Sunshine）；标志保留。'
    } else {
        if (Reset-VddDefaultNoMonitor -ConfigPath $zakoCfg) { Ok 'Zako 配置已恢复默认（count=0 / friendlyname=default）' }
        Remove-Item $gp.ZakoFlag -Force -ErrorAction SilentlyContinue
    }
} else { Info '未装 Zako 驱动，跳过' }

# 3) 清工具箱自己的标志文件（不是驱动，只是内部记号）
$flags = @(
    $gp.ActiveFlag,
    $gp.SessionGuardFlag,
    $gp.PidFile,
    $gp.StopFile,
    $gp.ExitGuardPid
)
foreach ($f in $flags) { Remove-Item $f -Force -ErrorAction SilentlyContinue }
Ok '工具箱运行标志已清除'

# 注意：stream-mode.flag 不在这里清——退出串流模式请走 headless-stream.ps1 -ExitMode。
if ($streamMode) { Info '串流模式标志保留中；要退出请用「退出串流模式」入口。' }

HR
Ok '清理完成。驱动本身未卸载，需要时随时可用。'
if (-not $NoPause) { Pause-BeforeExit }
