# detect.ps1 - 检测状态：这台机器具备什么条件？当前能不能用？
# 只读，不改动系统。既可单独运行，也被菜单和向导调用。

. (Join-Path $PSScriptRoot 'lib\common.ps1')

function Invoke-Detect {
    param([switch]$Quiet)   # Quiet: 只返回对象不打印，供向导内部调用

    $report = [pscustomobject]@{
        Resolve      = @()
        ComputeGpu   = @()
        PhysRes      = $null
        VirtualDevs  = @()
        VirtualMons  = @()
        ZakoConfig   = $null
        MttConfig    = $null
        Python       = $null
        IsAdmin      = (Test-IsAdmin)
        Topology     = $null
        Verdict      = ''
        InstallCombo = ''   # NONE / MTT-ONLY / ZAKO-ONLY / BOTH：四种安装组合
    }

    if (-not $Quiet) { HR; Say '开始检测这台电脑（只读，不会改动任何东西）'; HR }

    # 0) 硬件前提（最重要）
    $report.Topology = Test-TargetTopology
    if (-not $Quiet) { Show-TopologyWarning }

    # 1) Resolve
    $report.Resolve = @(Find-ResolveExe)
    if (-not $Quiet) {
        if ($report.Resolve.Count -gt 0) {
            Ok ('找到达芬奇：' + ($report.Resolve -join '  |  '))
        } else {
            Warn '没找到达芬奇 Resolve.exe（不影响虚拟屏检测，但不能启动播放验证）'
        }
    }

    # 2) 算卡
    $report.ComputeGpu = @(Get-ComputeGpu)
    if (-not $Quiet) {
        $compute = $report.ComputeGpu | Where-Object { $_.IsCompute }
        $display = $report.ComputeGpu | Where-Object { -not $_.IsCompute }
        if ($compute) {
            foreach ($g in $compute) { Ok ('算力卡（无物理屏）：' + $g.Name) }
        } else {
            Warn '没找到"无物理显示接口的 NVIDIA 卡"。本方案需要一张纯算卡（如 Tesla/无接口 Quadro）'
        }
        foreach ($g in $display) { Info ('显示卡（挂物理屏）：' + $g.Name) }
    }

    # 3) 物理屏分辨率
    $report.PhysRes = Get-PhysicalResolution
    if (-not $Quiet) {
        if ($report.PhysRes) {
            Ok ('物理屏分辨率：' + $report.PhysRes.Width + 'x' + $report.PhysRes.Height + ' @' + $report.PhysRes.Refresh + 'Hz  (' + $report.PhysRes.Adapter + ')')
        } else {
            Warn '读不到物理屏分辨率，创建虚拟屏时需手动指定'
        }
    }

    # 4) 虚拟设备 + 监视器
    $report.VirtualDevs = @(Get-VirtualDevices)
    $report.VirtualMons = @(Get-VirtualMonitors)
    if (-not $Quiet) {
        $installed = @($report.VirtualDevs | Where-Object { $_.Kind -in @('MTT', 'Zako') })
        if ($installed.Count -eq 0) {
            Warn '没检测到虚拟显示驱动（MTT VDD / Zako）设备'
        } else {
            Ok ('虚拟显示驱动已安装：' + (($installed | ForEach-Object { $_.Kind + '/' + $_.Name }) -join ' | '))
            foreach ($d in $report.VirtualDevs) {
                $ver = if ($d.DriverVersion) { $d.DriverVersion } else { '未知' }
                if ($d.Problem -eq 22 -or -not $d.Enabled) {
                    Warn ('虚拟设备已禁用（驱动已安装，不是没装）：' + $d.Kind + ' / ' + $d.Name + '  版本 ' + $ver + '  (Problem=' + $d.Problem + ')')
                } else {
                    Ok ('虚拟设备正常：' + $d.Kind + ' / ' + $d.Name + '  版本 ' + $ver + '  (' + $d.InstanceId + ')')
                }
            }
            foreach ($m in $report.VirtualMons) {
                if ($m.Status -eq 'OK') { Ok ('虚拟屏已出屏：' + $m.Kind + ' / ' + $m.Name) }
                else { Info ('虚拟屏未激活：' + $m.Kind + ' / ' + $m.Name + '  (' + $m.Status + ')') }
            }
        }
    }

    # 5) 配置文件 / Python
    $report.ZakoConfig = Find-ZakoConfig
    $report.MttConfig  = Find-MttConfig
    $report.Python     = Find-PythonExe
    if (-not $Quiet) {
        if ($report.ZakoConfig) { Ok ('Zako 配置：' + $report.ZakoConfig) } else { Info '未找到 Zako 配置（Sunshine 可能没装）' }
        if ($report.MttConfig)  { Ok ('MTT 配置：'  + $report.MttConfig)  } else { Info '未找到 MTT VDD 配置' }
        if ($report.Python)     { Ok ('Python：' + $report.Python + '  (Zako 控制需要)') } else { Warn '没找到 Python，Zako 绑卡/出屏功能不可用（MTT 不受影响）' }
        if (-not $report.IsAdmin) { Warn '当前非管理员，启用/禁用设备等操作会失败，请用管理员运行' }
    }

    # 6) 总判定
    $hasCompute = [bool]($report.ComputeGpu | Where-Object { $_.IsCompute })
    # 关键：区分"装了但禁用"和"根本没装"。Enabled 只能用来判可用性，不能用来判安装。
    $installedMtt  = [bool]($report.VirtualDevs | Where-Object { $_.Kind -eq 'MTT' })
    $installedZako = [bool]($report.VirtualDevs | Where-Object { $_.Kind -eq 'Zako' })
    $enabledMtt    = [bool]($report.VirtualDevs | Where-Object { $_.Kind -eq 'MTT'  -and $_.Enabled })
    $enabledZako   = [bool]($report.VirtualDevs | Where-Object { $_.Kind -eq 'Zako' -and $_.Enabled })

    # 四种安装组合（装没装，与启没启用无关）。用户策略：达芬奇走 MTT、Zako 留 Sunshine，
    # 看哪块真出屏就用哪块；两块都启用会冲突，启动流程自动只留一块。
    if     ($installedMtt -and $installedZako) { $report.InstallCombo = 'BOTH' }
    elseif ($installedMtt)                     { $report.InstallCombo = 'MTT-ONLY' }
    elseif ($installedZako)                    { $report.InstallCombo = 'ZAKO-ONLY' }
    else                                       { $report.InstallCombo = 'NONE' }
    $bothEnabled = ($enabledMtt -and $enabledZako)

    if (-not $report.Topology.Ready) {
        $report.Verdict = 'TOPOLOGY-NOT-SUPPORTED'
    } elseif (-not $hasCompute) {
        $report.Verdict = 'NO-COMPUTE-GPU'
    } elseif ($report.InstallCombo -eq 'NONE') {
        $report.Verdict = 'NO-VDD'          # 真的没安装（MTT/Zako 都没有）
    } elseif (-not ($enabledMtt -or $enabledZako)) {
        $report.Verdict = 'NEED-ENABLE'     # 装了但被禁用
    } elseif ($report.InstallCombo -eq 'ZAKO-ONLY') {
        # 只有 Zako、没装 MTT：按用户策略，Zako 是 Sunshine 的，达芬奇应走 MTT。
        # 这里给可用判定（有 Python 时）但明确提醒建议补装 MTT，而不是沉默推荐 Zako 路线。
        if ($enabledZako -and $report.Python) { $report.Verdict = 'READY-ZAKO' }
        else                                  { $report.Verdict = 'NEED-PYTHON' }
    } elseif ($report.InstallCombo -eq 'BOTH') {
        # 两块都装：都能用时按 MTT 优先（达芬奇路线），并标记"都启用会冲突"。
        if ($bothEnabled)                     { $report.Verdict = 'BOTH-ENABLED' }
        elseif ($enabledMtt)                  { $report.Verdict = 'READY-MTT' }
        elseif ($enabledZako -and $report.Python) { $report.Verdict = 'READY-ZAKO' }
        else                                  { $report.Verdict = 'NEED-PYTHON' }
    } elseif ($enabledMtt) {
        $report.Verdict = 'READY-MTT'       # MTT-ONLY 且已启用
    } elseif ($enabledZako -and $report.Python) {
        $report.Verdict = 'READY-ZAKO'
    } else {
        $report.Verdict = 'NEED-PYTHON'     # Zako 已启用但没 Python
    }

    if (-not $Quiet) {
        HR
        $comboMap = @{
            'NONE'      = 'MTT 和 Zako 都没装'
            'MTT-ONLY'  = '只装了 MTT VDD（达芬奇方案的推荐配置）'
            'ZAKO-ONLY' = '只装了 Zako，没装 MTT VDD'
            'BOTH'      = 'MTT 和 Zako 都装了'
        }
        Say ('安装组合：' + $comboMap[$report.InstallCombo])
        $vmap = @{
            'TOPOLOGY-NOT-SUPPORTED' = '不适用：不是「带接口显示卡 + 无接口 NVIDIA 算卡」双显卡结构'
            'READY-MTT'      = '可以工作：只用 MTT VDD 走达芬奇，可直接启动（选项 9 全自动）'
            'READY-ZAKO'     = '能工作但非推荐：没装 MTT，只有 Zako。Zako 绑算卡会占用 Sunshine 的编码卡 —— 建议到菜单 6 装 MTT 给达芬奇用，Zako 留给 Sunshine'
            'NEED-ENABLE'    = '虚拟显示驱动已安装但被禁用 —— 请到菜单 4「虚拟屏 启用/禁用」启用，不用重装'
            'NEED-PYTHON'    = 'Zako 已启用但没找到 Python，Zako 路线不可用；建议改走 MTT（菜单 6 安装）'
            'NO-COMPUTE-GPU' = '缺少无接口的算力卡，本方案不适用这台机器'
            'NO-VDD'         = '确实没装虚拟显示驱动 —— 到菜单 6 装 MTT VDD 即可（不用为达芬奇装 Zako，Zako 是 Sunshine 串流用的）'
            'BOTH-ENABLED'   = 'MTT 和 Zako 都装了且都启用 —— 两块同时在线会抢屏！启动流程（选项 9）会自动只留一块：优先已出屏且已绑算卡的那块，不用手动处理'
        }
        Say ('结论：' + $vmap[$report.Verdict])
        HR
    }
    return $report
}

# 作为脚本直接运行时打印报告
if ($MyInvocation.InvocationName -ne '.') {
    Invoke-Detect
    Pause-BeforeExit
}
