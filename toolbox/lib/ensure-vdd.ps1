# ensure-vdd.ps1 - 启动达芬奇前确保至少有一块可用的虚拟显示驱动
# 原则（用户明确）：有 Zako 就选 Zako，没有就装我们的 MTT VDD；全自动、零输入。
# 只做"确保驱动设备存在并出屏"，绑卡/选屏仍交给 Ensure-VddReady 统一处理。
# 严格不碰 GameViewer 等第三方虚拟显示驱动。

. (Join-Path $PSScriptRoot 'common.ps1')

function Get-VddPresence {
    # 只读快查：设备节点层面有没有 MTT / Zako（WMI，避免 Get-PnpDevice 卡顿）
    $devices = @(Get-VirtualDevices)
    # 只认真正启用的设备（ConfigManagerErrorCode=0 且 Status=OK）；装了但禁用不算"就位"
    $zako = @($devices | Where-Object { $_.Kind -eq 'Zako' -and $_.Enabled })
    $mtt  = @($devices | Where-Object { $_.Kind -eq 'MTT' -and $_.Enabled })
    return [pscustomobject]@{
        Zako    = ($zako.Count -gt 0)
        Mtt     = ($mtt.Count -gt 0)
        Devices = $devices
    }
}

function Ensure-VddPresent {
    param([switch]$Auto)   # Auto=全自动（零输入），缺驱动时自动装；否则只报告
    $p = Get-VddPresence
    if ($p.Zako) {
        Ok '虚拟显示驱动已就位：Zako（Sunshine 自带）—— 将优先使用它。'
        return [pscustomobject]@{ Ok=$true; Target='Zako'; Installed=$false; Actions=@('已有 Zako 设备节点，直接使用') }
    }
    if ($p.Mtt) {
        Ok '虚拟显示驱动已就位：MTT VDD —— 将使用它。'
        return [pscustomobject]@{ Ok=$true; Target='MTT'; Installed=$false; Actions=@('已有 MTT VDD 设备节点，直接使用') }
    }

    # 一个都没有：全自动模式自动装 MTT；手动模式问一句
    Warn '没有检测到 MTT / Zako 虚拟显示驱动 —— 这是"假 FULL"的根源，必须先装。'
    if (-not $Auto) {
        return [pscustomobject]@{ Ok=$false; Target=''; Installed=$false; Actions=@('没有虚拟显示驱动；请走菜单 6 安装 MTT VDD') }
    }
    Info '全自动模式：自动安装工具箱自带的 MTT VDD（nefconw，无需 Sunshine、无需联网）...'
    if (-not (Test-IsAdmin)) {
        return [pscustomobject]@{ Ok=$false; Target=''; Installed=$false; Actions=@('自动安装需要管理员权限；请用工具箱 BAT 打开（会自动提权）') }
    }
    . (Join-Path $PSScriptRoot 'mtt-install.ps1')
    Invoke-MttInstall | Out-Host

    $after = Get-VddPresence
    if ($after.Mtt -or $after.Zako) {
        Ok ('MTT VDD 自动安装完成，已检测到设备节点。')
        return [pscustomobject]@{ Ok=$true; Target='MTT'; Installed=$true; Actions=@('已自动安装 MTT VDD') }
    }
    return [pscustomobject]@{ Ok=$false; Target=''; Installed=$true; Actions=@('自动安装后仍未检测到虚拟显示驱动；见上方安装原文') }
}

if ($MyInvocation.InvocationName -ne '.') {
    $r = Ensure-VddPresent -Auto
    Pause-BeforeExit
}
