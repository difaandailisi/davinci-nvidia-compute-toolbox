# guard-host.ps1 - 守卫生命周期统一管理：退出时自动收掉守卫，避免白占资源
# 解决用户提的两个场景：
#   1) 选项任务结束后按 ENTER（Pause-BeforeExit）→ 自动结束本次会话拉起的守卫；
#   2) 用户直接点 CMD 窗口的 X 强关 → 父进程没了，看门狗用内核 WaitForExit 感知并结束守卫。
# 原则：
#   - 只结束"本工具箱登记的守卫"（PID 文件里的 PID + 命令行校验），绝不误杀别的 powershell；
#   - 看门狗自身零 CPU（WaitForExit 内核等待），宿主还活着时它一直睡。

. (Join-Path $PSScriptRoot 'common.ps1')
# Stop-OwnedGuards / Get-ExitGuardPid / Stop-OnePid 已定义在 common.ps1
# （Pause-BeforeExit 要直接调用，避免两个库互相 dot-source 递归）。

# 启动看门狗：等宿主进程退出后自动收守卫。零 CPU（WaitForExit）。
# 由 launch.ps1 / auto.ps1 / quick.ps1 在拉起守卫后调用一次；重复调用会自动去重。
function Start-GuardWatchdog {
    param([int]$HostPid = $PID)
    $p = Get-GuardPaths
    $watchLog = Join-Path $p.Root 'guard-watchdog.log'
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path $psExe)) { $psExe = 'powershell.exe' }
    $hostProc = Get-Process -Id $HostPid -ErrorAction SilentlyContinue
    if (-not $hostProc) { return }

    # 去重（防套娃）：先看 pid 文件里的看门狗是否还活着且确是我们自己的脚本。
    # 活着 → 直接复用，不再启动第二个；这样无论调多少次，看门狗永远最多只有一个。
    $watchPidFile = Join-Path $p.Root 'guard-watchdog.pid'
    if (Test-Path $watchPidFile) {
        $oldPid = (Get-Content $watchPidFile -Raw -ErrorAction SilentlyContinue).Trim()
        if ($oldPid -match '^\d+$') {
            $oldProc = Get-Process -Id ([int]$oldPid) -ErrorAction SilentlyContinue
            if ($oldProc -and $oldProc.ProcessName -match 'powershell') {
                try {
                    $oldCl = (Get-CimInstance Win32_Process -Filter ('ProcessId=' + $oldPid) -ErrorAction SilentlyContinue).CommandLine
                    if (-not $oldCl -or $oldCl -match 'guard-watchdog\.ps1') {
                        return [int]$oldPid   # 已有存活看门狗，复用，杜绝叠加
                    }
                } catch { return [int]$oldPid }
            }
        }
    }

    # 传宿主 PID；看门狗用 .NET Process 对象 WaitForExit 内核等待，宿主没了立刻醒来收守卫
    $argList = @('-NoProfile','-ExecutionPolicy','Bypass','-File',
                 ('"' + (Join-Path $PSScriptRoot 'guard-watchdog.ps1') + '"'),
                 '-HostPid', ([string]$HostPid))
    $proc = Start-Process -FilePath $psExe -ArgumentList $argList -WindowStyle Hidden -PassThru
    Set-Content -Path $watchPidFile -Value ([string]$proc.Id) -Encoding ASCII
    try { Add-Content -Path $watchLog -Value ('[' + (Get-Date -Format 'HH:mm:ss') + '] 看门狗启动 PID=' + $proc.Id + ' 宿主PID=' + $HostPid) -Encoding UTF8 } catch {}
    return $proc.Id
}
