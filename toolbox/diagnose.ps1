# diagnose.ps1 - 一键诊断报告（只读，不改任何系统状态）
# 把硬件拓扑、显卡型号/驱动、虚拟驱动、Sunshine、配对设备、Zako 绑卡、Python、实测耗时
# 打包成一个 txt 放在工具箱 logs\ 目录，并打印路径。排障时发这一份即可，不用来回问。
# 用法：diagnose.ps1 [-NoPause] [-Out <路径>]
param([switch]$NoPause, [string]$Out = '')

. (Join-Path $PSScriptRoot 'lib\common.ps1')
. (Join-Path $PSScriptRoot 'lib\timing.ps1')

$gp = Get-GuardPaths
$lines = New-Object System.Collections.Generic.List[string]
function Add([string]$s = '') { $lines.Add($s) }

Add '=============================================='
Add ' 达芬奇算力卡工具箱 · 诊断报告'
Add (' 生成时间：' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
Add '=============================================='
Add ''

Add '--- 权限 / 系统 ---'
Add (' 管理员权限：' + $(if (Test-IsAdmin) { '是' } else { '否（部分检测/动作会受限）' }))
Add (' OS：' + (Get-CimInstance Win32_OperatingSystem).Caption)
Add (' PowerShell：' + $PSVersionTable.PSVersion.ToString())
Add ''

Add '--- 显卡清单（Win32_VideoController 原始） ---'
$vcs = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
foreach ($vc in $vcs) {
    $nm = [string]$vc.Name
    if ($nm -match $script:VirtualAdapterPattern) { continue }
    $active = ($vc.CurrentHorizontalResolution -gt 0 -and $vc.CurrentVerticalResolution -gt 0)
    Add (' 型号：' + $nm + '  ' + $(if ($active) { '[有物理屏]' } else { '[无接口/算卡]' }))
    Add ('   驱动：' + $(if ($vc.DriverVersion) { $vc.DriverVersion } else { '未读到' }) + ' / ' + $(if ($vc.AdapterCompatibility) { $vc.AdapterCompatibility } else { '?' }))
    Add ('   分辨率：' + $(if ($active) { $vc.CurrentHorizontalResolution.ToString() + '×' + $vc.CurrentVerticalResolution } else { '无' }))
}
Add ''

Add '--- 硬件拓扑判定 ---'
$topo = Test-TargetTopology
Add (' 双显卡方案可用：' + $(if ($topo.Ready) { '是' } else { '否' }))
Add (' 显示卡：' + $(if ($topo.DisplayGpus.Count) { $topo.DisplayGpus -join ' | ' } else { '无' }))
Add (' 算力卡：' + $(if ($topo.ComputeGpus.Count) { $topo.ComputeGpus -join ' | ' } else { '无' }))
foreach ($r in @($topo.Reasons)) { Add ('  - ' + $r) }
Add ''

Add '--- 虚拟显示驱动 ---'
$devs = @(Get-VirtualDevices)
if ($devs.Count -eq 0) { Add ' 未检测到 MTT / Zako 驱动设备' }
foreach ($v in $devs) {
    Add (' [' + $v.Kind + '] 启用=' + $v.Device.Enabled + ' 实例=' + $v.Device.InstanceId)
}
$mons = @(Get-VirtualMonitors)
Add (' 已出屏 monitor：' + $(if ($mons.Count) { (($mons | ForEach-Object { $_.Kind + '/' + $_.Status }) -join '、') } else { '无' }))
Add ''

Add '--- 虚拟驱动绑定 ---'
$zb = Get-ZakoBindingVerified
Add (' Zako friendlyname：' + $(if ($zb.FriendlyName) { $zb.FriendlyName } else { '未设' }))
Add (' 是否绑到算卡：' + $(if ($zb.BoundToCompute) { '是' } else { '否' }))
Add (' 设备在线：' + $zb.DeviceOnline + ' / 屏在线：' + $zb.MonitorOnline)
Add ''

Add '--- Sunshine ---'
$si = Get-SunshineInfo
if (-not $si) { Add ' 未检测到 Sunshine 安装' }
else {
    Add (' 版本：' + $si.Version)
    Add (' Foundation 分支：' + $(if ($si.IsFoundation) { '是' } else { '否/未知' }))
    Add (' 状态文件：' + $(if (Test-Path $si.StatePath) { '存在' } else { '无' }))
    $clients = @(Get-SunshinePairedClients | Where-Object { $_.HasCert })
    Add (' 已配对设备：' + $(if ($clients.Count) { (($clients | ForEach-Object { $_.Name }) -join '、') } else { '无' }))
    $st = Test-SunshineStreaming
    Add (' 当前串流：' + $(if ($st.Streaming) { '是（' + $st.Client + '）' } else { '否' }))
}
Add ''

Add '--- Python（Zako 控制需要） ---'
$py = Find-PythonExe
if ($py) {
    $ver = & $py --version 2>&1
    Add (' 路径：' + $py)
    Add (' 版本：' + $ver)
    Add (' 自带：' + $(if ($py -match 'tools\\python') { '是' } else { '否（系统 Python）' }))
} else { Add ' 未找到 Python（Zako 路线不可用；MTT 不受影响）' }
Add ''

Add '--- 启动耗时固化 ---'
$t = Get-LaunchTiming
if ($t) {
    Add (' 实测基线：' + $t.measuredSeconds + ' 秒')
    Add (' 超时上限：' + $t.waitSeconds + ' 秒')
    Add (' 记录时间：' + $t.measuredAt)
    Add (' 判定：' + $t.verdict + ' / GL=' + $t.glDevice)
} else { Add ' 无固化数据（首次运行成功后会记录）' }
Add ''

Add '--- 启动历史 ---'
$hist = Join-Path $gp.Root 'launch-history.jsonl'
if (Test-Path $hist) {
    $rows = @(Get-Content $hist -Tail 10 -Encoding UTF8)
    Add (' 最近 ' + $rows.Count + ' 条：')
    foreach ($r in $rows) { Add ('  ' + $r) }
} else { Add ' 暂无历史' }
Add ''
Add '=============================================='
Add ' 报告结束'
Add '=============================================='

$text = ($lines -join "`r`n")
if (-not $Out) {
    $logDir = Join-Path $gp.Root 'logs'
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $Out = Join-Path $logDir ('diagnose-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.txt')
}
[System.IO.File]::WriteAllText($Out, $text, (New-Object System.Text.UTF8Encoding($false)))

Say '诊断报告已生成：'
Ok $Out
Info '把这份文件发给维护者即可，包含全部排障信息（不含敏感路径之外的隐私）。'
if (-not $NoPause) { Pause-BeforeExit }
