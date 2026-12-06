# window.ps1 - 达芬奇窗口归位库（选项 2/3/9 共用）
# 目的：DisplaySwitch /extend 只是把物理屏接回来，不会自动把已打开的窗口搬过去。
#       本库用 Win32 SetWindowPos 直接把达芬奇窗口搬到物理屏，不依赖键盘焦点、不改 GL context。
# 物理屏识别（不靠主/副屏猜）：
#   1) EnumDisplayDevices 取每块屏的适配器描述，含 Virtual/Zako/MTT/VDD 等 = 虚拟屏；
#   2) 差集校验：/external 时只剩虚拟屏，记下设备名；/extend 后新出现的 = 物理屏。
# 时序安全：只在达芬奇项目管理器加载完成、GL context 固化之后调用（launch.ps1 收尾）。

if (-not ('WmRelocNative' -as [type])) {
    $wmSrc = @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public class WmRelocNative {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    public delegate bool EnumMonitorProc(IntPtr hMonitor, IntPtr hdcMonitor,
        ref RECT lprcMonitor, IntPtr dwData);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct MONITORINFOEX {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public int dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string szDevice;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAY_DEVICE {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string DeviceKey;
    }

    [DllImport("user32.dll")] public static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip,
        EnumMonitorProc cb, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool GetMonitorInfo(IntPtr hMon,
        ref MONITORINFOEX mi);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool EnumDisplayDevices(string device,
        uint index, ref DISPLAY_DEVICE dd, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "EnumDisplayDevicesW")]
    public static extern bool EnumDisplayDevicesPtr(IntPtr device, uint index, ref DISPLAY_DEVICE dd, uint flags);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr data);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd,
        StringBuilder text, int count);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after,
        int X, int Y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);

    public const uint MONITOR_DEFAULTTONEAREST = 0x00000002;
    public const uint SWP_NOZORDER   = 0x0004;
    public const uint SWP_SHOWWINDOW = 0x0040;
    public const int SW_RESTORE = 9;
}
'@
    Add-Type -TypeDefinition $wmSrc -Language CSharp -ErrorAction Stop
}

# 虚拟屏识别特征：EDID 硬件 ID 里带这些 = 虚拟监视器；真实物理屏是 MONITOR\CGC2182 这类真实型号
$script:WmVirtualMonitorPattern = 'MTT|ZAKO|VDD|IDDCX|MIKE|VIRTUAL|USERMODE|UMDF|GENERIC'
$script:WmVirtualAdapterPattern = 'Virtual|VDD|Zako|IddCx|Mike|GameViewer|ToDesk|Sunlogin|AnyDesk|RustDesk|Honor|Miracast|Mirror|PARSEC|RTX'

function Get-WmMonitors {
    # 每块屏：先拿设备名(\\.\DISPLAYn)，再按设备名查它的监视器 EDID 硬件 ID。
    # 真实物理屏 ID 形如 MONITOR\CGC2182\{...}；虚拟屏含 MTT/ZAKO/IDDCX 等。
    # 注意：EnumDisplayDevices($null, i) 在本机返回空，必须用 IntPtr.Zero 重载枚举适配器。
    $adapterByDevice = @{}
    for ($i = 0; $i -lt 32; $i++) {
        $dd = New-Object 'WmRelocNative+DISPLAY_DEVICE'
        $dd.cb = [Runtime.InteropServices.Marshal]::SizeOf([type]'WmRelocNative+DISPLAY_DEVICE')
        if (-not [WmRelocNative]::EnumDisplayDevicesPtr([IntPtr]::Zero, [uint32]$i, [ref]$dd, 0)) { break }
        if ($dd.DeviceName) { $adapterByDevice[$dd.DeviceName] = [string]$dd.DeviceString }
    }
    $script:WmAdapterByDevice = $adapterByDevice

    $list = New-Object System.Collections.ArrayList
    $cb = [WmRelocNative+EnumMonitorProc]{
        param($hMonitor, $hdc, $rc, $dw)
        $mi = New-Object 'WmRelocNative+MONITORINFOEX'
        $mi.cbSize = [Runtime.InteropServices.Marshal]::SizeOf([type]'WmRelocNative+MONITORINFOEX')
        if ([WmRelocNative]::GetMonitorInfo($hMonitor, [ref]$mi)) {
            $dev = [string]$mi.szDevice
            $monId = ''
            $monName = ''
            $mdd = New-Object 'WmRelocNative+DISPLAY_DEVICE'
            $mdd.cb = [Runtime.InteropServices.Marshal]::SizeOf([type]'WmRelocNative+DISPLAY_DEVICE')
            if ([WmRelocNative]::EnumDisplayDevices($dev, 0, [ref]$mdd, 0)) {
                $monId = [string]$mdd.DeviceID
                $monName = [string]$mdd.DeviceString
            }
            $adapter = ''
            if ($script:WmAdapterByDevice -and $script:WmAdapterByDevice.ContainsKey($dev)) {
                $adapter = [string]$script:WmAdapterByDevice[$dev]
            }
            # 判据1(主)：监视器 EDID 硬件 ID 含虚拟特征；判据2：适配器描述含虚拟特征
            $isVirtual = ($monId -match $script:WmVirtualMonitorPattern) -or ($adapter -match $script:WmVirtualAdapterPattern)
            [void]$list.Add([pscustomobject]@{
                Handle    = $hMonitor
                Device    = $dev
                Adapter   = $adapter
                MonitorId = $monId
                MonitorName = $monName
                IsVirtual = $isVirtual
                Primary   = (($mi.dwFlags -band 1) -ne 0)
                WorkX     = $mi.rcWork.Left
                WorkY     = $mi.rcWork.Top
                WorkW     = $mi.rcWork.Right - $mi.rcWork.Left
                WorkH     = $mi.rcWork.Bottom - $mi.rcWork.Top
                MonX      = $mi.rcMonitor.Left
                MonY      = $mi.rcMonitor.Top
                MonW      = $mi.rcMonitor.Right - $mi.rcMonitor.Left
                MonH      = $mi.rcMonitor.Bottom - $mi.rcMonitor.Top
            })
        }
        return $true
    }
    [void][WmRelocNative]::EnumDisplayMonitors([IntPtr]::Zero, [IntPtr]::Zero, $cb, [IntPtr]::Zero)
    return @($list)
}

function Get-WmWindows {
    param([string]$ProcessName = 'Resolve')
    $pids = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | ForEach-Object { [uint32]$_.Id })
    if ($pids.Count -eq 0) { return @() }
    $script:WmTargetPids = $pids
    $list = New-Object System.Collections.ArrayList
    $cb = [WmRelocNative+EnumWindowsProc]{
        param($hWnd, $lParam)
        if (-not [WmRelocNative]::IsWindowVisible($hWnd)) { return $true }
        $pidOut = [uint32]0
        [void][WmRelocNative]::GetWindowThreadProcessId($hWnd, [ref]$pidOut)
        if ($script:WmTargetPids -notcontains $pidOut) { return $true }
        $sb = New-Object System.Text.StringBuilder 512
        [void][WmRelocNative]::GetWindowText($hWnd, $sb, 512)
        $r = New-Object 'WmRelocNative+RECT'
        [void][WmRelocNative]::GetWindowRect($hWnd, [ref]$r)
        $monH = [WmRelocNative]::MonitorFromWindow($hWnd, [WmRelocNative]::MONITOR_DEFAULTTONEAREST)
        [void]$list.Add([pscustomobject]@{
            Handle    = $hWnd
            Pid       = $pidOut
            Title     = $sb.ToString()
            X         = $r.Left
            Y         = $r.Top
            W         = $r.Right - $r.Left
            H         = $r.Bottom - $r.Top
            MonitorH  = $monH
            Maximized = [WmRelocNative]::IsZoomed($hWnd)
            Minimized = [WmRelocNative]::IsIconic($hWnd)
        })
        return $true
    }
    [void][WmRelocNative]::EnumWindows($cb, [IntPtr]::Zero)
    return @($list)
}

function Get-WmMonitorByHandle {
    param([IntPtr]$h)
    foreach ($m in (Get-WmMonitors)) { if ($m.Handle -eq $h) { return $m } }
    return $null
}

# 选目标物理屏：
# 主判据 = 监视器 EDID 硬件 ID / 适配器描述（IsVirtual），这是最可靠的，绝不动它；
# 辅判据 = /external 时记下的设备名差集，仅在主判据认不出任何物理屏时才启用，
#          且排除时只排除"当前仍被判为虚拟屏"的设备，避免设备重新编号后误伤物理屏。
function Select-WmPhysicalMonitor {
    param([string[]]$ExcludeDevices = @())
    $mons = @(Get-WmMonitors)
    if ($mons.Count -eq 0) { return $null }

    # 第一优先：EDID/适配器判据认出的物理屏（完全不碰差集，最稳）
    $byEdid = @($mons | Where-Object { -not $_.IsVirtual })
    if ($byEdid.Count -gt 0) {
        $ordered = @($byEdid | Sort-Object @{ Expression = { $_.Primary }; Ascending = $true }, @{ Expression = { $_.WorkX }; Ascending = $true })
        return $ordered[0]
    }

    # 第二优先：主判据把所有屏都判成虚拟了（罕见），才用差集。
    # 只排除"当前仍判为虚拟"且出现在 /external 列表里的设备，避免误伤刚恢复的物理屏。
    $phys = @($mons | Where-Object { $_.IsVirtual -and $_.Device -in $ExcludeDevices })
    $cands = @($mons | Where-Object { $_.Device -notin $phys.Device })
    if ($cands.Count -eq 0) { $cands = $mons }
    $ordered = @($cands | Sort-Object @{ Expression = { $_.Primary }; Ascending = $true }, @{ Expression = { $_.WorkX }; Ascending = $true })
    return $ordered[0]
}

# 搬达芬奇所有可见窗口到物理屏；返回结构化结果，不抛堆栈
function Move-WmWindowsToPhysical {
    param([string]$ProcessName = 'Resolve', [string[]]$ExcludeDevices = @())
    try {
        $mons = @(Get-WmMonitors)
        $dst = Select-WmPhysicalMonitor -ExcludeDevices $ExcludeDevices
        if (-not $dst) {
            return [pscustomobject]@{ Ok=$false; Moved=0; Total=0; Reason='没识别出物理屏'; Monitor=''; Windows=@() }
        }
        $wins = @(Get-WmWindows -ProcessName $ProcessName)
        $monByH = @{}
        foreach ($m in $mons) { $monByH[[string]$m.Handle] = $m }

        # 已经在物理屏的窗口不动，避免无谓刷新
        $onTarget = @($wins | Where-Object { $monByH.ContainsKey([string]$_.MonitorH) -and $monByH[[string]$_.MonitorH].Device -eq $dst.Device })
        $toMove  = @($wins | Where-Object { -not ($monByH.ContainsKey([string]$_.MonitorH) -and $monByH[[string]$_.MonitorH].Device -eq $dst.Device) })

        $moved = 0
        $movedTitles = @()
        foreach ($w in $toMove) {
            $h = $w.Handle
            if ($w.Minimized) { [void][WmRelocNative]::ShowWindow($h, [WmRelocNative]::SW_RESTORE); Start-Sleep -Milliseconds 120 }
            if ($w.Maximized) { [void][WmRelocNative]::ShowWindow($h, [WmRelocNative]::SW_RESTORE); Start-Sleep -Milliseconds 120 }
            $ww = [Math]::Min($w.W, $dst.WorkW)
            $hh = [Math]::Min($w.H, $dst.WorkH)
            if ($ww -le 0) { $ww = $dst.WorkW }
            if ($hh -le 0) { $hh = $dst.WorkH }
            $nx = $dst.WorkX + [int](($dst.WorkW - $ww) / 2)
            $ny = $dst.WorkY + [int](($dst.WorkH - $hh) / 2)
            [void][WmRelocNative]::SetWindowPos($h, [IntPtr]::Zero, $nx, $ny, $ww, $hh,
                ([WmRelocNative]::SWP_NOZORDER -bor [WmRelocNative]::SWP_SHOWWINDOW))
            Start-Sleep -Milliseconds 200
            $mh2 = [WmRelocNative]::MonitorFromWindow($h, [WmRelocNative]::MONITOR_DEFAULTTONEAREST)
            $m2 = $null
            foreach ($m in $mons) { if ($m.Handle -eq $mh2) { $m2 = $m; break } }
            if ($m2 -and $m2.Device -eq $dst.Device) { $moved++; $movedTitles += $w.Title }
        }
        return [pscustomobject]@{
            Ok       = ($wins.Count -gt 0 -and $toMove.Count -eq $moved)
            Moved    = $moved
            Total    = $wins.Count
            Already  = $onTarget.Count
            Reason   = ''
            Monitor  = $dst.Device
            Adapter  = $dst.Adapter
            Titles   = $movedTitles
        }
    } catch {
        return [pscustomobject]@{ Ok=$false; Moved=0; Total=0; Reason=$_.Exception.Message; Monitor=''; Windows=@() }
    }
}

# 只读状态报告（给用户核对用）
function Show-WmStatus {
    param([string]$ProcessName = 'Resolve')
    Write-Host '=== 显示器 ===' -ForegroundColor Cyan
    foreach ($m in (Get-WmMonitors)) {
        Write-Host ("  {0}  primary={1} virtual={2} adapter={3}" -f $m.Device, $m.Primary, $m.IsVirtual, $m.Adapter)
        Write-Host ("      work=({0},{1}) {2}x{3}" -f $m.WorkX, $m.WorkY, $m.WorkW, $m.WorkH)
    }
    Write-Host ("=== 窗口 [{0}] ===" -f $ProcessName) -ForegroundColor Cyan
    $wins = @(Get-WmWindows -ProcessName $ProcessName)
    if ($wins.Count -eq 0) { Write-Host '  NONE' -ForegroundColor DarkYellow }
    foreach ($w in $wins) {
        $m = Get-WmMonitorByHandle $w.MonitorH
        Write-Host ("  '{0}'  on {1}" -f $w.Title, $(if ($m) { $m.Device + ' (' + $m.Adapter + ')' } else { '<unmapped>' }))
    }
}
