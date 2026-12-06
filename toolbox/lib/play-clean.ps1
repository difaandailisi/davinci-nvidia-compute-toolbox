# play-clean.ps1 - "省心模式"专用：启动成功后的一次性清理
# 只被 quick.ps1 调用；现有选项 9 / 3 / 2 的成功流程完全不走这里。
# 清理范围：
#   1) 退出守卫（vdd-exit-guard.ps1，内核等待进程）—— 按 PID 文件结束
#   2) 紧急守卫（Ctrl+Shift+Alt+Q 热键监听）—— 通过 Stop-EmergencyGuard 体面退出
#   3) MTT 虚拟屏 —— 禁用"设备实例"（菜单 4 同款安全操作，绝不禁用驱动本身）
#   4) Zako 虚拟屏 —— friendlyname 回 default + DESTROYMONITOR + RELOAD_DRIVER（Sunshine 串流中跳过）
# 前提：用户实测达芬奇正常播放后，禁用/启用/卸载虚拟屏都不影响播放（GL context 启动瞬间已固化）。

. (Join-Path $PSScriptRoot 'common.ps1')

function Invoke-PlayClean {
    param([switch]$GuardsOnly)   # 第一段只退守卫；第二段（默认）退守卫 + 清两个虚拟屏
    $gp = Get-GuardPaths
    $log = Join-Path $gp.Root 'play-clean.log'
    $script:steps = @()

    function PLog {
        param([string]$m)
        $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
        try { Add-Content -Path $log -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
        Write-Host ('    ' + $m)
        $script:steps += $m
    }

    PLog ('=== 省心模式清理开始' + $(if ($GuardsOnly) { '（第一段：只退守卫）' } else { '（第二段：守卫 + 虚拟屏）' }) + ' ===')

    # 1) 退出守卫：PID 由 launch.ps1 在拉起时写入，避免误杀别的 powershell
    $egPid = 0
    try {
        if (Test-Path $gp.ExitGuardPid) {
            $raw = (Get-Content $gp.ExitGuardPid -Raw -ErrorAction SilentlyContinue).Trim()
            if ($raw -match '^\d+$') { $egPid = [int]$raw }
        }
    } catch {}
    if ($egPid -gt 0) {
        $proc = Get-Process -Id $egPid -ErrorAction SilentlyContinue
        if ($proc -and $proc.ProcessName -match 'powershell') {
            try {
                Stop-Process -Id $egPid -Force -ErrorAction Stop
                PLog ('已结束退出守卫 PID=' + $egPid)
            } catch { PLog ('结束退出守卫失败：' + $_.Exception.Message) }
        } else {
            PLog ('退出守卫 PID=' + $egPid + ' 已不在运行，跳过')
        }
    } else {
        PLog '没有记录到退出守卫 PID，跳过'
    }
    Remove-Item $gp.ExitGuardPid -Force -ErrorAction SilentlyContinue

    if ($GuardsOnly) {
        # 第二段再处理紧急守卫，让用户在缓冲 20 秒内仍有热键兜底
        PLog '=== 第一段完成：退出守卫已结束，紧急守卫保留到缓冲结束（热键仍可用） ==='
        return ,$script:steps
    }

    # 2) 紧急守卫：停止热键监听（本次播放期间 Ctrl+Shift+Alt+Q 将失效，可用菜单 8 / 紧急恢复.bat 重开）
    try {
        if (Get-EmergencyGuardPid) {
            Stop-EmergencyGuard
            PLog '已结束紧急守卫（热键 Ctrl+Shift+Alt+Q 本次失效，菜单 8 可重开）'
        } else {
            PLog '紧急守卫未运行，跳过'
        }
    } catch { PLog ('结束紧急守卫失败：' + $_.Exception.Message) }

    # 3) MTT：恢复默认不出屏（count=0 + friendlyname=default）+ 禁用设备实例（安全操作；绝不禁用驱动本身）
    try {
        $mttCfg = Find-MttConfig
        if ($mttCfg) {
            $cur = Get-XmlValue -path $mttCfg -tag 'count'
            if (Reset-VddDefaultNoMonitor -ConfigPath $mttCfg) { PLog ('MTT 已恢复默认不出屏：count ' + $cur + ' -> 0') }
        }
        $mtts = @(Get-VirtualDevices | Where-Object { $_.Kind -eq 'MTT' -and $_.Enabled })
        if ($mtts.Count -eq 0) {
            PLog 'MTT 虚拟屏当前未启用，跳过'
        } else {
            foreach ($d in $mtts) {
                try {
                    Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$False -ErrorAction Stop
                    PLog ('已禁用 MTT 虚拟屏设备实例：' + $d.InstanceId)
                } catch { PLog ('禁用 MTT 设备失败：' + $_.Exception.Message) }
            }
        }
    } catch { PLog ('枚举 MTT 设备失败：' + $_.Exception.Message) }
    Remove-Item $gp.MttFlag -Force -ErrorAction SilentlyContinue

    # 4) Zako：恢复默认不出屏交还 Sunshine。
    # 串流保护：RELOAD_DRIVER 会清掉旧 monitor（中断串流）。Sunshine 常驻服务，进程在≠串流中；
    # 用 Test-SunshineStreaming 读日志确认真会话。只有 stream-mode.flag 或明确活动串流才不碰 Zako，
    # 否则一律清理，避免虚拟屏残留占用。
    $streamLocked = Test-StreamMode
    $sunInfo = Test-SunshineStreaming
    $sunStreaming = [bool]$sunInfo.Streaming
    if ($streamLocked) {
        PLog '串流模式保护已置位（stream-mode.flag）：Zako 完全不碰，避免打断 Moonlight 串流'
    } elseif ($sunStreaming) {
        PLog ('检测到活动串流会话（' + $sunInfo.Client + '）：Zako 完全不碰，避免中断串流')
    } else {
        PLog ('Sunshine 无活动串流会话（' + $sunInfo.Reason + '）：安全清理 Zako 虚拟屏')
        try {
            $cfg = Find-ZakoConfig
            if ($cfg) {
                $old = Get-XmlValue -path $cfg -tag 'friendlyname'
                $oldCount = Get-XmlValue -path $cfg -tag 'count'
                if (Reset-VddDefaultNoMonitor -ConfigPath $cfg) {
                    PLog ('Zako 已恢复默认不出屏：count ' + $(if ($oldCount) { $oldCount } else { '未设' }) + ' -> 0，friendlyname ' + $old + ' -> default')
                }
            } else {
                PLog '未找到 Zako 配置文件，跳过解绑'
            }
            $py = Find-PythonExe
            $ctl = Join-Path $gp.Root 'lib\zako-ctl.py'
            if ($py -and (Test-Path $ctl)) {
                $out = & $py $ctl 'DESTROYMONITOR' 2>&1
                PLog ('DESTROYMONITOR :: ' + ($out | Out-String).Trim())
                $out2 = & $py $ctl 'RELOAD_DRIVER' 2>&1
                PLog ('RELOAD_DRIVER :: ' + ($out2 | Out-String).Trim())
            } else {
                PLog '找不到 Python / zako-ctl.py，跳过 Zako IOCTL'
            }
        } catch { PLog ('Zako 清理失败：' + $_.Exception.Message) }
    }
    if (-not $sunStreaming -and -not $streamLocked) { Remove-Item $gp.ZakoFlag -Force -ErrorAction SilentlyContinue }

    PLog '=== 省心模式清理完成，达芬奇本次播放不受影响 ==='
    return ,$script:steps
}
