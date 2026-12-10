# headless-stream.ps1 - 单卡无头 + Sunshine 串流模式（选项12）
# 场景：机器只有一张无物理接口的 NVIDIA 算卡、没有物理显示器。
#       用 Sunshine 的 Zako 虚拟屏 + Moonlight（平板/手机）串流来操作达芬奇。
# 与本工具箱其它选项的本质区别：
#   - 现有 1-11 是「双显卡 + 物理屏」，GL 落点靠临时虚拟屏切到算卡，播完恢复物理屏。
#   - 本模式是「单卡无头 + 串流」，GL 天然落在唯一的 NVIDIA 卡上（无假 FULL），
#     虚拟屏由 Sunshine 原生接管（串流开始建屏、结束销毁）。
# 虚拟屏分工（关键时机）：
#   - 串流【前】：绑卡 + 检测 Zako 屏在不在，没有就补建一块 CREATEMONITOR（此时无串流，安全）。
#   - 串流【中】：全程只读——绝不 SETGPU/RELOAD/CREATEMONITOR/DESTROY，碰一下就断流。
#   - 独占模式由 Sunshine 自己的 display_device_prep=ensure_primary 提供，我们不改它的配置。
# 铁律：进入本模式后，达芬奇播放中 / 按回车 / 点 X / 任何守卫，一律不碰 Zako——
#       碰了就断串流。用 stream-mode.flag 标志告诉所有清理脚本跳过 Zako。
# 用法：
#   headless-stream.ps1           菜单调用（有确认提示）
#   headless-stream.ps1 -Auto     GUI/自动调用（零输入）
#   headless-stream.ps1 -ExitMode 退出串流模式：清标志 + 恢复 Zako 默认（无串流时）

param(
    [switch]$Auto,
    [switch]$ExitMode,
    [switch]$NoPause,
    [switch]$DryRun
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
# 2026-12-11：启动前只读体检（设备/ICD指向/GL落点/Resolve进程），不改启动路线
. (Join-Path $PSScriptRoot 'lib\preflight.ps1')
try { Show-Preflight } catch { Warn ('启动前体检异常（忽略，不影响启动）：' + $_.Exception.Message) }

$gp = Get-GuardPaths

# ---------- 退出模式：清标志 + 恢复 Zako 默认 ----------
if ($ExitMode) {
    HR
    Say '退出「单卡无头串流模式」'
    $st = Test-SunshineStreaming
    Set-StreamMode -Off
    Ok '已清除串流模式标志（守卫恢复正常的 Zako 清理逻辑）'
    if ($st.Streaming) {
        Warn ('Sunshine 仍在串流（' + $st.Client + '）：不动 Zako，等它自己结束；标志已清，下次守卫按默认处理')
    } else {
        $cfg = Find-ZakoConfig
        if ($cfg) {
            Reset-VddDefaultNoMonitor -ConfigPath $cfg | Out-Null
            Info 'Zako 配置已恢复默认（count=0 / friendlyname=default），不销毁正在使用的屏'
        }
    }
    if (-not $NoPause) { Pause-BeforeExit }
    return
}

HR
Say '单卡无头 + Sunshine 串流模式'
Say '适用：一张无接口 NVIDIA 算卡 + 无物理显示器，用平板/手机串流操作达芬奇'
HR

# ---------- 1) 硬件前提 ----------
Step 1 6 '检测硬件结构（单卡无头）'
$topo = Test-HeadlessTopology
if ($topo.Ready) {
    Ok ('单卡无头结构 OK：' + $topo.ComputeGpu + '，无物理显示器')
} else {
    Warn '硬件前提不完全符合：'
    foreach ($r in $topo.Reasons) { Info $r }
    if ($topo.DisplayGpus.Count -gt 0) {
        Info '有物理屏时，用菜单 9/10 直接出屏更快；本模式是给无物理屏机器用的。'
    }
    if (-not $Auto) {
        if (-not (Confirm '仍要按单卡无头模式继续吗？')) { return }
    } else {
        Info '自动模式：继续（有物理屏也不影响串流，只是非最优选）'
    }
}
$compute = $topo.ComputeGpu
if (-not $compute) { $compute = @(Get-ComputeGpu | Where-Object { $_.IsCompute } | Select-Object -First 1).Name }
if (-not $compute) { Err '找不到无物理接口的 NVIDIA 算卡，无法绑卡；本模式停止'; if (-not $NoPause) { Pause-BeforeExit }; return }
Ok ('目标算卡：' + $compute)

# ---------- 2) Sunshine ----------
Step 2 6 '检测 Sunshine（含 Foundation 分支）'
$sun = Get-SunshineInfo
if (-not $sun) {
    Err '没有检测到 Sunshine 安装。本模式依赖 Sunshine 的 Zako 虚拟屏 + Moonlight 串流，请先安装 Sunshine。'
    if (-not $NoPause) { Pause-BeforeExit }
    return
}
Ok ('Sunshine：' + $sun.Version + ($(if ($sun.IsFoundation) { '（Foundation 分支，深度集成 Zako）' } else { '（原版分支，Zako 支持取决于版本）' })))

# ---------- 3) 配对设备 ----------
Step 3 6 '检测已配对的平板/手机（Moonlight 客户端）'
$clients = @(Get-SunshinePairedClients | Where-Object { $_.HasCert })
if ($clients.Count -eq 0) {
    Warn 'Sunshine 里没有已配对的客户端。'
    Info '请先在平板/手机装 Moonlight -> 连接本机 Sunshine -> 在 Sunshine Web UI(47990) 输入 PIN 完成配对。'
    Info '配对完成后重跑本模式即可。'
    if (-not $NoPause) { Pause-BeforeExit }
    return
}
Ok ('已配对 ' + $clients.Count + ' 台设备：' + (($clients | ForEach-Object { $_.Name }) -join '、'))

# ---------- 4) Zako 绑卡 + 检测/补建虚拟屏 ----------
Step 4 6 '确保 Zako 绑到无头算卡，并在串流前检测/补建虚拟屏'
$binding = Get-ZakoBindingVerified -TargetGpu $compute
if (-not $binding.Ok) {
    Err ('Zako 绑卡前置失败：' + $binding.Reason)
    if (-not $NoPause) { Pause-BeforeExit }
    return
}

# 最关键的分水岭：串流中一律只读，绝不 SETGPU/RELOAD/CREATEMONITOR/DESTROY。
$streamNow = Test-SunshineStreaming
if ($streamNow.Streaming) {
    Warn ('检测到 Sunshine 正在串流（' + $streamNow.Client + '）：Zako 全程只读，不动绑卡、不建屏、不重载')
    Info '此时任何 IOCTL 都会断流；绑卡/建屏留到串流结束后再做。'
    if (-not $binding.BoundToCompute) {
        Warn ('当前 Zako 未绑到算卡（' + $binding.Reason + '）——但串流中不能改，请在串流结束后重跑本模式')
    }
} else {
    Info '当前无活动串流：可以安全执行绑卡与建屏'
    if ($binding.BoundToCompute) {
        Ok ('Zako 配置已绑到算卡（friendlyname=' + $binding.FriendlyName + '）')
    } else {
        Info ('当前 Zako friendlyname = ' + $(if ($binding.FriendlyName) { $binding.FriendlyName } else { '未设' }) + '，准备绑到算卡')
    }

    $py = Find-PythonExe
    $ctl = Join-Path $gp.Root 'lib\zako-ctl.py'
    $ioctlReady = ($py -and (Test-Path $ctl))

    if ($DryRun) {
        if (-not $binding.BoundToCompute) { Info ('[DRY-RUN] 将写入 friendlyname=' + $compute + ' + SETGPU + RELOAD_DRIVER（串流未开始，安全）') }
        if (-not $binding.MonitorOnline) { Info '[DRY-RUN] 检测到无 Zako 虚拟屏，将 CREATEMONITOR 补建一块' }
    } else {
        if (-not $ioctlReady) {
            Warn '找不到 Python/zako-ctl.py：无法发 IOCTL，仅写入配置；驱动下次重启才读到绑卡'
        }

        # 4a) 绑卡：改配置 friendlyname + SETGPU IOCTL + RELOAD_DRIVER 让驱动真正重读。
        #     只改配置不 SETGPU 可能出现"配置写了但驱动没绑"——用户要求"真的绑到算卡"。
        $needReload = $false
        if (-not $binding.BoundToCompute) {
            Set-XmlValue -path $binding.Config -tag 'friendlyname' -value $compute | Out-Null
            if ($ioctlReady) {
                $null = & $py $ctl ('SETGPU "' + $compute + '"') 2>&1
                Info ('已发送 SETGPU "' + $compute + '"')
            }
            $needReload = $true
        }

        # 4b) 检测虚拟屏：没有就补建（串流前建好，用户再去平板点连接）。
        $mons = @(Get-VirtualMonitors | Where-Object { $_.Kind -eq 'Zako' -and $_.Status -eq 'OK' })
        if ($mons.Count -eq 0) {
            Info '未检测到 Zako 虚拟屏，准备补建一块（串流前，安全）'
            $needReload = $true
        } else {
            Ok ('Zako 虚拟屏已在线（' + $mons.Count + ' 块）：' + (($mons | ForEach-Object { $_.Name }) -join '、'))
        }

        # RELOAD_DRIVER 会清掉旧 monitor，所以必须先 reload 再 createmonitor（顺序不能反）。
        if ($needReload -and $ioctlReady) {
            $null = & $py $ctl 'RELOAD_DRIVER' 2>&1
            Info 'RELOAD_DRIVER 已完成'
        }
        if ($mons.Count -eq 0 -and $ioctlReady) {
            $out3 = & $py $ctl 'CREATEMONITOR' 2>&1
            $code3 = $LASTEXITCODE
            $text3 = ($out3 | Out-String).Trim()
            if ($code3 -eq 0 -and $text3 -match 'status=SUCCESS') {
                Ok 'Zako 虚拟屏补建成功（CREATEMONITOR）'
                Set-Content -Path $gp.ZakoFlag -Value 'zako' -Encoding ASCII -ErrorAction SilentlyContinue
            } else {
                Warn ('CREATEMONITOR 失败（退出码 ' + $code3 + '）：' + $text3)
                Warn '可能 Sunshine 独占模式会自己建屏；若平板连接后无画面请检查 Zako 驱动'
            }
        }

        # 4c) 复核：配置是否真的指向算卡 + 屏是否在线。
        $verify = Get-ZakoBindingVerified -TargetGpu $compute
        if ($verify.BoundToCompute) { Ok '绑卡校验通过：Zako friendlyname 已指向算卡' }
        else { Warn ('绑卡校验未通过：' + $verify.Reason) }
        $mons2 = @(Get-VirtualMonitors | Where-Object { $_.Kind -eq 'Zako' -and $_.Status -eq 'OK' })
        if ($mons2.Count -gt 0) { Ok ('出屏校验通过：' + $mons2.Count + ' 块 Zako 虚拟屏在线') }
        else { Info '出屏校验：当前无 Zako 屏——Sunshine 独占模式会在串流开始时自建，属正常' }
    }
}

# ---------- 5) 置位串流模式标志 + 启动达芬奇 ----------
Step 5 6 '置位串流模式保护 + 启动达芬奇'
if ($DryRun) {
    Info '[DRY-RUN] 将置位 stream-mode.flag，然后启动达芬奇'
} else {
    Set-StreamMode
    Ok '串流模式保护已开启：此后所有守卫/清屏/按回车/点 X 一律不碰 Zako'
    $resolve = @(Find-ResolveExe) | Select-Object -First 1
    if (-not $resolve) {
        Err '没找到达芬奇 Resolve.exe，无法启动。请先安装达芬奇。'
        Set-StreamMode -Off
        if (-not $NoPause) { Pause-BeforeExit }
        return
    }
    Info ('启动：' + $resolve)
    try {
        Start-Process -FilePath $resolve -ErrorAction Stop
        Ok '达芬奇已启动'
    } catch {
        Err ('启动达芬奇失败：' + $_.Exception.Message)
        Set-StreamMode -Off
        if (-not $NoPause) { Pause-BeforeExit }
        return
    }
}

# ---------- 6) 引导平板连接 ----------
Step 6 6 '引导串流连接'
HR
Say '  下一步（在平板/手机上操作）：'
Say '    1) 打开 Moonlight，找到本机 Sunshine 并点击连接'
Say ('    2) Sunshine 会自动创建 Zako 虚拟屏（已绑 ' + $compute + '）并开始串流')
Say '    3) 串流画面里就是达芬奇——GL 已落在唯一的 NVIDIA 卡上，不会假 FULL'
HR
Warn '串流中请勿动 Zako：本模式已锁定保护，按回车/点 X/退出脚本都不会拆虚拟屏。'
Warn '要恢复正常清理逻辑，运行：headless-stream.ps1 -ExitMode（或菜单 12 里的退出串流模式）'
HR

if (-not $NoPause) { Pause-BeforeExit }
