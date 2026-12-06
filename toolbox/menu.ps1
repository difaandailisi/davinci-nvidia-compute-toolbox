# menu.ps1 - 中文主菜单：只负责选项 + 调小脚本，不写业务逻辑
# 所有子功能在独立脚本里，改一个不影响其它。

. (Join-Path $PSScriptRoot 'lib\common.ps1')

$root = Get-ToolboxRoot

# PnP 查询在这台机器上很慢，横幅只在"首次/子脚本返回后"刷新一次，避免菜单一卡一卡
$script:BannerCache = @{ Time = $null; Topo = $null; Devs = @() }
function Refresh-BannerCache {
    $script:BannerCache.Topo = Test-TargetTopology
    $script:BannerCache.Devs = @(Get-VirtualDevices)
    $script:BannerCache.Time = Get-Date
}

function Show-Banner {
    HR
    Say '      达 芬 奇 算 力 卡 播 放 工 具 箱'
    Say '      —— 消除假 FULL 报错，让画面正常播放'
    HR
    Info '虚拟显示器驱动：MTT VDD 或 Sunshine 自带的 Zako 均可，但至少要有一个；缺失会导致假 FULL'
    if (Test-IsAdmin) { Ok '当前：管理员权限' } else { Warn '当前：普通权限（启用/禁用/安装会提示提权）' }

    if (-not $script:BannerCache.Time -or ((Get-Date) - $script:BannerCache.Time).TotalSeconds -gt 60) {
        Refresh-BannerCache
    }
    $topo = $script:BannerCache.Topo
    if ($topo.Ready) { Ok '硬件结构 OK：显示卡 + 无接口 NVIDIA 算卡（双显卡）' }
    else { Warn '硬件结构不符！本方案仅适用「带物理接口显卡 + 无物理接口 NVIDIA 算卡」双显卡结构' }

    $disabled = @($script:BannerCache.Devs | Where-Object { $_.Kind -in @('MTT', 'Zako') -and -not $_.Enabled })
    if ($disabled.Count -gt 0) {
        Warn ('虚拟屏已安装但被禁用（' + ($disabled.Kind -join '/') + '）—— 先按 4 启用，不用重装驱动')
    }
    if (Test-Path (Get-GuardPaths).ZakoFlag) {
        Warn 'Zako 当前被工具箱占用（绑算卡/出屏中）—— 启动 Sunshine 前请到菜单 5 选 6「交还 Sunshine」'
    }
    if (Test-StreamMode) {
        Warn '单卡无头串流模式进行中（stream-mode.flag）—— 所有守卫都不碰 Zako，退出请选 12 → 退出串流模式'
    }
    Say ''
    Say '  >>> 不想回答问题？选 9「全自动」：零输入，自动选屏、绑卡、启动 <<<'
}

function Run-Child {
    param([string]$script, [string[]]$args = @())
    $p = Join-Path $root $script
    if (Test-Path $p) {
        & $p @args
    } else {
        Err ('找不到脚本：' + $script)
    }
    # 子脚本可能改了设备状态，下一次画横幅时强制重新检测
    $script:BannerCache.Time = $null
}

function Invoke-Menu {
    while ($true) {
        Show-Banner
        Say '  1. 检测状态（这台机器能不能用？只读）'
        Say '  2. 一键向导（推荐：逐步确认，新手用这个）'
        Say '  3. 启动达芬奇（已配好，直接一键）'
        Say '  4. 虚拟屏 启用 / 禁用'
        Say '  5. Zako 控制（绑卡 / 出屏 / 解绑）'
        Say '  6. 安装引导（没装 MTT/Zako 虚拟屏驱动？看这里）'
        Say '  7. 预览黑屏提示效果（不碰屏幕和达芬奇）'
        $gpid = Get-EmergencyGuardPid
        if ($gpid) { Say ('  8. 紧急守卫：已运行（PID ' + $gpid + '）—— 按回车关闭') }
        else { Say '  8. 紧急守卫：未运行 —— 按回车开启 Ctrl+Shift+Alt+Q' }
        Say '  9. 全自动启动（零输入 · 推荐）：自动选屏+绑卡+启动，不用回答 Y/N'
        Say ' 10. 省心模式（测试）：全自动启动，成功后守卫全退+清空虚拟屏+自动退出（零输入）'
        Say ' 11. 检测 Sunshine 怎么装 Zako（只读）：看懂差异，诊断"显示器未创建"'
        if (Test-StreamMode) { Say ' 12. 单卡无头串流模式：已进入（选此项退出串流模式并恢复 Zako 清理）' }
        else { Say ' 12. 单卡无头串流模式（新）：无物理屏机器，绑卡+启达芬奇+平板串流' }
        Say ' 13. 检查更新（只读）：对比 GitHub 仓库最新版本'
        Say ' 14. 一键清残留（需管理员）：卡死/重启后虚拟屏被占用时选这个'
        Say '  0. 退出'
        HR
        $c = Read-Host '  请输入选项'
        switch ($c) {
            '1' { Run-Child 'detect.ps1' }
            '2' { Run-Child 'wizard.ps1' }
            '3' { Run-Child 'launch.ps1' }
            '4' { Run-Child 'control.ps1' }
            '5' { Run-Child 'zako.ps1' }
            '6' { Run-Child 'install.ps1' }
            '7' { Run-Child 'launch.ps1' @('-Preview', '-NoSound') }
            '8' {
                if (Get-EmergencyGuardPid) { Stop-EmergencyGuard }
                else { Start-EmergencyGuard -Persist }
                Pause-BeforeExit
            }
            '9' { Run-Child 'auto.ps1' }
            '10' { Run-Child 'quick.ps1' }
            '11' { Run-Child 'inspect-sunshine-zako.ps1' }
            '12' {
                if (Test-StreamMode) { Run-Child 'headless-stream.ps1' @('-ExitMode') }
                else { Run-Child 'headless-stream.ps1' }
            }
            '13' { Run-Child 'update.ps1' }
            '14' { Run-Child 'reset-stuck.ps1' }
            '0' { return }
            default { Warn '无效选项，请重新输入' }
        }
    }
}

Invoke-Menu
