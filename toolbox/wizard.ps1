# wizard.ps1 - 向导式全自动：逐步确认，每步讲清"在做什么→结果→下一步"
# 不闷头一条龙；用户在每个关键节点确认。适合第一次用的人。

. (Join-Path $PSScriptRoot 'lib\common.ps1')
. (Join-Path $PSScriptRoot 'detect.ps1')   # Invoke-Detect 定义在这里，dot-source 时 detect 不会自动打印/暂停

function Invoke-Wizard {
    HR
    Say '欢迎使用"达芬奇算力卡"配置向导'
    Info '我会一步一步带你做完，每步都告诉你为什么、要做什么。'
    Info '任何一步你都可以选"不"退出，不会破坏现有设置。'
    HR

    if (-not (Confirm '开始检测这台电脑？')) { return }

    # 步骤0：硬件前提（不满足就没必要往下走）
    Step 0 6 '先确认硬件前提：必须是双显卡结构'
    $topo = Show-TopologyWarning
    if (-not $topo.Ready) {
        Err '这台机器不是本方案适用的硬件结构，向导在此停止。'
        Info '适用结构：一张带物理接口的显卡（AMD/Intel/NVIDIA）出屏 + 一张无物理接口的 NVIDIA 算卡跑 CUDA/GL。'
        Info '单显卡、两张卡都接显示器、或算卡不是 NVIDIA，都不能用这套方法。'
        Pause-BeforeExit
        return
    }
    if (-not (Confirm '硬件结构符合，继续？')) { return }

    # 步骤1：检测
    Step 1 6 '检测系统（只读）'
    $r = Invoke-Detect -Quiet

    $compute = @($r.ComputeGpu | Where-Object { $_.IsCompute })
    if ($compute.Count -eq 0) {
        Err '没检测到"无物理显示接口的算力卡"（如 Tesla V100）。'
        Info '这套方案的硬件前提是：一张纯算力卡 + 一张带接口的显示卡。'
        Info '这台机器不满足，向导在此停止。'
        Pause-BeforeExit
        return
    }
    $gpuName = $compute[0].Name
    Ok ('算力卡：' + $gpuName)

    if ($r.Resolve.Count -eq 0) {
        Warn '没找到达芬奇。可以继续配置虚拟屏，但无法做播放验证。'
    } else {
        Ok ('达芬奇：' + ($r.Resolve -join ' | '))
    }
    if (-not (Confirm '检测结果如上，继续？')) { return }

    # 步骤2+3：自动配屏（选真正出屏且已绑算卡的那块，自动绑卡/启用/禁用冲突屏）
    # 用户明确要求：不要让用户回答 Y/N、不要手选 A/B，脚本自己看哪块屏真的在工作。
    Step 2 6 '自动配置虚拟屏（选屏 + 绑卡 + 关掉冲突屏）'
    Say '  我会看哪块驱动真的出了屏、有没有绑到算卡，然后自己选好并配好。'
    if (-not (Test-IsAdmin)) { Err '自动配屏需要管理员权限。请退出后用管理员重开工具箱。'; Pause-BeforeExit; return }
    $preview = Ensure-VddReady -DryRun
    foreach ($a in $preview.Actions) { Info ('  ' + $a) }
    if (-not $preview.Ok) {
        Err '自动配屏失败：' + ($preview.Actions -join '；')
        Info '请先用菜单 6 安装虚拟显示驱动，或菜单 5 手动绑卡。'
        Pause-BeforeExit
        return
    }
    if (-not (Confirm '按上面的方案自动配置？')) { return }
    $prep = Ensure-VddReady
    foreach ($a in $prep.Actions) { Info ('  ' + $a) }
    if (-not $prep.Ok) {
        Err '配屏未成功：' + ($prep.Actions -join '；')
        Pause-BeforeExit
        return
    }
    Ok ('已配好：只用 ' + $prep.Target + '，已绑算卡 ' + $prep.Compute)
    $route = if ($prep.Target -eq 'Zako') { 'ZAKO' } else { 'MTT' }

    # 步骤4：分辨率
    Step 3 6 '虚拟屏分辨率（跟物理屏一致，避免界面过大/过小）'
    $pr = $r.PhysRes
    if ($pr) {
        $want = ($pr.Width.ToString() + 'x' + $pr.Height.ToString())
        Ok ('物理屏是 ' + $want + '，虚拟屏默认用同样分辨率')
        $custom = Read-Host ('  用别的分辨率？输入 宽x高，或直接回车用 ' + $want)
        if ($custom -match '^\d+x\d+$') { $want = $custom }
    } else {
        $want = Read-Host '  读不到物理屏分辨率，请输入虚拟屏分辨率（如 1920x1080）'
    }
    $parts = $want -split 'x'
    if ($parts.Count -eq 2) { Ok ('虚拟屏目标分辨率：' + $want) } else { Warn '分辨率格式无法识别，将沿用配置文件里的默认分辨率' }

    # 步骤5：确认分辨率（绑卡已在步骤2自动完成，这里不重复绑卡）
    # 说明：虚拟屏的实际分辨率由各自 vdd_settings.xml 的 <resolutions> 列表决定，
    # MTT 驱动会自动挑选匹配物理屏的一档；要精确指定某一档，到菜单 5（Zako）或改配置文件。
    # 这里不再假装"写入分辨率"——之前的 $parts 计算完从没用过，属于无效提示，已改正。
    Step 4 6 '确认虚拟屏分辨率'
    if ($route -eq 'ZAKO' -and $r.Python) {
        Info ('Zako 目标分辨率：' + $want + '（要精确写入请到菜单 5「设置分辨率」）')
    } else {
        Info ('MTT 虚拟屏会自动匹配物理屏分辨率（当前 ' + $want + '）；要改分辨率档位请编辑 vdd_settings.xml')
    }
    if (-not (Confirm '分辨率无需再改，继续？')) { return }

    # 步骤6：启动达芬奇 —— 完整走流程，等达芬奇项目管理器真正加载才切回
    Step 5 6 '启动达芬奇（完整时序：切屏→启动→等项目管理器加载→恢复）'
    Say '接下来会：切到虚拟屏（物理屏会黑约 1~2 分钟）→ 启动达芬奇 → 等 GL 落算力卡 + 主界面加载完成 → 才恢复物理屏。'
    Say '按你的要求不再抢时间：宁可黑屏久一点，也要等达芬奇彻底打开再切回。'
    Say '黑屏前有倒计时和语音提示；黑屏中 ScrollLock 灯会慢闪表示脚本仍在工作。'
    Say '如果真卡死：按 Ctrl+Shift+Alt+Q → 立刻杀达芬奇并恢复物理屏（未保存工程会丢失）。'
    if (-not (Confirm '现在启动？请确认已保存其它工作')) { return }

    $launch = Join-Path (Get-ToolboxRoot) 'launch.ps1'
    & $launch -NoSound:$false

    HR
    Say '向导执行完毕。最后一步必须你亲自确认：'
    Say '  进项目管理器 → 点开项目 → 点播放 → 不弹 FULL 且画面在动 = 成功'
    Pause-BeforeExit
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-Wizard
}
