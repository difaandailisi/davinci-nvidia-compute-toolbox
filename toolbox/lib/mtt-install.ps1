# mtt-install.ps1 - 用 nefconw.exe（Sunshine 装 Zako 同款工具）安装 MTT VDD 设备节点
# 背景：pnputil /add-driver 只把驱动注册进仓库，不创建 Root 设备节点；我们自写的 SetupAPI
#       建节点在本机报 0xE0000215（DIF_INSTALLDEVICE 失败）。而 Sunshine 用 nefconw.exe
#       建 Root\ZakoVDD 稳定成功。MTT 的 INF 硬件 ID = Root\MttVDD，Display 类 GUID 与
#       Zako 相同（{4D36E968-...}），所以照搬 Sunshine 的两步法即可稳定装 MTT。
# 步骤（对齐 Sunshine install-vdd.bat）：
#   1) pnputil /add-driver MttVDD.inf  （注册驱动包；已有会复用）
#   2) nefconw --create-device-node --hardware-id Root\MttVDD --class-name Display
#              --class-guid {4D36E968-...} --no-duplicates
#   3) nefconw --install-driver --inf-path MttVDD.inf  （绑定驱动到节点）
#   4) 放置默认 vdd_settings.xml 到 C:\VirtualDisplayDriver（不覆盖用户已有）
# 不写死盘符：nefconw 从 Sunshine 目录动态定位（VDDPATH 反推 → 卸载项 → Program Files）。

. (Join-Path $PSScriptRoot 'common.ps1')

$script:DisplayClassGuid = '{4D36E968-E325-11CE-BFC1-08002BE10318}'
$script:EnumDisplay = 'HKLM:\SYSTEM\CurrentControlSet\Enum\ROOT\DISPLAY'
$script:RegZako = 'HKLM:\SOFTWARE\ZakoTech\ZakoDisplayAdapter'

function Find-Nefcon {
    # 0) 工具箱自带的 nefconw（MIT 许可，已随工具箱分发）——干净电脑没装 Sunshine 也能用
    $bundled = Join-Path (Split-Path -Parent $PSScriptRoot) 'tools\nefconw.exe'
    if (Test-Path -LiteralPath $bundled) {
        return [pscustomobject]@{ Root = '工具箱自带'; Exe = $bundled }
    }
    $candidates = @()
    # 1) 从 Zako 的 VDDPATH 反推 Sunshine 根目录（装了 Zako 就一定有，最准）
    try {
        $vp = (Get-ItemProperty -Path $script:RegZako -Name VDDPATH -ErrorAction Stop).VDDPATH
        if ($vp) {
            $parent = Split-Path -Path ([IO.Path]::GetFullPath($vp)) -Parent
            if ($parent) { $candidates += $parent }
        }
    } catch { }
    # 2) 注册表卸载项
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
    # 3) Program Files 拼接兜底（不写死盘符）
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if ($pf) { $candidates += (Join-Path $pf 'Sunshine') }
    }
    foreach ($c in ($candidates | Select-Object -Unique)) {
        if (-not $c) { continue }
        $exe = Join-Path $c 'tools\nefconw.exe'
        if (Test-Path -LiteralPath $exe) {
            return [pscustomobject]@{ Root = $c; Exe = $exe }
        }
        # 少数版本把 nefconw 放在 tools\vdd 子目录
        $exe2 = Join-Path $c 'tools\vdd\nefconw.exe'
        if (Test-Path -LiteralPath $exe2) {
            return [pscustomobject]@{ Root = $c; Exe = $exe2 }
        }
    }
    return $null
}

function Get-MttNodeState {
    $node = $null
    try {
        Get-ChildItem -LiteralPath $script:EnumDisplay -ErrorAction Stop | ForEach-Object {
            $hw = (Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue).HardwareID
            if (@($hw | Where-Object { $_ -match 'MttVDD' }).Count -gt 0) {
                $node = 'ROOT\DISPLAY\' + $_.PSChildName
            }
        }
    } catch { }
    $pnpOk = $false
    try {
        $pnpOk = @(Get-PnpDevice -ErrorAction SilentlyContinue |
            Where-Object { $_.InstanceId -match 'MttVDD' -and $_.Status -eq 'OK' }).Count -gt 0
    } catch { }
    return [pscustomobject]@{
        Node     = $node
        PnpOk    = $pnpOk
        Healthy  = [bool]($node -and $pnpOk)
    }
}

function Invoke-Nefcon([string]$Path, [string[]]$Arguments) {
    # nefconw.exe 是 GUI 子系统程序：PowerShell 直接调用不会等待也不会设 LASTEXITCODE。
    # | Out-Host 强制消费输出、等待进程结束，退出码才拿得到（Sunshine 官方脚本同款处理）。
    & $Path @Arguments 2>&1 | Out-Host
    $code = $global:LASTEXITCODE
    if ($null -eq $code) { throw 'nefconw 未报告退出码' }
    return [int]$code
}

function Invoke-MttInstall {
    HR
    Say '安装 / 重建 MTT VDD 设备节点（Sunshine 装 Zako 同款 nefconw 工具）'
    Info '我们自己写的 SetupAPI 建节点在本机失败（0xE0000215）；Sunshine 用 nefconw 建 Zako 一直成功。'
    Info 'MTT 的硬件 ID 和 Display 类 GUID 与 Zako 一致，所以照搬它的两步法来装 MTT。'
    HR

    if (-not (Test-IsAdmin)) {
        Warn '安装设备节点需要管理员权限，请用管理员重开工具箱'
        return
    }

    $localDir = Join-Path (Split-Path -Parent $PSScriptRoot) '本地驱动'
    $localInf = Join-Path $localDir 'MttVDD.inf'
    $localXml = Join-Path $localDir 'vdd_settings.xml'
    foreach ($f in @($localInf, $localXml)) {
        if (-not (Test-Path -LiteralPath $f)) {
            Warn ('工具箱本地驱动不完整，缺：' + $f)
            return
        }
    }

    $nef = Find-Nefcon
    if (-not $nef) {
        Warn '没找到 nefconw.exe（工具箱 tools 目录里应该有，或从 Sunshine 的 tools 目录找）。'
        Info '工具箱应自带这个文件（MIT 许可）。若丢失，请重新获取完整工具箱。'
        return
    }
    Ok ('已定位 nefconw：' + $nef.Exe)

    $before = Get-MttNodeState
    Say ('  [装前] MTT 设备节点：' + $(if ($before.Node) { $before.Node } else { '无' }))
    Say ('  [装前] PnP 状态 OK：' + $before.PnpOk)
    if ($before.Healthy) {
        Ok 'MTT VDD 设备节点已就位且状态正常 —— 无需重装。'
        Info '现在可直接走选项 9/10 全自动启动，或菜单 5 出屏。'
        return
    }

    # ---- 第 1 步：注册驱动包 ----
    Say '第 1 步：注册驱动包（pnputil /add-driver）...'
    $code = $null
    try {
        pnputil /add-driver "`"$localInf`"" 2>&1 | Out-Host
        $code = $LASTEXITCODE
    } catch { Err ('pnputil 调用出错：' + $_.Exception.Message) }
    if ($null -ne $code -and $code -ne 0 -and $code -ne 3010) {
        Warn ('驱动包注册失败（退出码 ' + $code + '），见上方原文。')
        return
    }
    Ok '驱动包已注册到仓库'

    # ---- 第 2 步：用 nefconw 建 Root\MttVDD 设备节点 ----
    Say '第 2 步：用 nefconw 创建 Root\MttVDD 设备节点...'
    try {
        $c1 = Invoke-Nefcon $nef.Exe @(
            '--create-device-node',
            '--hardware-id', 'Root\MttVDD',
            '--class-name', 'Display',
            '--class-guid', $script:DisplayClassGuid,
            '--no-duplicates')
        if ($c1 -notin @(0, 3010)) {
            Warn ('创建设备节点失败（退出码 ' + $c1 + '），见上方 nefconw 原文。')
            return
        }
        Ok ('设备节点创建完成（退出码 ' + $c1 + '）')
    } catch { Err ('创建设备节点出错：' + $_.Exception.Message); return }

    # ---- 第 3 步：把 INF 驱动绑到该节点 ----
    Say '第 3 步：绑定 MttVDD.inf 驱动到设备节点...'
    try {
        $c2 = Invoke-Nefcon $nef.Exe @('--install-driver', '--inf-path', $localInf)
        if ($c2 -notin @(0, 3010)) {
            Warn ('绑定驱动失败（退出码 ' + $c2 + '），见上方 nefconw 原文。')
            return
        }
        Ok ('驱动绑定完成（退出码 ' + $c2 + '）')
    } catch { Err ('绑定驱动出错：' + $_.Exception.Message); return }

    # ---- 第 4 步：放置配置 + 强制默认不出屏（我们的优化，覆盖用户设置）----
    # 用户明确要求：每个用户装完都默认不出屏。所以不再"保留用户配置不覆盖"，
    # 而是强制把 <count> 改成 0；但只动这一个字段，分辨率/绑卡等其它设置全部保留。
    $cfgDir = 'C:\VirtualDisplayDriver'
    $cfg    = Join-Path $cfgDir 'vdd_settings.xml'
    try {
        if (-not (Test-Path $cfgDir)) { New-Item -ItemType Directory -Path $cfgDir -Force | Out-Null }
        if (Test-Path $cfg) {
            # 已有配置：只强制 count=0，其余原样保留（不丢分辨率/EDID/绑卡等自定义）
            $cur = Get-XmlValue -path $cfg -tag 'count'
            if ("$cur" -ne '0') {
                Set-XmlValue -path $cfg -tag 'count' -value '0' | Out-Null
                Ok ('已强制默认不出屏：count ' + $cur + ' -> 0（其它设置保留）：' + $cfg)
            } else {
                Ok ('配置已是默认不出屏（count=0），无需改动：' + $cfg)
            }
        } else {
            # 全新配置：模板本身就是 count=0（见 本地驱动\vdd_settings.xml），再兜底强制一次
            $tpl = Get-Content $localXml -Raw -Encoding UTF8
            $tpl = $tpl -replace '(<monitors>\s*<count>)\d+(</count>)', '${1}0${2}'
            [System.IO.File]::WriteAllText($cfg, $tpl, (New-Object System.Text.UTF8Encoding($false)))
            Ok ('已放置配置（count=0，装驱动但不出屏）：' + $cfg)
        }
    } catch { Warn ('配置处理失败（不影响驱动本身）：' + $_.Exception.Message) }

    Start-Sleep -Seconds 3
    $after = Get-MttNodeState
    Say ('  [装后] MTT 设备节点：' + $(if ($after.Node) { $after.Node } else { '无' }))
    Say ('  [装后] PnP 状态 OK：' + $after.PnpOk)
    if ($after.Healthy) {
        Ok '安装成功：MTT VDD 设备节点在线、状态正常。'
        Info '下一步：选项 1 检测确认，然后走选项 9/10 全自动启动。'
    } else {
        Warn '安装后设备节点仍未就绪。请重启电脑后再用选项 1 检测。'
        Info '若仍失败，可看 C:\Windows\INF\setupapi.dev.log 里 MttVDD 相关段落。'
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-MttInstall
    Pause-BeforeExit
}
