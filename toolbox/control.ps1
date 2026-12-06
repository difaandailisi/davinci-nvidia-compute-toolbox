# control.ps1 - 启用/禁用虚拟显示设备（MTT VDD / Zako）
# 只操作 ROOT\DISPLAY 下的虚拟设备节点，绝不碰物理显卡和第三方服务。
# 动作前记录状态到日志，可查可回滚。

. (Join-Path $PSScriptRoot 'lib\common.ps1')

$logFile = Join-Path (Get-ToolboxRoot) 'control-log.txt'
function Log-Action {
    param([string]$action, [string]$detail)
    $line = '[' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '] ' + $action + ' :: ' + $detail
    Add-Content -Path $logFile -Value $line -Encoding UTF8
    Info $line
}

# 对某个虚拟设备执行 启用/禁用
function Set-VirtualDeviceState {
    param([string]$kind, [string]$target, [switch]$Enable)
    $devs = @(Get-VirtualDevices | Where-Object { $_.Kind -eq $kind })
    if ($devs.Count -eq 0) { Err ('没找到 ' + $kind + ' 虚拟设备'); return $false }

    # target: 'all' 或具体 InstanceId
    $selected = if ($target -eq 'all') { $devs } else { $devs | Where-Object { $_.InstanceId -eq $target } }
    if (-not $selected) { Err ('找不到指定设备：' + $target); return $false }

    foreach ($d in $selected) {
        $verb = if ($Enable) { 'Enable-PnpDevice' } else { 'Disable-PnpDevice' }
        $result = Invoke-Safe ($verb + ' ' + $d.Name) {
            & $verb -InstanceId $d.InstanceId -Confirm:$False -ErrorAction Stop
            return $true
        }
        if ($result) {
            $word = if ($Enable) { '启用' } else { '禁用' }
            Ok ($word + '成功：' + $d.Name)
            Log-Action -action $word -detail ($d.Kind + ' / ' + $d.Name + ' / ' + $d.InstanceId)
        }
    }
    Start-Sleep -Seconds 2
    return $true
}

# 打印当前虚拟设备状态（操作后复核）
function Show-VirtualState {
    HR
    Say '当前虚拟设备状态：'
    $devs = @(Get-VirtualDevices)
    if ($devs.Count -eq 0) { Warn '无虚拟设备' }
    foreach ($d in $devs) {
        $state = if ($d.Enabled) { '已启用' } else { '已禁用 (Problem=' + $d.Problem + ')' }
        Info ($d.Kind + ' / ' + $d.Name + ' -> ' + $state)
    }
    HR
}

# ---------- 交互式菜单 ----------
function Invoke-ControlMenu {
    while ($true) {
        HR
        Say '虚拟屏 启用 / 禁用 管理'
        Show-VirtualState
        Say '  1. 启用所有虚拟屏（MTT + Zako）'
        Say '  2. 禁用所有虚拟屏'
        Say '  3. 只启用 MTT VDD'
        Say '  4. 只禁用 MTT VDD'
        Say '  5. 只启用 Zako'
        Say '  6. 只禁用 Zako'
        Say '  0. 返回上级'
        $c = Read-Host '  请选择'
        if (-not (Test-IsAdmin)) { Warn '需要管理员权限，请退出后用管理员重开' ; Pause-BeforeExit; continue }
        switch ($c) {
            '1' { Set-VirtualDeviceState -kind 'MTT'  -target all -Enable | Out-Null
                  Set-VirtualDeviceState -kind 'Zako' -target all -Enable | Out-Null }
            '2' { Set-VirtualDeviceState -kind 'MTT'  -target all | Out-Null
                  Set-VirtualDeviceState -kind 'Zako' -target all | Out-Null }
            '3' { Set-VirtualDeviceState -kind 'MTT'  -target all -Enable | Out-Null }
            '4' { Set-VirtualDeviceState -kind 'MTT'  -target all | Out-Null }
            '5' { Set-VirtualDeviceState -kind 'Zako' -target all -Enable | Out-Null }
            '6' { Set-VirtualDeviceState -kind 'Zako' -target all | Out-Null }
            '0' { return }
            default { Warn '无效选择' }
        }
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ControlMenu
}
