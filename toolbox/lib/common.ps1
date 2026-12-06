# common.ps1 - 公共库：动态探测 + 中文提示 + 错误捕获
# 所有功能脚本 dot-source 本文件，不重复造轮子。
# 设计原则：不硬编码盘符/型号/屏幕编号；所有探测返回结构化对象；任何失败给人话不抛堆栈。

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---------- 颜色提示（统一中文，带时间戳可选） ----------
function Say  { param([string]$m) Write-Host $m }
function Info { param([string]$m) Write-Host ('    ' + $m) -ForegroundColor Gray }
function Ok   { param([string]$m) Write-Host ('  [OK] ' + $m) -ForegroundColor Green }
function Warn { param([string]$m) Write-Host ('  [!]  ' + $m) -ForegroundColor Yellow }
function Err  { param([string]$m) Write-Host ('  [X]  ' + $m) -ForegroundColor Red }
function Step { param([int]$n, [int]$total, [string]$m) Write-Host ('[{0}/{1}] {2}' -f $n, $total, $m) -ForegroundColor Cyan }
function HR   { Write-Host ('-' * 56) -ForegroundColor DarkGray }

# 交互确认：默认否（回车=不继续），避免误操作
function Confirm {
    param([string]$prompt, [switch]$DefaultYes)
    $suffix = if ($DefaultYes) { '[Y/n]' } else { '[y/N]' }
    $a = Read-Host ('  ' + $prompt + ' ' + $suffix)
    if ([string]::IsNullOrWhiteSpace($a)) { return [bool]$DefaultYes }
    return ($a.Trim() -match '^(y|yes|Y|YES)$')
}
function Pause-BeforeExit {
    param([string]$m = '按回车键返回菜单...')
    Write-Host ''
    Read-Host ('  ' + $m) | Out-Null
    # 任务结束按 ENTER：若本次会话由启动流程拉起过守卫，自动收掉，避免白占资源。
    # 只认 launch.ps1 置的 flag（菜单 8 手动开的守卫不置位，不会被误收）。
    try {
        $gp = Get-GuardPaths
        if (Test-Path $gp.SessionGuardFlag) {
            Remove-Item $gp.SessionGuardFlag -Force -ErrorAction SilentlyContinue
            if (Get-Command Stop-OwnedGuards -ErrorAction SilentlyContinue) {
                Stop-OwnedGuards
            }
        }
    } catch { }
}

# 安全执行：任何异常都转成人话，不抛出堆栈
function Invoke-Safe {
    param([string]$label, [scriptblock]$body)
    try { return & $body }
    catch {
        Err ($label + ' 出错：' + $_.Exception.Message)
        return $null
    }
}

# ---------- 管理员权限 ----------
function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# ---------- 动态探测：Resolve.exe ----------
# 顺序：注册表卸载项 -> 所有盘符常见路径 -> 开始菜单快捷方式。不写死 D/E。
function Find-ResolveExe {
    $found = @()
    # 1) 注册表（含 WOW6432Node）
    foreach ($hive in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        Get-ItemProperty $hive -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -like '*DaVinci Resolve*' -and $_.InstallLocation } |
            ForEach-Object {
                $p = Join-Path $_.InstallLocation 'Resolve.exe'
                if (Test-Path $p) { $found += (Resolve-Path $p).Path }
            }
    }
    # 2) 所有可见盘符的程序目录
    Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | ForEach-Object {
        $root = $_.Root
        foreach ($rel in @('Program Files\Blackmagic Design\DaVinci Resolve\Resolve.exe',
                           'Program Files (x86)\Blackmagic Design\DaVinci Resolve\Resolve.exe')) {
            $p = Join-Path $root $rel
            if (Test-Path $p) { $found += (Resolve-Path $p).Path }
        }
    }
    # 注册表/盘符已经找到就不用再递归扫开始菜单（这一步在慢机器上很耗时）
    if ($found.Count -gt 0) { return ($found | Where-Object { $_ } | Select-Object -Unique) }

    # 3) 开始菜单快捷方式
    $sm = @((Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu'),
            (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu'))
    foreach ($dir in $sm) {
        Get-ChildItem $dir -Recurse -Filter '*Resolve*.lnk' -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $sh = New-Object -ComObject WScript.Shell
                $t = $sh.CreateShortcut($_.FullName).TargetPath
                if ($t -and (Test-Path $t)) { $found += (Resolve-Path $t).Path }
            } catch {}
        }
    }
    return ($found | Where-Object { $_ } | Select-Object -Unique)
}

# 虚拟适配器名称特征：这些卡不算物理显示卡，也不算算力卡
$script:VirtualAdapterPattern = 'Virtual|VDD|Zako|IddCx|Mike|GameViewer|ToDesk|Sunlogin|AnyDesk|RustDesk|Honor|Miracast|Mirror'

# ---------- 动态探测：算卡（NVIDIA 且当前没有活动分辨率） ----------
# 用 WMI 一次拿到全部显卡。Get-PnpDevice + Get-PnpDeviceProperty 在本机要几十秒，别再用。
function Get-ComputeGpu {
    $result = @()
    Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
        $name = [string]$_.Name
        if ($name -notmatch 'NVIDIA' -or $name -match $script:VirtualAdapterPattern) { return }
        $active = ($_.CurrentHorizontalResolution -gt 0 -and $_.CurrentVerticalResolution -gt 0)
        $result += [pscustomobject]@{
            Name       = $name
            InstanceId = [string]$_.PNPDeviceID
            IsCompute  = (-not $active)   # 无 Physical 分辨率 => 无物理显示接口的算卡
        }
    }
    return $result
}

# ---------- 硬件前提：这套方案只适用于双显卡结构 ----------
# 带物理接口卡（AMD/Intel/NVIDIA 均可）管显示 + 无物理接口的 NVIDIA 卡跑 CUDA/GL。
function Test-TargetTopology {
    $vcs = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
    $compute = @()
    $display = @()
    foreach ($vc in $vcs) {
        $name = [string]$vc.Name
        if ($name -match $script:VirtualAdapterPattern) { continue }
        $active = ($vc.CurrentHorizontalResolution -gt 0 -and $vc.CurrentVerticalResolution -gt 0)
        if ($name -match 'NVIDIA' -and -not $active) { $compute += $name }
        elseif ($active) { $display += $name }
    }
    $reasons = @()
    if ($display.Count -eq 0) {
        # 处于"仅虚拟屏"模式时物理分辨率可能为空：按非 NVIDIA 实体适配器推断
        $display = @($vcs | ForEach-Object { [string]$_.Name } |
            Where-Object { $_ -notmatch $script:VirtualAdapterPattern -and $_ -notmatch 'NVIDIA' })
        if ($display.Count -gt 0) { $reasons += '物理显示器当前可能离线（仅虚拟屏模式），显示卡按适配器型号推断' }
    }
    if ($compute.Count -eq 0) { $reasons += '没找到「无物理显示接口的 NVIDIA 算力卡」（Tesla / 无接口 Quadro 这类）' }
    if ($display.Count -eq 0) { $reasons += '没找到挂着物理显示器的显卡（AMD / Intel / NVIDIA 任意一种）' }
    $ready = ($compute.Count -gt 0 -and $display.Count -gt 0)
    if ($ready) { $reasons += '满足双显卡结构：显示卡负责物理屏，算力卡负责 CUDA + OpenGL' }
    return [pscustomobject]@{
        Ready       = $ready
        ComputeGpus = $compute
        DisplayGpus = $display
        Reasons     = $reasons
    }
}

function Show-TopologyWarning {
    param([switch]$Brief)
    $t = Test-TargetTopology
    if ($Brief) {
        if ($t.Ready) { Ok '硬件结构 OK：显示卡 + 无接口 NVIDIA 算卡（双显卡）' }
        else { Warn '硬件结构不符！本方案仅适用「带物理接口显卡 + 无物理接口 NVIDIA 算卡」双显卡结构' }
        return $t
    }
    HR
    Say '硬件前提（最重要）：必须是双显卡结构'
    Info '一张带物理显示接口的显卡（AMD / Intel / NVIDIA 都行）负责出屏；'
    Info '另一张没有物理显示接口的 NVIDIA 卡（Tesla / 计算卡 / 无接口 Quadro）负责 CUDA + OpenGL。'
    if ($t.Ready) {
        Ok ('显示卡：' + ($t.DisplayGpus -join ' | '))
        Ok ('算力卡：' + ($t.ComputeGpus -join ' | '))
    } else {
        Err '这台机器不满足前提，本方案无法生效：'
        foreach ($r in $t.Reasons) { Info $r }
        Info '单显卡、两张卡都接显示器、或算力卡不是 NVIDIA，都不适用。'
    }
    HR
    return $t
}

# ---------- 动态探测：物理屏分辨率 ----------
# 用 WMI，排除虚拟适配器名；返回 宽/高/刷新率/适配器名
function Get-PhysicalResolution {
    $res = @()
    Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
        $name = [string]$_.Name
        if ($name -match 'Zako|Virtual|VDD|IddCx|Mike|Mirror') { return }
        if ($_.CurrentHorizontalResolution -gt 0 -and $_.CurrentVerticalResolution -gt 0) {
            $res += [pscustomobject]@{
                Adapter = $name
                Width   = [int]$_.CurrentHorizontalResolution
                Height  = [int]$_.CurrentVerticalResolution
                Refresh = [int]$_.CurrentRefreshRate
            }
        }
    }
    if ($res.Count -eq 0) {
        # 回退：Screen API（可能受安全策略限制，故放最后）
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            $s = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $res += [pscustomobject]@{ Adapter = '主屏(回退)'; Width = $s.Width; Height = $s.Height; Refresh = 60 }
        } catch {}
    }
    return ($res | Select-Object -First 1)
}

# ---------- 动态探测：所有在线屏（含虚拟） ----------
function Get-ActiveDisplays {
    $list = @()
    Get-CimInstance Win32_DesktopMonitor -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.ScreenWidth -gt 0) {
            $list += [pscustomobject]@{
                Name   = $_.Name
                Width  = [int]$_.ScreenWidth
                Height = [int]$_.ScreenHeight
                PNP    = $_.PNPDeviceID
            }
        }
    }
    return $list
}

# ---------- 动态探测：虚拟显示设备（MTT / Zako） ----------
# 同样改用 WMI：ConfigManagerErrorCode=22 即"已禁用"，不再逐个查 Get-PnpDeviceProperty
# 关掉已经在跑的 Resolve：GL 落点在进程启动瞬间固化，旧的实例必须退出，
# 否则 /external 后再 Start-Process 可能只是把旧窗口激活，GL 永不重新落点。
function Stop-ResolveProcess {
    $procs = @(Get-Process -Name 'Resolve' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) { return $false }
    foreach ($p in $procs) {
        try { $p.CloseMainWindow() | Out-Null } catch {}
    }
    Start-Sleep -Milliseconds 1200
    $left = @(Get-Process -Name 'Resolve' -ErrorAction SilentlyContinue)
    foreach ($p in $left) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    if ($left.Count -gt 0) { Start-Sleep -Milliseconds 800 }
    return $true
}

# 检测每块虚拟屏当前绑到哪张卡（读配置里的 friendlyname）。
# 关键：GL 落点由"绑了算卡的那块屏"决定。若启用的屏 friendlyname=default，
# 它会落到显示卡（AMD/Intel），CUDA 却在算卡 -> 假 FULL。
function Get-VddBinding {
    $computeNames = @(Get-ComputeGpu | Where-Object { $_.IsCompute } | ForEach-Object { $_.Name })
    $out = @()
    $zakoCfg = Find-ZakoConfig
    if ($zakoCfg) {
        $fn = Get-XmlValue -path $zakoCfg -tag 'friendlyname'
        $bound = $false
        foreach ($n in $computeNames) { if ($fn -and $fn -match [regex]::Escape($n)) { $bound = $true } }
        $out += [pscustomobject]@{ Kind='Zako'; FriendlyName=$fn; BoundToCompute=$bound; Config=$zakoCfg }
    }
    $mttCfg = Find-MttConfig
    if ($mttCfg) {
        $fn = Get-XmlValue -path $mttCfg -tag 'friendlyname'
        $bound = $false
        foreach ($n in $computeNames) { if ($fn -and $fn -match [regex]::Escape($n)) { $bound = $true } }
        $out += [pscustomobject]@{ Kind='MTT'; FriendlyName=$fn; BoundToCompute=$bound; Config=$mttCfg }
    }
    return $out
}

# ---------- 一键配屏：自动选目标虚拟屏 + 绑算卡 + 关掉冲突屏 ----------
# 用户原则：「看现在哪个驱动真的创建了虚拟屏，就直接用它」。
# 评分：已绑算卡(+4) > 已出屏(+2) > 设备已启用(+1)；可用 -Prefer 强制指定。
# 选中后：自动绑卡（MTT 改 friendlyname / Zako 发 SETGPU）、必要时重启设备读新配置、
# 启用目标、禁用其它 MTT/Zako 冲突屏（GameViewer 等第三方设备一律不动）。
function Ensure-VddReady {
    param(
        [switch]$DryRun,          # 只返回决策，不改任何东西（测试用）
        [string]$Prefer = ''      # 'MTT' / 'Zako'，强制优先某路线
    )
    $actions = @()
    $topo = Test-TargetTopology
    $compute = @($topo.ComputeGpus) | Select-Object -First 1
    if (-not $topo.Ready -or -not $compute) {
        return [pscustomobject]@{ Ok=$false; Target=''; Compute=''; NeedRestart=$false; DeviceId='';
                                  Actions=@('硬件结构不满足或找不到算力卡'); DryRun=[bool]$DryRun }
    }

    $devices = @(Get-VirtualDevices)
    $mons    = @(Get-VirtualMonitors)
    $binds   = @(Get-VddBinding)

    $cands = @()
    foreach ($kind in @('MTT','Zako')) {
        $d = @($devices | Where-Object { $_.Kind -eq $kind })
        if ($d.Count -eq 0) { continue }
        $m = @($mons | Where-Object { $_.Kind -eq $kind -and $_.Status -eq 'OK' })
        $b = @($binds | Where-Object { $_.Kind -eq $kind }) | Select-Object -First 1
        $score = 0
        if ($b -and $b.BoundToCompute) { $score += 4 }
        if ($m.Count -gt 0)            { $score += 2 }
        if ($d[0].Enabled)             { $score += 1 }
        if ($Prefer -eq $kind)         { $score += 8 }
        $cands += [pscustomobject]@{
            Kind=$kind; Score=$score; Device=$d[0]; Monitor=($m | Select-Object -First 1)
            Binding=$b; Bound=[bool]($b -and $b.BoundToCompute); OnScreen=($m.Count -gt 0)
        }
    }
    if ($cands.Count -eq 0) {
        return [pscustomobject]@{ Ok=$false; Target=''; Compute=$compute; NeedRestart=$false; DeviceId='';
                                  Actions=@('没有检测到 MTT / Zako 虚拟显示驱动'); DryRun=[bool]$DryRun }
    }
    $target = @($cands | Sort-Object Score -Descending | Select-Object -First 1)[0]

    $actions += ('选定 ' + $target.Kind + '：出屏=' + $target.OnScreen + '，绑算卡=' + $target.Bound + '，已启用=' + $target.Device.Enabled)
    $needRestart = $false
    $zakoIoctlOk = $false

    # 配屏动作按驱动分开——两条路子完全不同，不能共用"改配置+重启设备"：
    #  - MTT：改 friendlyname 配置，再 Disable/Enable 设备让驱动重读配置后自动出屏。
    #  - Zako：必须 SETGPU -> RELOAD_DRIVER -> CREATEMONITOR 三步齐全。
    #    RELOAD_DRIVER 会清掉旧 monitor；只 SETGPU+RELOAD 却不清不建 = 出屏检查必失败，
    #    这正是之前选项 9 报"自动配屏失败"的直接原因（与 zako.ps1 的正确流程对齐）。
    #  - 用户已确认：Zako 当前由 Sunshine 开着也要接管，达芬奇退出后自动交还 Sunshine。
    if ($target.Kind -eq 'MTT' -and $target.Binding) {
        # 静默安装模式：平时 count=0 不出屏。启动达芬奇时按需临时出屏：
        #  - 没出屏 → 把 count 改成 1
        #  - 没绑卡 → 把 friendlyname 写成算卡
        # 两种情况任一成立都要 Disable/Enable 设备让驱动重读配置。
        $needChange = $false
        $curCount = Get-XmlValue -path $target.Binding.Config -tag 'count'
        if ("$curCount" -ne '1') {
            $actions += ('MTT 临时出屏：count ' + $(if ($curCount) { $curCount } else { '未设' }) + ' -> 1')
            if (-not $DryRun) { Set-XmlValue -path $target.Binding.Config -tag 'count' -value '1' | Out-Null }
            $needChange = $true
        }
        if (-not $target.Bound) {
            $actions += ('MTT 自动绑定算卡：' + $compute)
            if (-not $DryRun) { Set-XmlValue -path $target.Binding.Config -tag 'friendlyname' -value $compute | Out-Null }
            $needChange = $true
        }
        if ($needChange) { $needRestart = $true }
    } elseif ($target.Kind -eq 'Zako') {
        $py = Find-PythonExe
        $ctl = Join-Path (Get-ToolboxRoot) 'lib\zako-ctl.py'
        if ($py -and (Test-Path $ctl)) {
            $actions += $(if ($target.Bound) { 'Zako 已绑算卡，仍重建虚拟屏确保出屏' } else { ('Zako 自动绑定算卡：' + $compute) })
            if (-not $DryRun) {
                $null = & $py $ctl ('SETGPU "' + $compute + '"') 2>&1
                $null = & $py $ctl 'RELOAD_DRIVER' 2>&1
                $out3 = & $py $ctl 'CREATEMONITOR' 2>&1
                $code3 = $LASTEXITCODE
                $text3 = ($out3 | Out-String)
                $zakoIoctlOk = ($code3 -eq 0 -and $text3 -match 'status=SUCCESS')
                if ($zakoIoctlOk) {
                    $actions += 'Zako 已 SETGPU + RELOAD_DRIVER + CREATEMONITOR（虚拟显示器已重建）'
                    Set-Content -Path (Get-GuardPaths).ZakoFlag -Value 'zako' -Encoding ASCII
                    $actions += '已标记占用：达芬奇退出后自动交还 Sunshine'
                } else {
                    $actions += ('Zako CREATEMONITOR 失败（退出码 ' + $code3 + '）：' + $text3.Trim())
                }
            } else {
                $actions += 'Zako 将执行 SETGPU + RELOAD_DRIVER + CREATEMONITOR'
            }
        } else {
            $actions += 'Zako 配屏失败：找不到 Python 或控制脚本'
        }
    }

    if ($DryRun) {
        foreach ($c in $cands) { if ($c.Kind -ne $target.Kind -and $c.Device.Enabled) { $actions += ('将禁用冲突屏：' + $c.Kind) } }
        return [pscustomobject]@{ Ok=$true; Target=$target.Kind; Compute=$compute; NeedRestart=$needRestart;
                                  DeviceId=[string]$target.Device.InstanceId;
                                  Actions=$actions; DryRun=$true }
    }

    if (-not (Test-IsAdmin)) {
        $actions += '需要管理员权限才能改设备状态'
        return [pscustomobject]@{ Ok=$false; Target=$target.Kind; Compute=$compute; NeedRestart=$needRestart;
                                  DeviceId=[string]$target.Device.InstanceId;
                                  Actions=$actions; DryRun=$false }
    }

    # 只有 MTT 需要"关再开让驱动重读配置"。Zako 靠 IOCTL 直接控制驱动，
    # 这里若再 Disable/Enable 设备，会把刚 CREATEMONITOR 创建的屏清掉 —— 绝不能做。
    if ($target.Kind -eq 'MTT') {
        if ($needRestart -and $target.Device.Enabled) {
            Disable-PnpDevice -InstanceId $target.Device.InstanceId -Confirm:$False -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 800
        }
        if (-not $target.Device.Enabled -or $needRestart) {
            Enable-PnpDevice -InstanceId $target.Device.InstanceId -Confirm:$False -ErrorAction SilentlyContinue
            $actions += ('已启用目标屏：' + $target.Kind)
        }
    }
    # 禁用冲突的另一块（只动 MTT/Zako，绝不动 GameViewer 等第三方）
    foreach ($c in $cands) {
        if ($c.Kind -eq $target.Kind) { continue }
        if ($c.Device.Enabled) {
            Disable-PnpDevice -InstanceId $c.Device.InstanceId -Confirm:$False -ErrorAction SilentlyContinue
            $actions += ('已禁用冲突屏：' + $c.Kind)
        }
    }
    Start-Sleep -Seconds 3

    $after = @(Get-VirtualMonitors | Where-Object { $_.Kind -eq $target.Kind -and $_.Status -eq 'OK' })
    if ($target.Kind -eq 'Zako') {
        # Zako 出屏判据：CREATEMONITOR 的 IOCTL 成功即算就绪。
        # Win32_DesktopMonitor 对 Zako 的枚举不稳定（此时常查不到），不能只靠它判失败。
        $ok = $zakoIoctlOk
        if ($ok) { $actions += '确认 Zako 已出屏（CREATEMONITOR 成功）' }
        else { $actions += 'Zako 未出屏（CREATEMONITOR 未成功），请用"检测"复核' }
    } else {
        $ok = ($after.Count -gt 0)
        if ($ok) { $actions += ('确认 ' + $target.Kind + ' 已出屏') }
        else { $actions += ($target.Kind + ' 仍未出屏，请用"检测"复核') }
    }

    return [pscustomobject]@{ Ok=$ok; Target=$target.Kind; Compute=$compute; NeedRestart=$needRestart;
                              DeviceId=[string]$target.Device.InstanceId;
                              Actions=$actions; DryRun=$false }
}

function Get-VirtualDevices {
    $devices = @()
    Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
        $id = [string]$_.PNPDeviceID
        if ($id -notmatch 'ROOT\\DISPLAY') { return }
        $name = [string]$_.Name
        $kind = '其他'
        if     ($name -match 'Zako') { $kind = 'Zako' }
        elseif ($name -match 'Virtual Display Driver|MTT|MikeTheTech|IddCx Sample') { $kind = 'MTT' }
        elseif ($name -match 'GameViewer|ToDesk|Sunlogin|AnyDesk|RustDesk') { $kind = '其他' }
        $code = 0
        try { $code = [int]$_.ConfigManagerErrorCode } catch {}
        $devices += [pscustomobject]@{
            Kind          = $kind
            Name          = $name
            DriverVersion = [string]$_.DriverVersion   # 驱动更新后版本会变，检测里显示出来便于核对
            DriverDate    = [string]$_.DriverDate
            InstanceId    = $id
            Status        = [string]$_.Status
            Problem       = $code          # 22 = 已禁用
            Enabled       = ($code -eq 0 -and $_.Status -eq 'OK')
        }
    }
    return ($devices | Sort-Object InstanceId -Unique)
}

# ---------- 动态探测：虚拟屏监视器是否已创建/激活 ----------
# 用 Win32_DesktopMonitor 的硬件 ID 识别（MTT1337 / ZAKO），不再逐个查 PnP 父节点
function Get-VirtualMonitors {
    $out = @()
    Get-CimInstance Win32_DesktopMonitor -ErrorAction SilentlyContinue | ForEach-Object {
        $pnp = [string]$_.PNPDeviceID
        if (-not $pnp) { return }
        if     ($pnp -match 'ZAKO')            { $kind = 'Zako' }
        elseif ($pnp -match 'MTT|VDD|IDDCX')   { $kind = 'MTT' }
        else { return }
        $out += [pscustomobject]@{
            Kind   = $kind
            Name   = [string]$_.Name
            Status = [string]$_.Status   # OK = 已出屏
            Parent = $pnp
        }
    }
    return $out
}

# ---------- 动态探测：Zako / MTT 配置文件路径 ----------
function Find-ZakoConfig {
    $cands = @(
        (Join-Path $env:ProgramFiles 'Sunshine\config\vdd_settings.xml'),
        (Join-Path ${env:ProgramFiles(x86)} 'Sunshine\config\vdd_settings.xml'),
        (Join-Path $env:ProgramData 'Sunshine\config\vdd_settings.xml')
    )
    foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}
function Find-MttConfig {
    $cands = @(
        'C:\VirtualDisplayDriver\vdd_settings.xml',
        (Join-Path $env:ProgramFiles 'VirtualDisplayDriver\vdd_settings.xml'),
        (Join-Path $env:ProgramData 'VirtualDisplayDriver\vdd_settings.xml')
    )
    foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

# ---------- 动态探测：Python 解释器（Zako 控制需要） ----------
function Find-PythonExe {
    $cands = @()
    # 工具箱自带绿色版 Python 最优先生效：版本可控、两种驱动都不挑用户环境。
    # 只在文件真实存在时才入队，删掉 tools\python 就自动回退到系统探测。
    $bundled = Join-Path (Get-ToolboxRoot) 'tools\python\python.exe'
    if ($bundled -and (Test-Path $bundled)) { $cands += $bundled }
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if ($cmd) { $cands += $cmd.Source }
    $cmd3 = Get-Command python3 -ErrorAction SilentlyContinue
    if ($cmd3) { $cands += $cmd3.Source }
    # WorkBuddy 内置 python：动态枚举版本目录，不写死 3.13.12
    Get-ChildItem (Join-Path $env:LOCALAPPDATA '.workbuddy\binaries\python\versions') -Filter python.exe -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object { $cands += $_.FullName }
    Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Programs\Python') -Filter python.exe -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object { $cands += $_.FullName }
    foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

# ---------- 配置读写辅助 ----------
function Get-XmlValue {
    param([string]$path, [string]$tag)
    try {
        $c = Get-Content $path -Raw -Encoding UTF8
        if ($c -match ('<' + $tag + '>(.*?)</' + $tag + '>')) { return $Matches[1].Trim() }
    } catch {}
    return $null
}
function Set-XmlValue {
    param([string]$path, [string]$tag, [string]$value)
    $bak = $path + '.bak'
    if (-not (Test-Path $bak)) { Copy-Item $path $bak -Force }
    $c = Get-Content $path -Raw -Encoding UTF8
    $pat = '(<' + $tag + '>).*?(</' + $tag + '>)'
    if ($c -match $pat) {
        $new = [regex]::Replace($c, $pat, ('${1}' + $value + '${2}'))
    } else {
        $new = $c -replace '</settings>', ('  <' + $tag + '>' + $value + '</' + $tag + ">`n</settings>")
    }
    [System.IO.File]::WriteAllText($path, $new, (New-Object System.Text.UTF8Encoding($false)))
    return $bak
}

# ---------- 恢复配置为"默认不出屏"（我们的优化，覆盖用户设置）----------
# 所有"恢复默认"的落点都调这个函数：MTT / Zako 配置统一写成 count=0 + friendlyname=default。
# 只动这两个字段，分辨率/刷新率/EDID 等其它设置全部保留。
# 设计：平时装好/用完都默认不出屏，桌面干净；启动达芬奇时 Ensure-VddReady 临时改 count=1 出屏，
#       播完/退出再由清屏逻辑调本函数改回 0。形成"默认不出屏 → 按需出屏 → 用完恢复"闭环。
function Reset-VddDefaultNoMonitor {
    param([string]$ConfigPath)
    if (-not $ConfigPath -or -not (Test-Path $ConfigPath)) { return $false }
    try {
        $changed = $false
        $cur = Get-XmlValue -path $ConfigPath -tag 'count'
        if ("$cur" -ne '0') { Set-XmlValue -path $ConfigPath -tag 'count' -value '0' | Out-Null; $changed = $true }
        $fn = Get-XmlValue -path $ConfigPath -tag 'friendlyname'
        if ("$fn" -ne 'default') { Set-XmlValue -path $ConfigPath -tag 'friendlyname' -value 'default' | Out-Null; $changed = $true }
        return $true
    } catch { return $false }
}

# ---------- 紧急守卫（Ctrl+Shift+Alt+Q）----------
function Get-GuardPaths {
    $root = Get-ToolboxRoot
    return [pscustomobject]@{
        Root       = $root
        Script     = (Join-Path $root 'emergency.ps1')
        PidFile    = (Join-Path $root 'emergency-guard.pid')
        StopFile   = (Join-Path $root 'emergency-stop.flag')
        Log        = (Join-Path $root 'emergency-log.txt')
        ActiveFlag = (Join-Path $root 'launch-active.flag')
        ZakoFlag   = (Join-Path $root 'zako-active.flag')
        MttFlag    = (Join-Path $root 'mtt-active.flag')
        ExitGuardPid = (Join-Path $root 'exit-guard.pid')   # 退出守卫 PID，供"省心模式"成功后主动结束
        SessionGuardFlag = (Join-Path $root 'session-guards.flag')  # 本次启动会话拉起过守卫，按 ENTER 时据此自动收
        StreamModeFlag = (Join-Path $root 'stream-mode.flag')  # 单卡无头串流模式：置位后所有守卫/清屏一律不碰 Zako
    }
}

# 单卡无头串流模式标志：置位后任何清理/守卫都不动 Zako，避免打断 Sunshine 串流。
function Set-StreamMode { param([switch]$Off)
    $p = Get-GuardPaths
    if ($Off) { Remove-Item $p.StreamModeFlag -Force -ErrorAction SilentlyContinue }
    else { Set-Content -Path $p.StreamModeFlag -Value ('on ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) -Encoding ASCII }
}
function Test-StreamMode {
    $p = Get-GuardPaths
    return (Test-Path $p.StreamModeFlag)
}

function Get-EmergencyGuardPid {
    $p = Get-GuardPaths
    if (-not (Test-Path $p.PidFile)) { return $null }
    $v = (Get-Content $p.PidFile -Raw -ErrorAction SilentlyContinue).Trim()
    if ($v -notmatch '^\d+$') { return $null }
    $proc = Get-Process -Id ([int]$v) -ErrorAction SilentlyContinue
    if ($proc -and $proc.ProcessName -match 'powershell') { return [int]$v }
    return $null
}

function Start-EmergencyGuard {
    param([switch]$Persist)
    $p = Get-GuardPaths
    $existing = Get-EmergencyGuardPid
    if ($existing) { Info ('紧急守卫已在运行，PID=' + $existing); return $existing }
    if (-not (Test-Path $p.Script)) { Err '缺少 emergency.ps1，紧急守卫无法启动'; return $null }
    Remove-Item $p.StopFile -Force -ErrorAction SilentlyContinue
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path $psExe)) { $psExe = 'powershell.exe' }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $p.Script + '"'))
    if ($Persist) { $argList += '-Persist' }
    $proc = Start-Process -FilePath $psExe -ArgumentList $argList -WindowStyle Hidden -PassThru
    Set-Content -Path $p.PidFile -Value ([string]$proc.Id) -Encoding ASCII
    Ok ('紧急守卫已启动：Ctrl+Shift+Alt+Q 强制恢复（PID=' + $proc.Id + '）')
    return $proc.Id
}

function Stop-EmergencyGuard {
    $p = Get-GuardPaths
    $id = Get-EmergencyGuardPid
    Set-Content -Path $p.StopFile -Value 'stop' -Encoding ASCII
    if ($id) {
        $deadline = (Get-Date).AddSeconds(3)
        while ((Get-Date) -lt $deadline -and (Get-Process -Id $id -ErrorAction SilentlyContinue)) {
            Start-Sleep -Milliseconds 200
        }
        if (Get-Process -Id $id -ErrorAction SilentlyContinue) {
            Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item $p.StopFile -Force -ErrorAction SilentlyContinue
    Remove-Item $p.PidFile -Force -ErrorAction SilentlyContinue
    Ok '紧急守卫已停止'
}

# ---------- 工具箱根目录 ----------
function Get-ToolboxRoot {
    # common.ps1 在 <root>\lib\ 下
    return (Split-Path -Parent $PSScriptRoot)
}

# ---------- 守卫生命周期：会话结束自动收，避免白占资源 ----------
function Get-ExitGuardPid {
    $p = Get-GuardPaths
    if (-not (Test-Path $p.ExitGuardPid)) { return $null }
    $raw = (Get-Content $p.ExitGuardPid -Raw -ErrorAction SilentlyContinue).Trim()
    if ($raw -notmatch '^\d+$') { return $null }
    $proc = Get-Process -Id ([int]$raw) -ErrorAction SilentlyContinue
    if ($proc -and $proc.ProcessName -match 'powershell') { return [int]$raw }
    return $null
}

function Stop-OneGuardPid {
    param([int]$Id)
    if ($Id -le 0) { return $false }
    $proc = Get-Process -Id $Id -ErrorAction SilentlyContinue
    if (-not $proc -or $proc.ProcessName -notmatch 'powershell') { return $false }
    # 二次校验：命令行拿得到且确认不是我们的守卫 → 拒绝（防 PID 复用误杀）
    try {
        $cl = (Get-CimInstance Win32_Process -Filter ("ProcessId=" + $Id) -ErrorAction SilentlyContinue).CommandLine
        if ($cl -and $cl -notmatch 'vdd-exit-guard|emergency\.ps1') { return $false }
    } catch { }
    try { Stop-Process -Id $Id -Force -ErrorAction Stop; return $true } catch { return $false }
}

# 结束本次会话拉起的两个守卫（由 Pause-BeforeExit / 看门狗 / 菜单调用）
# 只认登记的 PID，且只结束命令行确认为守卫的进程，绝不误杀无关 powershell。
function Stop-OwnedGuards {
    param([switch]$Quiet)
    $p = Get-GuardPaths
    $stopped = @()

    $eg = Get-ExitGuardPid
    if ($eg -and (Stop-OneGuardPid -Id $eg)) { $stopped += ('退出守卫 PID=' + $eg) }
    Remove-Item $p.ExitGuardPid -Force -ErrorAction SilentlyContinue

    if (Get-EmergencyGuardPid) {
        try { Stop-EmergencyGuard; $stopped += '紧急守卫（热键）' } catch { }
    }
    if (-not $Quiet) {
        if ($stopped.Count) { Ok ('已自动结束守卫、释放资源：' + ($stopped -join '、')) }
        else { Info '没有需要结束的守卫' }
    }
    return $stopped
}

# =====================================================================
# 单卡无头串流模式（选项12）专用检测——全部只读，不改任何东西
# 场景：机器只有一张无物理接口的 NVIDIA 算卡、没有物理显示器，
#       用 Sunshine 的 Zako 虚拟屏 + Moonlight（平板/手机）串流来操作达芬奇。
# =====================================================================

# 找 Sunshine 安装目录（只读）。返回 Root/Exe/Version/ConfigDir/StatePath/ConfPath
function Get-SunshineInfo {
    $root = $null
    foreach ($cand in @(
            (Join-Path $env:ProgramFiles 'Sunshine'),
            (Join-Path ${env:ProgramFiles(x86)} 'Sunshine'),
            (Join-Path $env:ProgramData 'Sunshine'))) {
        if ($cand -and (Test-Path (Join-Path $cand 'Sunshine.exe'))) { $root = $cand; break }
    }
    if (-not $root) {
        foreach ($hive in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
                            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
            $it = Get-ItemProperty $hive -ErrorAction SilentlyContinue |
                  Where-Object { $_.DisplayName -match 'Sunshine' -and $_.InstallLocation } | Select-Object -First 1
            if ($it -and (Test-Path (Join-Path $it.InstallLocation 'Sunshine.exe'))) { $root = $it.InstallLocation; break }
        }
    }
    if (-not $root) { return $null }
    $exe = Join-Path $root 'Sunshine.exe'
    $ver = ''
    try { $ver = [string](Get-Item $exe).VersionInfo.FileVersion } catch {}
    $cfgDir = Join-Path $root 'config'
    if (-not (Test-Path $cfgDir)) { $cfgDir = Join-Path $env:ProgramData 'Sunshine\config' }
    return [pscustomobject]@{
        Root      = $root
        Exe       = $exe
        Version   = $ver
        ConfigDir = $cfgDir
        StatePath = (Join-Path $cfgDir 'sunshine_state.json')
        ConfPath  = (Join-Path $cfgDir 'sunshine.conf')
        LogPath   = (Join-Path $cfgDir 'sunshine.log')
        IsFoundation = ($ver -match '杂鱼|foundation|qiin')  # Foundation 分支才深度集成 Zako
    }
}

# 读 Sunshine 已配对的 Moonlight 客户端（只读，不碰证书内容）。
# 数据在 sunshine_state.json -> root.named_devices[] -> {name, cert}
function Get-SunshinePairedClients {
    $info = Get-SunshineInfo
    if (-not $info -or -not (Test-Path $info.StatePath)) { return @() }
    $out = @()
    try {
        $json = Get-Content $info.StatePath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        $nd = $json.root.named_devices
        if ($nd) {
            foreach ($c in @($nd)) {
                $out += [pscustomobject]@{
                    Name = [string]$c.name
                    HasCert = (-not [string]::IsNullOrWhiteSpace([string]$c.cert))
                }
            }
        }
    } catch { }
    return $out
}

# 判断 Sunshine 当前是否真的在串流（只读）。
# 依据：进程在 + 日志尾部最近的会话事件是"Starting"而非"Stopping/DISCONNECTED"。
# 比只看进程在不在可靠——Sunshine 常驻但没客户端连接时进程也在。
function Test-SunshineStreaming {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^sunshine' })
    if ($procs.Count -eq 0) { return [pscustomobject]@{ Streaming=$false; Reason='Sunshine 未运行'; Client='' } }
    $info = Get-SunshineInfo
    if (-not $info -or -not (Test-Path $info.LogPath)) {
        return [pscustomobject]@{ Streaming=$false; Reason='Sunshine 运行中，找不到日志无法确认会话'; Client='' }
    }
    $tail = @(Get-Content $info.LogPath -Tail 200 -ErrorAction SilentlyContinue)
    $lastEvent = ''
    $client = ''
    foreach ($line in $tail) {
        if ($line -match 'Starting streaming session') {
            $lastEvent = 'start'
            if ($line -match 'client_name=([^,\]]+)') { $client = $Matches[1].Trim() }
        } elseif ($line -match 'Stopping streaming session|CLIENT DISCONNECTED') {
            $lastEvent = 'stop'
        }
        if ($line -match 'client "([^"]+)"' -and -not $client) { $client = $Matches[1] }
    }
    if ($lastEvent -eq 'start') {
        return [pscustomobject]@{ Streaming=$true; Reason='日志显示有活动串流会话'; Client=$client }
    }
    return [pscustomobject]@{ Streaming=$false; Reason='Sunshine 运行中但无活动串流会话'; Client='' }
}

# 单卡无头拓扑：只有一张无物理接口的 NVIDIA 卡，且没有可用的物理显示器。
# 与双显卡 Test-TargetTopology 互斥——这是选项12 的硬件前提。
function Test-HeadlessTopology {
    $vcs = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
    $compute = @()
    $display = @()
    foreach ($vc in $vcs) {
        $name = [string]$vc.Name
        if ($name -match $script:VirtualAdapterPattern) { continue }
        $active = ($vc.CurrentHorizontalResolution -gt 0 -and $vc.CurrentVerticalResolution -gt 0)
        if ($name -match 'NVIDIA' -and -not $active) { $compute += $name }
        elseif ($active) { $display += $name }
    }
    $reasons = @()
    if ($compute.Count -eq 0) { $reasons += '没找到无物理接口的 NVIDIA 算卡' }
    if ($compute.Count -gt 1)  { $reasons += '检测到多张 NVIDIA 卡，本模式按单卡设计，请确认硬件' }
    if ($display.Count -gt 0)  { $reasons += '检测到物理显示器在线（' + ($display -join '、') + '）——有物理屏其实用 9/10 更好；本模式给无物理屏机器用' }
    $ready = ($compute.Count -eq 1 -and $display.Count -eq 0)
    if ($ready) { $reasons += '满足单卡无头结构：一张 NVIDIA 算卡，无物理显示器，靠串流操作' }
    return [pscustomobject]@{
        Ready=$ready; ComputeGpu=($compute | Select-Object -First 1); DisplayGpus=$display; Reasons=$reasons
    }
}

# Zako 是否真的绑到某张卡上（只读，三重证据）。
# BoundToCompute=$true 才算"真的绑上"：配置 friendlyname 命中目标卡，且（若有 monitor）屏在线。
function Get-ZakoBindingVerified {
    param([string]$TargetGpu = '')
    $cfg = Find-ZakoConfig
    if (-not $cfg) { return [pscustomobject]@{ Ok=$false; BoundToCompute=$false; FriendlyName=''; Reason='找不到 Zako 配置文件'; Config='' } }
    $fn = Get-XmlValue -path $cfg -tag 'friendlyname'
    $countVal = Get-XmlValue -path $cfg -tag 'count'
    $target = $TargetGpu
    if (-not $target) { $target = @(Get-ComputeGpu | Where-Object { $_.IsCompute } | Select-Object -First 1).Name }
    $bound = $false
    if ($fn -and $target -and ([string]$fn -match [regex]::Escape([string]$target))) { $bound = $true }
    $devs = @(Get-VirtualDevices | Where-Object { $_.Kind -eq 'Zako' })
    $mons = @(Get-VirtualMonitors | Where-Object { $_.Kind -eq 'Zako' -and $_.Status -eq 'OK' })
    $reason = if ($bound) { '配置 friendlyname 已指向算卡' } else { '配置 friendlyname 未指向算卡（当前=' + $(if ($fn) { $fn } else { '未设' }) + '）' }
    return [pscustomobject]@{
        Ok=$true; BoundToCompute=$bound; FriendlyName=$fn; TargetGpu=$target; Count=$countVal
        DeviceOnline=($devs.Count -gt 0); MonitorOnline=($mons.Count -gt 0); Reason=$reason; Config=$cfg
    }
}
