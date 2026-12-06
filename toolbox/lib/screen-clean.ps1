# screen-clean.ps1 - 播放就绪后自动清掉虚拟屏（达芬奇本次播放不受影响）
# 原理：GL context 在达芬奇启动瞬间已固化到算卡，之后禁用 MTT 设备实例 / Zako 回 default
#       都不影响本次播放（用户实测）。下次启动达芬奇时 Ensure-VddReady 会按需重建。
# 与 play-clean.ps1 的区别：这里只清屏，不动守卫（守卫有自己的生命周期：按 ENTER / 点 X 自动收）。
# 幂等：重复调用无害；Sunshine 串流中跳过 Zako 销毁，避免中断串流。

. (Join-Path $PSScriptRoot 'common.ps1')

function Invoke-ScreenClean {
    param([int]$DelaySeconds = 12)
    $gp = Get-GuardPaths
    $failures = @()   # 汇总清理失败项，结尾如实报告，绝不"报喜不报忧"
    $log = Join-Path $gp.Root 'screen-clean.log'
    function SLog {
        param([string]$m)
        $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
        try { Add-Content -Path $log -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
        Write-Host ('    ' + $m)
    }

    SLog '=== 播放就绪，自动清虚拟屏开始 ==='
    if ($DelaySeconds -gt 0) {
        SLog ('缓冲 ' + $DelaySeconds + ' 秒（让你先进项目点播放，确认画面在动）...')
        for ($i = $DelaySeconds; $i -ge 1; $i--) {
            Write-Host ("`r      自动清屏倒计时 " + $i.ToString().PadLeft(2) + ' 秒（按 Ctrl+Shift+Alt+Q 可紧急恢复）  ') -NoNewline
            Start-Sleep -Milliseconds 1000
        }
        Write-Host ''
    }

    # --- MTT：恢复默认配置（count=0 + friendlyname=default）+ 禁用设备实例 ---
    try {
        $mttCfg = Find-MttConfig
        if ($mttCfg) {
            $cur = Get-XmlValue -path $mttCfg -tag 'count'
            if (Reset-VddDefaultNoMonitor -ConfigPath $mttCfg) {
                SLog ('MTT 已恢复默认不出屏：count ' + $cur + ' -> 0，friendlyname -> default')
            } else { SLog ('MTT 配置恢复失败：' + $mttCfg) }
        }
        $mtts = @(Get-VirtualDevices | Where-Object { $_.Kind -eq 'MTT' -and $_.Enabled })
        foreach ($d in $mtts) {
            try {
                Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$False -ErrorAction SilentlyContinue
                SLog ('已禁用 MTT 虚拟屏设备实例：' + $d.InstanceId)
            } catch { SLog ('禁用 MTT 失败：' + $_.Exception.Message) }
        }
        if ($mtts.Count -eq 0) { SLog 'MTT 虚拟屏未启用，跳过' }
    } catch { SLog ('MTT 清屏失败：' + $_.Exception.Message) }
    Remove-Item $gp.MttFlag -Force -ErrorAction SilentlyContinue

    # --- Zako：恢复默认配置 + DESTROYMONITOR ---
    # 串流保护：RELOAD_DRIVER 会清掉旧 monitor（中断串流）。但 Sunshine 是常驻服务，
    # 进程在 ≠ 正在串流——用 Test-SunshineStreaming 读日志确认真会话，别再用进程名误判。
    # 只有 stream-mode.flag 或明确的活动串流会话才不碰 Zako；其余情况一律清理，
    # 否则会留下虚拟屏占用（重启后仍在）。
    $streamLocked = Test-StreamMode
    $sunInfo = Test-SunshineStreaming
    $sunStreaming = [bool]$sunInfo.Streaming
    if ($streamLocked) {
        SLog '串流模式保护已置位（stream-mode.flag）：Zako 完全不碰，避免打断 Moonlight 串流'
    } elseif ($sunStreaming) {
        SLog ('检测到活动串流会话（' + $sunInfo.Client + '）：Zako 完全不碰，避免中断串流')
    } else {
        SLog ('Sunshine 无活动串流会话（' + $sunInfo.Reason + '）：安全清理 Zako 虚拟屏')
        try {
            $cfg = Find-ZakoConfig
            if ($cfg) {
                $old = Get-XmlValue -path $cfg -tag 'friendlyname'
                $oldCount = Get-XmlValue -path $cfg -tag 'count'
                if (Reset-VddDefaultNoMonitor -ConfigPath $cfg) {
                    SLog ('Zako 已恢复默认不出屏：count ' + $(if ($oldCount) { $oldCount } else { '未设' }) + ' -> 0，friendlyname ' + $(if ($old) { $old } else { '未设' }) + ' -> default')
                } else { $failures += 'Zako 配置恢复失败（' + $cfg + '）——多为权限不足，请用提权的正式入口重试'; SLog ('[!] ' + $failures[-1]) }
            }
            $py = Find-PythonExe
            $ctl = Join-Path $gp.Root 'lib\zako-ctl.py'
            if ($py -and (Test-Path $ctl)) {
                $out = & $py $ctl 'DESTROYMONITOR' 2>&1
                SLog ('DESTROYMONITOR :: ' + ($out | Out-String).Trim())
                $out2 = & $py $ctl 'RELOAD_DRIVER' 2>&1
                SLog ('RELOAD_DRIVER :: ' + ($out2 | Out-String).Trim())
            } else { $failures += '找不到 Python / zako-ctl.py，跳过 Zako IOCTL'; SLog ('[!] ' + $failures[-1]) }
        } catch { $failures += 'Zako 清屏失败：' + $_.Exception.Message; SLog ('[!] ' + $failures[-1]) }
    }
    # 占用标志只是工具箱内部记号；串流中/串流模式保护下保留（退出守卫据此判断），否则清掉
    if (-not $sunStreaming -and -not $streamLocked) { Remove-Item $gp.ZakoFlag -Force -ErrorAction SilentlyContinue }

    if ($failures.Count -gt 0) {
        SLog ('=== 清屏未完全成功（' + $failures.Count + ' 项失败）：虚拟屏可能仍被占用。请右键「以管理员身份运行」工具箱后重试「清理痕迹」===')
    } else {
        SLog '=== 自动清屏完成，达芬奇本次播放不受影响 ==='
    }
}
