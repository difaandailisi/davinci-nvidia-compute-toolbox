# preflight.ps1 - 启动前只读体检（检测设备 + LCD/ICD 指向 + GL 落点 + Resolve 进程）
#
# 2026-12-11 新增。由各启动项（quick/auto/launch/headless-stream）开头调用，
# 让用户在启动前看到"当前设备拓扑 / ICD 指向 / GL 落点 / 达芬奇是否已开"。
#
# 铁律：
#   1. 只读——不写注册表、不改屏、不碰 VDD、不启动达芬奇。
#   2. 快——GlProbe 设短超时（默认 6 秒）；拓扑复用 common.ps1 现成函数。
#   3. 不阻断——任何检测失败只 Warn，绝不 throw / 绝不 return 非零，
#      调用方启动流程照常走（老启动项靠虚拟屏切屏落算卡，与 ICD 是两条路线）。
#
# 依赖：先点源 lib\common.ps1（提供 Say/Info/Ok/Warn/Err、Test-TargetTopology 等）。
# 用法：Show-Preflight [-ProbeExe "路径"] [-GlTimeoutMs 6000]

function Get-IcdSnapshot {
    # 读所有显示适配器槽的 OpenGLVendorName，判断亮机卡槽位是否已指向计算卡 ICD。
    # 只读，不改。返回数组：{ Slot, DriverDesc, VendorName, PointsToNvidia }
    $rows = @()
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    try {
        Get-ChildItem $base -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^000\d$' } |
            ForEach-Object {
                $k = $_
                $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
                if ($p -and $p.DriverDesc) {
                    $v = $p.OpenGLVendorName
                    $vendor = if ($v -is [array]) { ($v -join ' | ') } else { [string]$v }
                    $rows += [pscustomobject]@{
                        Slot           = $k.PSChildName
                        DriverDesc     = $p.DriverDesc
                        VendorName     = $vendor
                        PointsToNvidia = ($vendor -match 'nvoglv64')
                    }
                }
            }
    } catch { }
    return $rows
}

function Find-GlProbeFast {
    param([string]$Explicit)
    $cands = @()
    if ($Explicit) { $cands += $Explicit }
    $cands += (Join-Path $PSScriptRoot 'GlProbe.exe')
    $cands += (Join-Path (Split-Path -Parent $PSScriptRoot) '_内部工具\GlProbe.exe')
    # 自包含：只用显式路径 + 本目录自带的 GlProbe.exe（随工具箱分享）
    foreach ($c in $cands) {
        if ($c -and (Test-Path $c)) { return (Resolve-Path $c).Path }
    }
    return $null
}

function Show-Preflight {
    param(
        [string]$ProbeExe = '',
        [int]$GlTimeoutMs = 6000,
        [switch]$SkipGlProbe   # 老脚本版 launch 在"切仅屏前"调用时跳过——那时物理屏离线，探测无意义且误导
    )

    HR
    Say '启动前只读体检（不改动任何东西）'
    HR

    # 1) 设备拓扑（亮机卡 / 算卡 / 虚拟卡）
    try {
        $topo = Test-TargetTopology
        if ($topo.Ready) {
            Ok ('设备拓扑：显示卡=' + ($topo.DisplayGpus -join ',') + ' ｜ 算卡=' + ($topo.ComputeGpus -join ','))
        } else {
            Warn '设备拓扑：不满足「亮机卡 + NVIDIA 算卡」双显卡结构（下面启动项可能无效）'
            foreach ($r in $topo.Reasons) { Info ('  · ' + $r) }
        }
    } catch {
        Warn ('设备拓扑检测跳过：' + $_.Exception.Message)
    }

    # 2026-12-11：LCD/ICD 指向 + GL 落点两段体检已按用户要求隐藏（界面不显示、不暴露入口）。
    # 注意：launch.ps1 内的 Prepare-LcdIcd / Register-LcdIcd 静默注册仍照常执行，不受这里影响。

    # 4) 达芬奇是否已在运行
    try {
        $resolve = @(Get-Process -Name 'Resolve' -ErrorAction SilentlyContinue)
        if ($resolve.Count -gt 0) {
            Warn ('达芬奇已在运行（' + $resolve.Count + ' 个 Resolve 进程）：重复启动/切屏可能干扰已有会话')
        } else {
            Ok '达芬奇未运行'
        }
    } catch {
        Warn ('Resolve 进程检测跳过：' + $_.Exception.Message)
    }

    HR
}
