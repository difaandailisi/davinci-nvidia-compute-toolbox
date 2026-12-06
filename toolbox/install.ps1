# install.ps1 - 安装引导：默认给官方来源+命令（用户自己确认），高级项才一键安装
# 只引导安装 VDD，不引导装 Sunshine。

. (Join-Path $PSScriptRoot 'lib\common.ps1')

function Invoke-InstallGuide {
    $topo = Show-TopologyWarning
    if (-not $topo.Ready) {
        Warn '硬件前提不满足时，装了 VDD 也修不了假 FULL。请先确认双显卡结构。'
        if (-not (Confirm '仍要继续看安装引导？')) { return }
    }
    HR
    Say '安装虚拟显示驱动（MTT VDD）引导'
    Info '这套方案需要一块虚拟显示屏让达芬奇把 OpenGL 建在算力卡上。'
    Info 'MTT VDD 是开源免费的虚拟显示驱动，官方来源如下。'
    HR
    Say '  方式一：winget 一行安装（推荐，最简单）'
    Say '    winget install VirtualDrivers.Virtual-Display-Driver'
    Say '  方式二：官网 GitHub 手动下载安装'
    Say '    https://github.com/itsmikethetech/Virtual-Display-Driver'
    Say '  方式三：图形界面安装器 Virtual Driver Control'
    Say '    https://github.com/itsmikethetech/Virtual-Display-Driver/releases'
    HR
    # 名称对照：设备管理器"添加硬件"向导里显示的是厂商名，不是 MTT/Zako，用户容易认不出来
    Say '名称对照（设备管理器 / 添加硬件向导里看到的，就是这些）：'
    Say '  厂商 MikeTheTech  →  型号 Virtual Display Driver  = 本工具箱说的 MTT VDD（达芬奇用）'
    Say '  厂商 ZakoTech     →  型号 Virtual Display Driver  = 本工具箱说的 Zako（Sunshine 串流用）'
    Say '  厂商 Honor / Microsoft 的 Virtual Display Driver = 其它软件装的，本方案不用管'
    Info '向导里认准厂商名即可：给达芬奇装就选 MikeTheTech 那一个。'
    HR
    Warn '重要：安装后不要禁用这个虚拟显示驱动本身。'
    Info '本机曾因禁用 VDD 驱动导致系统卡死。开关虚拟屏请用菜单里的"启用/禁用"，不要去设备管理器禁用驱动。'
    HR

    while ($true) {
        Say '  1. 复制 winget 安装命令到剪贴板（你自己粘贴执行）'
        Say '  2. 一键安装（自动执行 winget，需联网+管理员）'
        Say '  3. 打开 GitHub 官网页面'
        Say '  4. 本地安装（用工具箱自带原厂驱动，无需联网，需管理员）'
        Say '  5. 重建 Zako 设备节点（Sunshine 自带那个；修"显示器未创建"/找不到控制接口）'
        Say '  0. 返回上级'
        $c = Read-Host '  请选择'
        switch ($c) {
            '1' {
                try {
                    Set-Clipboard 'winget install VirtualDrivers.Virtual-Display-Driver'
                    Ok '命令已复制到剪贴板，去 PowerShell 里粘贴回车即可'
                } catch { Warn '复制失败，请手动敲：winget install VirtualDrivers.Virtual-Display-Driver' }
            }
            '2' {
                if (-not (Test-IsAdmin)) { Warn '一键安装需要管理员权限，请用管理员重开工具箱'; Pause-BeforeExit; continue }
                if (Confirm '确认联网并执行 winget 一键安装？') {
                    # 不能一律报"已执行"：winget 找不到包/没网/安装失败时也会正常返回，必须看退出码。
                    $code = Invoke-Safe 'winget 安装' {
                        # winget 会打印多行进度/提示。必须用 Out-Host 直接打到屏幕，
                        # 否则这些行会和退出码一起被 Invoke-Safe 收集成数组，后面 [int] 转换会崩。
                        winget install VirtualDrivers.Virtual-Display-Driver --accept-source-agreements --accept-package-agreements | Out-Host
                        return $LASTEXITCODE
                    }
                    if ($null -eq $code) {
                        Warn 'winget 未能执行（上面有具体错误）。可改用方式三手动安装。'
                    } elseif ($code -eq 0) {
                        Ok 'winget 安装成功（退出码 0）。请用选项 1 检测确认驱动已就位；不一定需要重启。'
                    } else {
                        $why = switch ([int]$code) {
                            1 { '没找到包或网络失败' }
                            2 { '命令参数无效' }
                            8 { '安装程序执行失败' }
                            default { '具体原因见上方 winget 原文报错' }
                        }
                        Warn ('winget 安装失败：退出码 ' + $code + '（' + $why + '）')
                        Warn '可改用方式三打开 GitHub 官网手动下载安装，或选 1 复制命令自己粘贴执行看完整报错。'
                    }
                }
            }
            '3' {
                try { Start-Process 'https://github.com/itsmikethetech/Virtual-Display-Driver'; Ok '已打开官网' }
                catch { Warn '打不开浏览器，请手动访问上面的地址' }
            }
            '4' {
                # 本地安装：复用 Sunshine 装 Zako 同款 nefconw 工具建 Root\MttVDD 设备节点。
                # 之前用自写 SetupAPI 建节点在本机报 0xE0000215，nefconw 稳定成功。
                if (-not (Test-IsAdmin)) { Warn '本地安装需要管理员权限，请用管理员重开工具箱'; Pause-BeforeExit; continue }
                if (Confirm '确认用工具箱自带的原厂驱动 + nefconw 安装 MTT VDD？') {
                    . (Join-Path $PSScriptRoot 'lib\mtt-install.ps1')
                    Invoke-MttInstall
                }
            }
            '5' {
                # 重建 Zako 设备节点：Zako 是 Sunshine 自带的驱动，装它必须走 Sunshine 的官方脚本。
                # 该脚本幂等、带回滚；设备节点缺失时重建，健康时自动跳过，不会打断正在串流的 Sunshine。
                . (Join-Path $PSScriptRoot 'zako-install.ps1')
                Invoke-ZakoRebuild
            }
            '0' { return }
            default { Warn '无效选择' }
        }
        Pause-BeforeExit
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-InstallGuide
}
