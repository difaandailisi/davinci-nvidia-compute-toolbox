# emergency.ps1 - 全局紧急快捷键守卫：Ctrl + Shift + Alt + Q
# 用途：卡死 / 黑屏不肯恢复时，一键 杀达芬奇 + 恢复正常屏 + （Zako）销毁虚拟屏。
# 绝不禁用 VDD 驱动本身——本机曾因禁用虚拟显示驱动导致系统卡死。
# 用法：由 menu.ps1 启动（隐藏窗口），或 emergency.ps1 -RecoverNow 直接执行一次恢复。

param(
    [switch]$RecoverNow,   # 立即执行一次恢复（给 bat / 菜单直接调用）
    [switch]$Persist       # 不因"达芬奇未运行"自动退出（菜单手动启动守卫时用）
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')

$p = Get-GuardPaths
Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue

function Write-EmLog {
    param([string]$msg)
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $msg
    try { Add-Content -Path $p.Log -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
    Write-Host $line
}

function Show-RecoverNotice {
    param([string]$text)
    try {
        $form = New-Object System.Windows.Forms.Form
        $form.FormBorderStyle = 'None'
        $form.StartPosition = 'CenterScreen'
        $form.TopMost = $true
        $form.BackColor = [System.Drawing.Color]::FromArgb(24, 30, 38)
        $form.Size = New-Object System.Drawing.Size(760, 160)
        $lbl = New-Object System.Windows.Forms.Label
        $lbl.Text = $text
        $lbl.ForeColor = [System.Drawing.Color]::White
        $lbl.Font = New-Object System.Drawing.Font('Microsoft YaHei', 15, [System.Drawing.FontStyle]::Bold)
        $lbl.Dock = 'Fill'
        $lbl.TextAlign = 'MiddleCenter'
        $form.Controls.Add($lbl)
        $form.Show()
        $deadline = (Get-Date).AddSeconds(4)
        while ((Get-Date) -lt $deadline) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 100
        }
        $form.Close()
    } catch {}
}

function Invoke-EmergencyRecover {
    Write-EmLog '=== HOTKEY EMERGENCY RECOVER START ==='

    # 1) 杀达芬奇（只杀 Resolve 进程，不碰系统其它进程）
    $targets = @(Get-Process -ErrorAction SilentlyContinue |
                 Where-Object { $_.ProcessName -match '^(Resolve|DaVinciResolve)$' })
    if ($targets.Count -eq 0) { Write-EmLog 'Resolve 进程不存在（可能已经退出）' }
    foreach ($proc in $targets) {
        try {
            Stop-Process -Id $proc.Id -Force -ErrorAction Stop
            Write-EmLog ('已强制结束 Resolve PID=' + $proc.Id)
        } catch {
            Write-EmLog ('结束 Resolve 失败 PID=' + $proc.Id + ' :: ' + $_.Exception.Message)
        }
    }

    # 2) 恢复正常桌面（退出"仅虚拟屏"模式）
    try {
        $ds = Join-Path $env:WINDIR 'System32\DisplaySwitch.exe'
        & $ds /extend
        Write-EmLog '已执行 DisplaySwitch /extend（恢复物理屏）'
    } catch {
        Write-EmLog ('DisplaySwitch /extend 失败 :: ' + $_.Exception.Message)
    }

    # 3) Zako 路线：只有真在串流时才不拆它的虚拟屏；MTT VDD 不动驱动。
    #    Sunshine 是常驻服务，进程在≠串流中——用 Test-SunshineStreaming 读日志判真会话，
    #    否则会出现"按了紧急恢复、物理屏回来了，但虚拟屏残留占用"。
    #    单卡无头串流模式（stream-mode.flag）：无条件不碰 Zako。
    $sunInfo = Test-SunshineStreaming
    $streamLocked = Test-StreamMode
    $zakoSkipped = $false
    if (Test-Path $p.ZakoFlag) {
        if ($streamLocked -or [bool]$sunInfo.Streaming) {
            $zakoSkipped = $true
            Write-EmLog ('串流保护锁定（stream-mode=' + $streamLocked + ', 活动串流=' + $sunInfo.Streaming + '）：跳过 Zako DESTROYMONITOR，避免中断串流（标志保留）')
        } else {
            Write-EmLog ('Sunshine 无活动串流会话（' + $sunInfo.Reason + '）：安全销毁 Zako 虚拟屏')
            $py = Find-PythonExe
            $tool = Join-Path $p.Root 'lib\zako-ctl.py'
            if ($py -and (Test-Path $tool)) {
                try {
                    $out = & $py $tool DESTROYMONITOR 2>&1
                    Write-EmLog ('Zako DESTROYMONITOR :: ' + ($out | Out-String).Trim())
                } catch {
                    Write-EmLog ('Zako DESTROYMONITOR 失败 :: ' + $_.Exception.Message)
                }
            } else {
                Write-EmLog 'Zako 标志存在但找不到 Python / 控制脚本，跳过销毁虚拟屏'
            }
            Remove-Item $p.ZakoFlag -Force -ErrorAction SilentlyContinue
        }
    }

    # 3b) MTT 路线：紧急恢复时也禁用本次接管的 MTT 虚拟屏（菜单4同款安全操作，
    #     绝不动驱动本身）。禁用是幂等的——退出守卫醒来发现 flag 不在会直接退出，不重复。
    if (Test-Path $p.MttFlag) {
        $mttRaw = ''
        try { $mttRaw = (Get-Content $p.MttFlag -Raw -ErrorAction SilentlyContinue).Trim() } catch {}
        $mttDev = ''
        if ($mttRaw -match 'DEV=(.+)$') { $mttDev = $Matches[1].Trim() }
        if (-not $mttDev) {
            $mtt = @(Get-VirtualDevices | Where-Object { $_.Kind -eq 'MTT' -and $_.Enabled })
            if ($mtt.Count -eq 1) { $mttDev = $mtt[0].InstanceId }
        }
        if ($mttDev) {
            try { Disable-PnpDevice -InstanceId $mttDev -Confirm:$False -ErrorAction Stop; Write-EmLog ('已禁用 MTT 虚拟屏：' + $mttDev) }
            catch { Write-EmLog ('禁用 MTT 虚拟屏失败：' + $_.Exception.Message) }
        } else { Write-EmLog 'MTT 标志存在但找不到设备实例，跳过禁用' }
        Remove-Item $p.MttFlag -Force -ErrorAction SilentlyContinue
    }

    # 4) 清理标志，让守卫/下次启动回到干净状态
    Remove-Item $p.ActiveFlag -Force -ErrorAction SilentlyContinue
    Remove-Item $p.StopFile -Force -ErrorAction SilentlyContinue
    Remove-Item $p.PidFile -Force -ErrorAction SilentlyContinue

    try { [System.Media.SystemSounds]::Beep.Play() } catch {}
    $noticeText = '紧急恢复完成：达芬奇已关闭，物理屏已恢复。未保存的工程修改可能丢失。'
    if ($zakoSkipped) { $noticeText += "`nSunshine 正在串流，Zako 虚拟屏未动。" }
    Show-RecoverNotice $noticeText
    Write-EmLog '=== RECOVER DONE ==='
}

if ($RecoverNow) {
    Invoke-EmergencyRecover
    exit 0
}

# ---------- 注册全局热键 Ctrl+Shift+Alt+Q ----------
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HotkeyNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct MSG {
        public IntPtr hwnd;
        public uint message;
        public IntPtr wParam;
        public IntPtr lParam;
        public uint time;
        public POINT pt;
    }
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll", SetLastError=true)]
    public static extern bool PeekMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax, uint wRemoveMsg);
    public const uint WM_HOTKEY = 0x0312;
    public const uint PM_REMOVE = 0x0001;
    public const uint MOD_ALT = 0x0001;
    public const uint MOD_CONTROL = 0x0002;
    public const uint MOD_SHIFT = 0x0004;
}
'@ -ErrorAction Stop

$hotkeyId = 0x5151
$mods = [HotkeyNative]::MOD_CONTROL -bor [HotkeyNative]::MOD_SHIFT -bor [HotkeyNative]::MOD_ALT
$registered = [HotkeyNative]::RegisterHotKey([IntPtr]::Zero, $hotkeyId, $mods, [uint32]0x51)
if (-not $registered) {
    Write-EmLog '注册全局热键失败（可能被其它软件占用）。可双击"紧急恢复.bat"代替。'
} else {
    Write-EmLog '紧急守卫已就绪：Ctrl+Shift+Alt+Q = 杀达芬奇 + 恢复物理屏'
}

# 强制创建当前线程消息队列
[void][System.Windows.Forms.Application]::DoEvents()

$idleSince = $null
try {
    while ($true) {
        $msg = New-Object HotkeyNative+MSG
        $got = [HotkeyNative]::PeekMessage([ref]$msg, [IntPtr]::Zero, 0, 0, [HotkeyNative]::PM_REMOVE)
        if ($got -and $msg.message -eq [HotkeyNative]::WM_HOTKEY -and [int]$msg.wParam -eq $hotkeyId) {
            Write-EmLog '收到 Ctrl+Shift+Alt+Q'
            Invoke-EmergencyRecover
            break
        }

        if (Test-Path $p.StopFile) {
            Remove-Item $p.StopFile -Force -ErrorAction SilentlyContinue
            Write-EmLog '收到停止指令，守卫退出'
            break
        }

        if (-not $Persist) {
            $active = Test-Path $p.ActiveFlag
            $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -eq 'Resolve' }).Count -gt 0
            if (-not $active -and -not $running) {
                if (-not $idleSince) { $idleSince = Get-Date }
                elseif (((Get-Date) - $idleSince).TotalSeconds -gt 30) {
                    Write-EmLog '达芬奇已退出且无启动任务，守卫自动退出'
                    break
                }
            } else { $idleSince = $null }
        }

        Start-Sleep -Milliseconds 250
    }
} finally {
    if ($registered) { [void][HotkeyNative]::UnregisterHotKey([IntPtr]::Zero, $hotkeyId) }
    Remove-Item $p.PidFile -Force -ErrorAction SilentlyContinue
}
