# vdd-exit-guard.ps1 - 达芬奇退出后自动清理虚拟屏（MTT / Zako 通用）
# 由 launch.ps1 在达芬奇成功启动后拉起（独立隐藏进程）。
# 省资源：Process.WaitForExit() 内核等待，不是定时轮询，CPU 占用约等于 0；
#         达芬奇进程一退出就醒来，做完清理自己退出，不常驻。
# 防误伤：只有 flag 里的 PID == 本次达芬奇 PID 才动作。
#         旧会话遗留的守卫醒来发现 PID 对不上，立刻退出，绝不误清理你新开的屏。

param(
    [Parameter(Mandatory=$true)][int]$ResolvePid,
    [Parameter(Mandatory=$true)][ValidateSet('MTT','Zako')][string]$Target,
    [string]$DeviceId = ''
)

. (Join-Path $PSScriptRoot 'common.ps1')

$gp  = Get-GuardPaths
$log = Join-Path $gp.Root 'vdd-exit-guard.log'
function GLog {
    param([string]$m)
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    try { Add-Content -Path $log -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
}

$flag = if ($Target -eq 'MTT') { $gp.MttFlag } else { $gp.ZakoFlag }

GLog ('守卫启动：Target=' + $Target + ' ResolvePid=' + $ResolvePid + '（内核等待，零 CPU 轮询）')

# 内核等待达芬奇退出；进程已不在则直接走清理
$proc = Get-Process -Id $ResolvePid -ErrorAction SilentlyContinue
if ($proc) {
    try { $proc.WaitForExit() } catch { GLog ('WaitForExit 异常：' + $_.Exception.Message) }
}
GLog 'Resolve 已退出，开始清理'

# 给达芬奇一点时间彻底释放显示资源
Start-Sleep -Seconds 2

# --- 防误伤 1：flag 不在 = 已被紧急恢复/手动交还处理过，不重复动作 ---
if (-not (Test-Path $flag)) {
    GLog ($Target + ' 占用标志不存在（已清理或未接管），守卫退出')
    exit 0
}

# --- 防误伤 2：flag 里记的 PID 不是本次达芬奇 = 旧会话守卫，立刻退出 ---
$raw = ''
try { $raw = (Get-Content $flag -Raw -ErrorAction SilentlyContinue).Trim() } catch {}
$savedPid = 0
if ($raw -match '^PID=(\d+)') { $savedPid = [int]$Matches[1] }
if ($savedPid -gt 0 -and $savedPid -ne $ResolvePid) {
    GLog ('标志属于另一个 Resolve PID ' + $savedPid + '（本次 ' + $ResolvePid + '），判定为旧会话，守卫退出不清理')
    exit 0
}

if ($Target -eq 'MTT') {
    # 恢复默认不出屏配置（count=0 + friendlyname=default），下次启动再按需出屏
    $mttCfg = Find-MttConfig
    if ($mttCfg -and (Reset-VddDefaultNoMonitor -ConfigPath $mttCfg)) {
        GLog 'MTT 已恢复默认不出屏（count=0, friendlyname=default）'
    }
    # MTT 的"销毁虚拟显示器" = 禁用那块虚拟显示设备实例。
    # 这正是菜单 4「虚拟屏 启用/禁用」用的安全操作（Disable-PnpDevice），
    # 绝不是在设备管理器里禁用驱动本身——那个才会导致本机卡死。
    $devId = $DeviceId
    if (-not $devId -and $raw -match 'DEV=(.+)$') { $devId = $Matches[1].Trim() }
    if (-not $devId) {
        # 兜底：flag 没记设备时，取当前唯一启用的 MTT 设备（只认 MTT/Zako，不碰 GameViewer 等第三方）
        $mtt = @(Get-VirtualDevices | Where-Object { $_.Kind -eq 'MTT' -and $_.Enabled })
        if ($mtt.Count -eq 1) { $devId = $mtt[0].InstanceId }
    }
    if (-not $devId) {
        GLog '找不到要禁用的 MTT 设备实例，跳过销毁（未改动任何设备）'
    } else {
        try {
            Disable-PnpDevice -InstanceId $devId -Confirm:$False -ErrorAction Stop
            GLog ('已销毁 MTT 虚拟屏（禁用设备实例 ' + $devId + '），物理屏保留')
        } catch {
            GLog ('禁用 MTT 设备失败：' + $_.Exception.Message)
        }
    }
} else {
    # 单卡无头串流模式：达芬奇退出也绝不碰 Zako——碰了就断 Moonlight 串流。
    if (Test-StreamMode) {
        GLog '串流模式保护已置位（stream-mode.flag）：达芬奇退出也不碰 Zako，避免打断串流；守卫退出'
        Remove-Item $flag -Force -ErrorAction SilentlyContinue
        exit 0
    }
    # Zako：沿用已验证逻辑——销毁 monitor + 解绑回 default + 清占用标志
    $py  = Find-PythonExe
    $ctl = Join-Path $gp.Root 'lib\zako-ctl.py'
    if (-not $py -or -not (Test-Path $ctl)) {
        GLog '找不到 Python 或 zako-ctl.py，无法自动交还；请到菜单 5 选 6 手动交还'
        exit 1
    }
    # 串流保护：RELOAD_DRIVER 会清掉旧 monitor（中断串流）。Sunshine 是常驻服务，进程在≠串流中；
    # 用 Test-SunshineStreaming 读日志确认真会话。只有明确活动串流才不碰 Zako 并保留标志，
    # 否则正常清理——避免"达芬奇卡死后虚拟屏残留、重启仍占用"。
    $sunInfo = Test-SunshineStreaming
    if ([bool]$sunInfo.Streaming) {
        GLog ('检测到活动串流会话（' + $sunInfo.Client + '）：Zako 完全不碰，避免中断串流；保留标志，守卫退出')
        exit 0
    }
    GLog ('Sunshine 无活动串流会话（' + $sunInfo.Reason + '）：正常清理 Zako 虚拟屏')
    $out = & $py $ctl 'DESTROYMONITOR' 2>&1
    GLog ('DESTROYMONITOR :: ' + ($out | Out-String).Trim())
    $cfg = Find-ZakoConfig
    if ($cfg) {
        $old = Get-XmlValue -path $cfg -tag 'friendlyname'
        $oldCount = Get-XmlValue -path $cfg -tag 'count'
        if (Reset-VddDefaultNoMonitor -ConfigPath $cfg) {
            GLog ('Zako 已恢复默认不出屏：count ' + $(if ($oldCount) { $oldCount } else { '未设' }) + ' -> 0，friendlyname ' + $old + ' -> default')
        }
        $out2 = & $py $ctl 'RELOAD_DRIVER' 2>&1
        GLog ('RELOAD_DRIVER :: ' + ($out2 | Out-String).Trim())
    } else {
        GLog '未找到 Zako 配置，跳过解绑'
    }
}

Remove-Item $flag -Force -ErrorAction SilentlyContinue
GLog ('已清理 ' + $Target + ' 虚拟屏并释放占用标志，守卫退出')
