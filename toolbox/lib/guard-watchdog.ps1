# guard-watchdog.ps1 - 看门狗：宿主进程（CMD/工具箱 PowerShell）一消失就自动结束守卫
# 用户点 CMD 窗口的 X 强关时，PowerShell 来不及执行清理代码，守卫会变成孤儿进程继续占资源。
# 本看门狗用 .NET Process.WaitForExit() 内核等待宿主，宿主没了立刻醒来收掉守卫，然后自己退出。
# 宿主还活着时它一直睡，CPU≈0。
param([Parameter(Mandatory=$true)][int]$HostPid)

. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'guard-host.ps1')

$watchLog = Join-Path (Get-ToolboxRoot) 'guard-watchdog.log'
function WLog { param([string]$m) try { Add-Content -Path $watchLog -Value ('[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m) -Encoding UTF8 } catch {} }

WLog ('看门狗就绪，等宿主 PID=' + $HostPid + ' 退出')
$host = Get-Process -Id $HostPid -ErrorAction SilentlyContinue
if ($host) {
    try { $host.WaitForExit() } catch { WLog ('WaitForExit 异常：' + $_.Exception.Message) }
}
WLog '宿主已退出，开始结束守卫'
Stop-OwnedGuards -Quiet | Out-Null
# 自退前删掉自己的 pid 文件，避免残留；下次启动会干净地新建（全程只有这一个看门狗，无循环、无套娃）
try { Remove-Item (Join-Path (Get-ToolboxRoot) 'guard-watchdog.pid') -Force -ErrorAction SilentlyContinue } catch {}
WLog '守卫清理完成，看门狗退出（线性流程：等宿主→收守卫→自退，无循环）'
