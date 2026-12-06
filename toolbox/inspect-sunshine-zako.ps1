# inspect-sunshine-zako.ps1 - 只读检测：Sunshine 是怎么安装/管理 Zako 虚拟显示器的
# 目的：回答"为什么 Sunshine 装得上 Zako、我们工具箱做不到"——把两边差异摆出来，供学习/补代码。
# 只读！不改设备、不改注册表、不装驱动、不动 Sunshine。
# 用法：右键管理员运行，或在工具箱菜单里选（若已接入）。

$ErrorActionPreference = 'Continue'
function HR   { Write-Host ('-' * 62) -ForegroundColor DarkGray }
function Say  { param([string]$m) Write-Host $m }
function Info { param([string]$m) Write-Host ('    ' + $m) -ForegroundColor Gray }
function Ok   { param([string]$m) Write-Host ('  [OK] ' + $m) -ForegroundColor Green }
function Warn { param([string]$m) Write-Host ('  [!]  ' + $m) -ForegroundColor Yellow }
function Err  { param([string]$m) Write-Host ('  [X]  ' + $m) -ForegroundColor Red }
function Sec  { param([string]$m) Write-Host ''; HR; Write-Host ('  ' + $m) -ForegroundColor Cyan; HR }

$zakoGuid = '{DA9F8C2B-7E4F-49A1-9D4E-6F2B0E1A0C4D}'
$displayClassGuid = '4d36e968-e325-11ce-bfc1-08002be10318'
$hardwareId = 'Root\ZakoVDD'
$serviceName = 'ZAKO_HDR_FOR_SUNSHINE'

# ---------- 1) 找 Sunshine 安装目录 ----------
Sec '1. Sunshine 安装目录'
$sunRoot = $null
foreach ($cand in @(
        (Join-Path $env:ProgramFiles 'Sunshine'),
        (Join-Path ${env:ProgramFiles(x86)} 'Sunshine'),
        (Join-Path $env:ProgramData 'Sunshine'))) {
    if ($cand -and (Test-Path (Join-Path $cand 'Sunshine.exe'))) { $sunRoot = $cand; break }
}
if (-not $sunRoot) {
    # 兜底：注册表卸载项
    foreach ($hive in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        $it = Get-ItemProperty $hive -ErrorAction SilentlyContinue |
              Where-Object { $_.DisplayName -match 'Sunshine' -and $_.InstallLocation } | Select-Object -First 1
        if ($it) { $sunRoot = $it.InstallLocation; break }
    }
}
if ($sunRoot) { Ok ('Sunshine 根目录：' + $sunRoot) }
else { Err '没找到 Sunshine 安装目录（下面路径检测会跳过）' }

# ---------- 2) 驱动包载荷（latest / win10）----------
Sec '2. Sunshine 内置驱动包载荷'
if ($sunRoot) {
    $build = 0
    try { $build = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop).CurrentBuildNumber } catch {}
    Info ('Windows build = ' + $build + '（Sunshine：>=22000 用 latest，否则 win10）')
    $expectedDir = if ($build -ge 22000) { 'latest' } else { 'win10' }
    foreach ($sub in @('latest', 'win10')) {
        $dir = Join-Path $sunRoot ('scripts\driver\' + $sub)
        $inf = Join-Path $dir 'ZakoVDD.inf'
        if (Test-Path $inf) {
            $dv = (Select-String -LiteralPath $inf -Pattern '^\s*DriverVer\s*=' -ErrorAction SilentlyContinue | Select-Object -First 1).Line
            $mark = if ($sub -eq $expectedDir) { ' <== 本机应选这包' } else { '' }
            Ok (($sub + ' 包：') + $dv.Trim() + $mark)
            foreach ($f in @('ZakoVDD.dll','zakovdd.cat','ZakoVDD.cer')) {
                Info ('  ' + $f + ' = ' + $(if (Test-Path (Join-Path $dir $f)) { '有' } else { '缺' }))
            }
        } else { Warn ($sub + ' 包不存在：' + $dir) }
    }
    $tpl = Join-Path $sunRoot 'scripts\driver\vdd_settings.xml'
    Info ('配置模板 vdd_settings.xml = ' + $(if (Test-Path $tpl) { '有' } else { '缺' }))
} else { Warn '跳过（未找到 Sunshine）' }

# ---------- 3) 已发布的驱动包（oem*.inf）----------
Sec '3. 已发布到系统的 ZakoVDD 驱动包（C:\Windows\INF\oem*.inf）'
$pub = @()
Get-ChildItem (Join-Path $env:WINDIR 'INF') -Filter 'oem*.inf' -File -ErrorAction SilentlyContinue | ForEach-Object {
    if (Select-String -LiteralPath $_.FullName -Pattern 'ZakoVDD' -SimpleMatch -Quiet -ErrorAction SilentlyContinue) {
        $dv = (Select-String -LiteralPath $_.FullName -Pattern 'DriverVer' -ErrorAction SilentlyContinue | Select-Object -First 1).Line
        $pub += [pscustomobject]@{ Inf = $_.Name; DriverVer = $dv.Trim() }
    }
}
if ($pub.Count) { $pub | ForEach-Object { Ok ($_.Inf + '  ' + $_.DriverVer) } }
else { Warn '没有含 ZakoVDD 的 oem 包——驱动包未注册' }

# ---------- 4) 设备节点（注册表 Enum\ROOT\DISPLAY）----------
Sec ('4. ZakoVDD 设备节点（注册表 ' + $hardwareId + '）')
$enumPath = 'HKLM:\SYSTEM\CurrentControlSet\Enum\ROOT\DISPLAY'
$node = $null
Get-ChildItem $enumPath -ErrorAction SilentlyContinue | ForEach-Object {
    $hw = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).HardwareID
    if ($hw -and (@($hw) -join ',') -match 'ZakoVDD') {
        $node = [pscustomobject]@{
            InstanceId = 'ROOT\DISPLAY\' + $_.PSChildName
            Service    = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).Service
            HardwareId = (@($hw) -join ',')
        }
    }
}
if ($node) {
    Ok ('设备实例：' + $node.InstanceId)
    # Zako 是 UMDF 驱动：nefconw 建节点时传的 service-name 是 INF 里的定义，
    # 但实际承载服务是 WUDFRd，这是正常的，不代表装错。
    Info ('  Service = ' + $node.Service + '（UMDF 驱动通常是 WUDFRd，正常；Sunshine 建节点时传 ' + $serviceName + '）')
} else {
    Err '没有 ZakoVDD 设备节点 —— 这就是"显示器未创建"的根因'
    Info '驱动包在 ≠ 设备节点在。Sunshine 装 Zako 的关键一步就是显式创建 Root\ZakoVDD 设备节点。'
}

# ---------- 5) 控制接口（IOCTL 通道）----------
Sec '5. ZakoVDD 控制接口（GUID ' + $zakoGuid + '）'
$ifPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceClasses\' + $zakoGuid
$ifKeys = @(Get-ChildItem $ifPath -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like '##?*' })
if ($ifKeys.Count) {
    Ok ('控制接口在线，实例数 = ' + $ifKeys.Count)
    $ifKeys | ForEach-Object { Info ('  ' + $_.PSChildName) }
} else {
    Err '控制接口不在线 —— zako-ctl.py 的 SETGPU/CREATEMONITOR 会报"找不到控制接口"'
    Info '接口由设备节点驱动创建；设备节点没了，接口自然也没了。'
}

# ---------- 6) VDDPATH 注册表（告诉驱动去哪读配置）----------
Sec '6. VDDPATH 注册表（驱动读取 vdd_settings.xml 的位置）'
$regPath = 'HKLM:\SOFTWARE\ZakoTech\ZakoDisplayAdapter'
$vddPath = (Get-ItemProperty $regPath -ErrorAction SilentlyContinue).VDDPATH
if ($vddPath) {
    Ok ('VDDPATH = ' + $vddPath)
    $cfg = Join-Path $vddPath 'vdd_settings.xml'
    if (Test-Path $cfg) {
        $fn = (Select-String -LiteralPath $cfg -Pattern '<friendlyname>(.*?)</friendlyname>' -ErrorAction SilentlyContinue | Select-Object -First 1)
        Info ('  vdd_settings.xml = 有；friendlyname = ' + $(if ($fn) { $fn.Matches[0].Groups[1].Value } else { '未读到' }))
    } else { Warn ('  vdd_settings.xml 缺失：' + $cfg) }
} else { Warn ('VDDPATH 未设置：' + $regPath) }

# ---------- 7) 当前在线监视器 ----------
Sec '7. 当前 Zako 监视器（Win32_DesktopMonitor）'
$mons = @(Get-CimInstance Win32_DesktopMonitor -ErrorAction SilentlyContinue | Where-Object { $_.PNPDeviceID -match 'ZAKO' })
if ($mons.Count) { $mons | ForEach-Object { Ok ($_.Name + '  Status=' + $_.Status) } }
else { Warn '没有 Zako 监视器出屏（Sunshine UI 的"显示器未创建"）' }

# ---------- 8) 安装工具 nefconw.exe ----------
Sec '8. Sunshine 用的设备节点工具 nefconw.exe'
if ($sunRoot) {
    $nefcon = Join-Path $sunRoot 'tools\nefconw.exe'
    if (Test-Path $nefcon) {
        Ok ('存在：' + $nefcon)
        Info 'Sunshine 用它做两步：--create-device-node（建 Root\ZakoVDD）+ --install-driver（绑 INF）'
    } else { Warn ('缺失：' + $nefcon) }
} else { Warn '跳过' }

# ---------- 9) 最近安装日志 ----------
Sec '9. Sunshine 最近一次 VDD 安装日志'
$logCands = @()
if ($sunRoot) { $logCands += (Join-Path $sunRoot 'scripts\vdd-install-last.log') }
$logCands += (Join-Path $env:TEMP 'vdd-install-last.log')
$log = $logCands | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($log) {
    Ok ('日志：' + $log + '（' + (Get-Item $log).LastWriteTime + '）')
    Get-Content $log -Tail 40 -ErrorAction SilentlyContinue |
        Where-Object { $_ -match 'VDD|device|driver|证书|Staging|Creating|Installing|completed|FAILED|version' } |
        ForEach-Object { Info $_ }
} else { Warn '没找到安装日志' }

# ---------- 结论 ----------
Sec '结论：Sunshine 装 Zako 的四步 vs 我们工具箱'
Say '  Sunshine 安装 Zako 做 4 件事：'
Say '    1) certutil 导入 ZakoVDD.cer 到受信任根'
Say '    2) pnputil /add-driver ZakoVDD.inf 注册驱动包（只注册，不出屏）'
Say '    3) nefconw --create-device-node --hardware-id Root\ZakoVDD --service-name ZAKO_HDR_FOR_SUNSHINE → 建设备节点'
Say '       nefconw --install-driver --inf-path ... → 把驱动绑到该节点'
Say '    4) 写 HKLM\SOFTWARE\ZakoTech\ZakoDisplayAdapter\VDDPATH = <config目录>，驱动据此读 vdd_settings.xml'
Say ''
Say '  我们工具箱：'
Say '    - zako-ctl.py 与 Sunshine 用同一个 GUID/IOCTL，能发 SETGPU/CREATEMONITOR —— 前提是设备节点+接口在线。'
Say '    - 重建设备节点已补齐：菜单 6 → 选 5「重建 Zako 设备节点」，直接复用 Sunshine 官方 install-vdd.bat。'
Say '      该脚本幂等（设备健康则跳过）、自带证书/注册/建节点/绑驱动/版本对账/失败回滚，和 Sunshine 自己装一模一样。'
Say ''
Ok '能力已补齐：设备节点被删/禁用后，去菜单 6 选 5 即可重建，不用手动去 Sunshine 点"立即创建"。'
Info '注意：重建的是「设备节点/驱动」，不是「monitor」。如果设备在线但仍"显示器未创建"，去菜单 5 选出屏/CREATEMONITOR。'
Write-Host ''
try { Read-Host '按回车返回...' | Out-Null } catch {}
