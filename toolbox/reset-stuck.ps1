# reset-stuck.ps1 - 一键清残留：专治"卡死/重启后虚拟屏被占用"
# 做什么：停残留守卫 → 恢复 MTT/Zako 默认不出屏(count=0) → 销毁 Zako monitor → 清所有过期标志
# 不做什么：不卸载驱动、不改 Sunshine 配置、不动达芬奇、不动真在串流的 Zako
# 前提：管理员权限（写 C:\Program Files\Sunshine\config 和 Zako IOCTL 都要）
# 用法：右键"以管理员身份运行"，或 GUI「更多工具 → 一键清残留」
param([switch]$NoPause, [switch]$AssumeYes)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
$gp = Get-GuardPaths
$root = Get-ToolboxRoot

HR
Say '      一键清残留 —— 恢复虚拟屏默认状态'
HR
if (-not (Test-IsAdmin)) {
    Err '当前不是管理员权限！写不了 Zako 配置和 IOCTL。'
    Info '请右键本脚本/GUI →「以管理员身份运行」后重试。'
    if (-not $NoPause) { Pause-BeforeExit }
    exit 1
}
Ok '管理员权限 OK'

# 串流保护：真在串流时不碰 Zako（stream-mode.flag 最高优先级）
$streamLocked = Test-StreamMode
$sunInfo = Test-SunshineStreaming
$sunStreaming = [bool]$sunInfo.Streaming
Info ('串流状态：stream-mode=' + $streamLocked + ' / 活动会话=' + $sunStreaming + '（' + $sunInfo.Reason + '）')

if (-not $AssumeYes) {
    if (-not (Confirm '确定清理残留、恢复虚拟屏默认不出屏吗？')) { Info '已取消'; if (-not $NoPause) { Pause-BeforeExit }; exit 0 }
}

# 1) 停残留守卫（按 pid 文件精确停，过期的自动跳过）
try {
    $stopped = @(Stop-OwnedGuards -Quiet)
    if ($stopped.Count) { Ok ('已结束残留守卫：' + ($stopped -join '、')) }
    else { Info '没有运行中的守卫' }
} catch { Warn ('停守卫出错：' + $_.Exception.Message) }

# 2) MTT 恢复默认（count=0 / friendlyname=default）+ 禁用设备实例
$mttCfg = Find-MttConfig
if ($mttCfg) {
    $cur = Get-XmlValue -path $mttCfg -tag 'count'
    if (Reset-VddDefaultNoMonitor -ConfigPath $mttCfg) { Ok ('MTT 已恢复默认：count ' + $cur + ' -> 0') }
    else { Err 'MTT 配置恢复失败' }
    foreach ($d in @(Get-VirtualDevices | Where-Object { $_.Kind -eq 'MTT' -and $_.Enabled })) {
        try { Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$False -ErrorAction Stop; Ok ('已禁用 MTT 设备：' + $d.InstanceId) }
        catch { Warn ('禁用 MTT 失败：' + $_.Exception.Message) }
    }
} else { Info '未装 MTT，跳过' }

# 3) Zako：只有明确活动串流/串流模式才不碰；否则恢复默认 + 销毁 monitor
$py = Find-PythonExe
$ctl = Join-Path $root 'lib\zako-ctl.py'
$zakoCfg = Find-ZakoConfig
if ($streamLocked -or $sunStreaming) {
    Warn '串流模式/活动串流中：Zako 完全不碰；标志保留。要退出串流请先走「退出串流模式」。'
} elseif ($zakoCfg) {
    $cur = Get-XmlValue -path $zakoCfg -tag 'count'
    if (Reset-VddDefaultNoMonitor -ConfigPath $zakoCfg) { Ok ('Zako 已恢复默认：count ' + $cur + ' -> 0 / friendlyname -> default') }
    else { Err ('Zako 配置恢复失败：' + $zakoCfg) }
    if ($py -and (Test-Path $ctl)) {
        $out = & $py $ctl 'DESTROYMONITOR' 2>&1
        Say ('  DESTROYMONITOR :: ' + ($out | Out-String).Trim())
        $out2 = & $py $ctl 'RELOAD_DRIVER' 2>&1
        Say ('  RELOAD_DRIVER :: ' + ($out2 | Out-String).Trim())
        Ok '已向 Zako 发送销毁/重载指令'
    } else { Err '找不到自带 Python / zako-ctl.py' }
} else { Info '未装 Zako，跳过' }

# 4) 清所有过期标志/PID 文件（不是驱动，只是内部记号）
$flags = @(
    $gp.ActiveFlag, $gp.SessionGuardFlag, $gp.PidFile, $gp.StopFile,
    $gp.ExitGuardPid, $gp.ZakoFlag, $gp.MttFlag,
    (Join-Path $root 'guard-watchdog.pid')
)
foreach ($f in $flags) { Remove-Item $f -Force -ErrorAction SilentlyContinue }
Ok '过期标志/PID 文件已清除'
if ($streamLocked) { Info 'stream-mode.flag 保留中；退出串流请用「退出串流模式」入口。' }

# 5) 复核结果
HR
Say '复核：'
foreach ($vc in @(Get-VirtualDevices)) {
    Say ('  ' + $vc.Kind + ' ' + $vc.Name + '  Enabled=' + $vc.Enabled)
}
if ($zakoCfg) { Info ('Zako count = ' + (Get-XmlValue -path $zakoCfg -tag 'count') + '（0 = 默认不出屏）') }
if ($mttCfg) { Info ('MTT  count = ' + (Get-XmlValue -path $mttCfg -tag 'count') + '（0 = 默认不出屏）') }
HR
Ok '清理完成。若上面 count 仍不是 0，说明权限或路径异常，请把输出发我。'
if (-not $NoPause) { Pause-BeforeExit }
