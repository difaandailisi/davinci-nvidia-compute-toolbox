# zako-install.ps1 - 重建 Zako 虚拟显示驱动设备节点（复用 Sunshine 官方安装脚本）
# 背景：Zako 是 Sunshine 自带的 UMDF 虚拟显示驱动。设备节点被删/禁用后，
#       zako-ctl.py 的 SETGPU/CREATEMONITOR 会报"找不到控制接口"，Sunshine UI 显示"显示器未创建"。
#       Sunshine 的 install-vdd.bat 已把完整流程（证书 / 注册驱动包 / nefconw 建 Root\ZakoVDD
#       节点 / 绑驱动 / 版本对账 / 失败回滚）封装好，且幂等：设备健康时跳过重装，不会打断串流。
#       这里直接复用它，而不是用 SetupAPI 重造轮子。
# 不写死盘符：Sunshine 根目录动态定位（VDDPATH 反推 → 注册表卸载项 → Program Files）。

. (Join-Path $PSScriptRoot 'lib\common.ps1')

$script:ZakoIfGuid = '{DA9F8C2B-7E4F-49A1-9D4E-6F2B0E1A0C4D}'
$script:RegVdd = 'HKLM:\SOFTWARE\ZakoTech\ZakoDisplayAdapter'
$script:EnumDisplay = 'HKLM:\SYSTEM\CurrentControlSet\Enum\ROOT\DISPLAY'
$script:DevClasses = "HKLM:\SYSTEM\CurrentControlSet\Control\DeviceClasses\$script:ZakoIfGuid"

function Find-SunshineRoot {
    $candidates = @()
    # 1) 从 VDDPATH 反推（装了 Zako 就一定有，最准）
    try {
        $vp = (Get-ItemProperty -Path $script:RegVdd -Name VDDPATH -ErrorAction Stop).VDDPATH
        if ($vp) {
            $cfg = [IO.Path]::GetFullPath($vp)
            $parent = Split-Path -Path $cfg -Parent
            if ($parent) { $candidates += $parent }
        }
    } catch { }
    # 2) 注册表卸载项（DisplayName 含 Sunshine）
    foreach ($hive in @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        try {
            Get-ItemProperty -Path $hive -ErrorAction SilentlyContinue |
                Where-Object { $_.DisplayName -match 'Sunshine' -and $_.InstallLocation } |
                ForEach-Object {
                    try { $candidates += [IO.Path]::GetFullPath($_.InstallLocation) } catch { }
                }
        } catch { }
    }
    # 3) Program Files 拼接兜底
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if ($pf) { $candidates += (Join-Path $pf 'Sunshine') }
    }
    foreach ($c in ($candidates | Select-Object -Unique)) {
        if (-not $c) { continue }
        $bat = Join-Path $c 'scripts\install-vdd.bat'
        if (Test-Path -LiteralPath $bat) {
            return [pscustomobject]@{ Root = $c; Bat = $bat }
        }
    }
    return $null
}

function Get-ZakoNodeState {
    # 轻量状态：设备节点 / 控制接口 / VDDPATH，纯注册表只读，快
    $node = $null
    try {
        Get-ChildItem -LiteralPath $script:EnumDisplay -ErrorAction Stop | ForEach-Object {
            $hw = (Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue).HardwareID
            if (@($hw | Where-Object { $_ -match 'ZakoVDD' }).Count -gt 0) {
                $node = 'ROOT\DISPLAY\' + $_.PSChildName
            }
        }
    } catch { }
    $ifCount = 0
    try { $ifCount = @(Get-ChildItem -LiteralPath $script:DevClasses -ErrorAction SilentlyContinue).Count } catch { }
    $vddPath = ''
    try { $vddPath = (Get-ItemProperty -Path $script:RegVdd -Name VDDPATH -ErrorAction SilentlyContinue).VDDPATH } catch { }
    return [pscustomobject]@{
        Node      = $node
        Interface = $ifCount
        VddPath   = $vddPath
        Healthy   = [bool]($node -and $ifCount -gt 0)
    }
}

function Show-ZakoState([string]$tag, $state) {
    Say ("  [$tag] Zako 设备节点：" + $(if ($state.Node) { $state.Node } else { '无' }))
    Say ("  [$tag] 控制接口实例数：" + $state.Interface)
    if ($state.VddPath) { Say ("  [$tag] VDDPATH：" + $state.VddPath) }
}

function Invoke-ZakoRebuild {
    HR
    Say '重建 Zako 虚拟显示驱动设备节点'
    Info 'Zako 是 Sunshine 自带的虚拟显示驱动。设备节点被删/禁用后会"显示器未创建"，'
    Info '绑卡工具（菜单 5）会报"找不到控制接口"。这里用 Sunshine 官方脚本一键装回。'
    HR

    if (-not (Test-IsAdmin)) {
        Warn '重建设备节点需要管理员权限，请用管理员重开工具箱'
        return
    }

    $sun = Find-SunshineRoot
    if (-not $sun) {
        Warn '没找到 Sunshine 的安装目录（需要它的 install-vdd.bat 和驱动包）。'
        Info 'Zako 是 Sunshine 自带的组件，请先安装 Sunshine；或者改用 MTT VDD（菜单 6 其它项装）。'
        return
    }
    Ok ('已定位 Sunshine：' + $sun.Root)

    $before = Get-ZakoNodeState
    Show-ZakoState '装前' $before
    if ($before.Healthy) {
        Ok 'Zako 设备节点和控制接口都在线 —— 已经就位，无需重装。'
        Info '现在可以直接去菜单 5 绑卡出屏，或走选项 9 全自动启动。'
        Info '如果你是想修"显示器未创建"（只有设备、没有 monitor），那不是重装能解决的，'
        Info '去菜单 5 选「出屏/CREATEMONITOR」即可（建一个虚拟 monitor，不改设备节点）。'
        return
    }
    Warn '检测到设备节点或控制接口缺失 —— 开始重建。'
    Info 'Sunshine 脚本是幂等的：若它判断设备其实健康会自动跳过，不会打断正在进行的串流。'
    Say '正在执行 Sunshine 官方安装脚本（约 5~15 秒）...'

    # 直接调 Sunshine 自带 bat；| Out-Host 保证输出打屏、exit code 取得到
    # cmd /c 用一对引号包住路径，兼容带空格的安装目录
    $code = $null
    # 不强制改 OutputEncoding：Sunshine bat 里的 certutil 等输出是系统 ANSI（中文 GBK），
    # 设成 UTF8 反而乱码。保持控制台默认编码，原文是什么就显示什么。
    try {
        & cmd.exe /c ('"' + $sun.Bat + '"') 2>&1 | Out-Host
        $code = $LASTEXITCODE
    } catch {
        Err ('调用安装脚本出错：' + $_.Exception.Message)
    }

    $after = Get-ZakoNodeState
    Show-ZakoState '装后' $after

    if ($after.Healthy) {
        Ok '重建成功：Zako 设备节点和控制接口都在线。'
        Info '下一步：菜单 5 绑卡出屏，或选项 9 全自动启动。'
    } elseif ($code -eq 3010) {
        Warn '安装脚本报告需要重启（3010）。请重启电脑后再检测一次。'
    } else {
        Warn ('重建未完成（脚本退出码 ' + $(if ($null -eq $code) { '无' } else { $code }) + '）。')
        Info '上面 Sunshine 脚本的原文输出就是原因。常见：证书导入失败 / 驱动包签名问题 / 设备被占用。'
        Info '也可打开 Sunshine UI → 基础虚拟显示器 → 立即创建，观察它的报错。'
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ZakoRebuild
    Pause-BeforeExit
}
