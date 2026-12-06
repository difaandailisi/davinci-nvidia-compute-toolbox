# zako.ps1 - Zako 虚拟屏控制：绑卡/解绑/出屏/撤屏/探针
# 通过 Python 调用 lib\zako-ctl.py（驱动 IOCTL 协议固定，GUID/IOCTL 码是通用的）。
# Python 路径动态探测，不写死。

. (Join-Path $PSScriptRoot 'lib\common.ps1')

$py     = Find-PythonExe
$pyTool = Join-Path (Get-ToolboxRoot) 'lib\zako-ctl.py'

function Invoke-Zako {
    param([string[]]$Args)
    if (-not $py) { Err '没找到 Python，无法控制 Zako。请安装 Python 或改用 MTT VDD'; return $null }
    if (-not (Test-Path $pyTool)) { Err ('找不到控制工具：' + $pyTool); return $null }
    $out = & $py $pyTool @Args 2>&1
    $text = ($out | Out-String)
    Write-Host $text
    return $text
}

# 绑算卡：SETGPU "算卡名" -> RELOAD_DRIVER -> CREATEMONITOR
function Zako-BindAndCreate {
    param([string]$gpuName, [string]$width, [string]$height)
    if (-not $gpuName) {
        $compute = @(Get-ComputeGpu | Where-Object { $_.IsCompute })
        if ($compute.Count -eq 0) { Err '没检测到算卡，请手动指定'; return }
        $gpuName = $compute[0].Name
    }
    Step 1 4 ('绑定 Zako 渲染到算卡：' + $gpuName)
    Invoke-Zako @('SETGPU', $gpuName) | Out-Null
    Step 2 4 '重载驱动'
    Invoke-Zako @('RELOAD_DRIVER') | Out-Null
    if ($width -and $height) {
        Step 3 4 ('设置虚拟屏分辨率 ' + $width + 'x' + $height)
        Zako-SetResolution -width $width -height $height
    } else { Info '分辨率：沿用配置（未改）' }
    Step 4 4 '创建虚拟显示器'
    Invoke-Zako @('CREATEMONITOR') | Out-Null
    Set-Content -Path (Get-GuardPaths).ZakoFlag -Value 'zako' -Encoding ASCII
    Ok '完成。用"检测"确认虚拟屏是否已出屏。'
    Info '卡死时按 Ctrl+Shift+Alt+Q，守卫会自动销毁这个虚拟屏并恢复物理屏。'
}

# 分辨率：写 Zako 配置 + 重载（配置里是 resolutions 节点，这里改宽高占位）
function Zako-SetResolution {
    param([string]$width, [string]$height)
    $cfg = Find-ZakoConfig
    if (-not $cfg) { Warn '没找到 Zako 配置，跳过分辨率设置'; return }
    # 备份
    $bak = $cfg + '.bak'
    if (-not (Test-Path $bak)) { Copy-Item $cfg $bak -Force }
    $c = Get-Content $cfg -Raw -Encoding UTF8
    # 常见 Zako 配置里分辨率写作 <resolution>1920x1080</resolution> 或 width/height 分开
    if ($c -match '<resolution>[^<]*</resolution>') {
        $c = $c -replace '<resolution>[^<]*</resolution>', ('<resolution>' + $width + 'x' + $height + '</resolution>')
    } elseif ($c -match '<width>[^<]*</width>') {
        $c = $c -replace '<width>[^<]*</width>', ('<width>' + $width + '</width>')
        $c = $c -replace '<height>[^<]*</height>', ('<height>' + $height + '</height>')
    } else {
        Warn '配置里没找到分辨率字段，手动改：' + $cfg
        return
    }
    [System.IO.File]::WriteAllText($cfg, $c, (New-Object System.Text.UTF8Encoding($false)))
    Ok ('分辨率已写入配置（备份：' + $bak + '），需 RELOAD_DRIVER 生效')
}

# 解绑：恢复默认不出屏（count=0 + friendlyname=default），交还 Sunshine
function Zako-Unbind {
    $cfg = Find-ZakoConfig
    if (-not $cfg) { Warn '没找到 Zako 配置'; return }
    $old = Get-XmlValue -path $cfg -tag 'friendlyname'
    $oldCount = Get-XmlValue -path $cfg -tag 'count'
    if (Reset-VddDefaultNoMonitor -ConfigPath $cfg) {
        Ok ('Zako 已恢复默认不出屏：count ' + $(if ($oldCount) { $oldCount } else { '未设' }) + ' -> 0，friendlyname ' + $old + ' -> default')
    }
    Invoke-Zako @('RELOAD_DRIVER') | Out-Null
    Remove-Item (Get-GuardPaths).ZakoFlag -Force -ErrorAction SilentlyContinue
}

# Sunshine 正在用 Zako 时，绑卡/销毁/解绑都会破坏它的串流状态；先拦一道
function Confirm-SunshineSafe {
    param([string]$action)
    $sun = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^sunshine' })
    if ($sun.Count -eq 0) { return $true }
    Warn ('检测到 Sunshine 正在运行，"' + $action + '" 可能中断串流。')
    return (Confirm '确定继续？')
}

# 一键交还给 Sunshine：拆掉我们创建的虚拟屏 + 解绑回 default + 清占用标志
function Zako-ReturnToSunshine {
    if (-not (Confirm-SunshineSafe '交还 Zako 给 Sunshine')) { return }
    Step 1 3 '销毁工具箱创建的虚拟显示器'
    Invoke-Zako @('DESTROYMONITOR') | Out-Null
    Step 2 3 '解绑 GPU，friendlyname 恢复 default'
    Zako-Unbind
    Step 3 3 '清除占用标志'
    Remove-Item (Get-GuardPaths).ZakoFlag -Force -ErrorAction SilentlyContinue
    Ok '已交还。现在可以启动 Sunshine 让它自己创建虚拟屏。'
}

function Invoke-ZakoMenu {
    while ($true) {
        HR
        Say 'Zako 虚拟屏控制'
        Info ('Python：' + $(if ($py) { $py } else { '未找到（Zako 功能不可用）' }))
        Info ('配置：'  + $(if (Find-ZakoConfig) { Find-ZakoConfig } else { '未找到' }))
        Say '  1. 探针 PING（测试控制通道是否正常）'
        Say '  2. 绑定算卡并创建虚拟屏'
        Say '  3. 销毁虚拟屏（DESTROYMONITOR）'
        Say '  4. 解绑 Zako 恢复默认（给 Sunshine 用）'
        Say '  5. 列出所有显示器'
        Say '  6. 交还 Sunshine（销毁虚拟屏 + 解绑恢复默认）← 用 Sunshine 前选这个'
        Say '  0. 返回上级'
        $c = Read-Host '  请选择'
        if (-not (Test-IsAdmin)) { Warn '需要管理员权限'; Pause-BeforeExit; continue }
        switch ($c) {
            '1' { Invoke-Zako @('PING') | Out-Null }
            '2' {
                if (-not (Confirm-SunshineSafe '绑定算卡并创建虚拟屏')) { continue }
                $gpu = (Get-ComputeGpu | Where-Object { $_.IsCompute } | Select-Object -First 1).Name
                Say ('检测到的算卡：' + $gpu)
                $g = Read-Host ('  确认算卡名（直接回车用上面这个）')
                if (-not $g) { $g = $gpu }
                $r = Get-PhysicalResolution
                if ($r) {
                    $want = Read-Host ('  虚拟屏分辨率，格式 宽x高（直接回车用物理屏 ' + $r.Width + 'x' + $r.Height + '）')
                    if (-not $want) { $want = ($r.Width.ToString() + 'x' + $r.Height.ToString()) }
                } else { $want = Read-Host '  虚拟屏分辨率，格式 宽x高' }
                $parts = $want -split 'x'
                if ($parts.Count -eq 2) { Zako-BindAndCreate -gpuName $g -width $parts[0] -height $parts[1] }
                else { Zako-BindAndCreate -gpuName $g }
            }
            '3' {
                if (-not (Confirm-SunshineSafe '销毁虚拟屏')) { continue }
                Invoke-Zako @('DESTROYMONITOR') | Out-Null
                Remove-Item (Get-GuardPaths).ZakoFlag -Force -ErrorAction SilentlyContinue
            }
            '4' { if (Confirm-SunshineSafe '解绑 Zako') { Zako-Unbind } }
            '5' { Invoke-Zako @('DISPLAY-LIST-ALL') | Out-Null }
            '6' { Zako-ReturnToSunshine }
            '0' { return }
            default { Warn '无效选择' }
        }
        Pause-BeforeExit
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-ZakoMenu
}
