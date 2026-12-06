# timing.ps1 - 达芬奇加载耗时「首次实测 + 之后固化」库
#
# 重要概念（别搞混）：
#   WaitSeconds 是超时上限，不是固定等待。脚本一旦在日志里看到
#   "Launching project manager" + 沉降完成，就立刻恢复物理屏，不会干等满 WaitSeconds。
#   黑屏时长 = 达芬奇自己加载多快，脚本压不下去；脚本能做的是把「上限」设得贴合本机：
#   - 首次：用保守的 150 秒上限，实测本次从 Start-Process 到 INIT_COMPLETE 的真实秒数；
#   - 成功后：把实测秒数 × 余量系数 + 固定缓冲，写成配置；
#   - 之后：所有选项（2/3/9）读这个配置当默认上限，卡住时能更早报警，正常时不受影响。
#
# 配置文件：launch-timing.json（UTF-8 无 BOM，便于人肉查看）

function Get-TimingPath {
    # common.ps1 的 Get-ToolboxRoot 优先；独立 dot-source 时回退到本文件所在目录的上一级
    if (Get-Command Get-ToolboxRoot -ErrorAction SilentlyContinue) {
        return (Join-Path (Get-ToolboxRoot) 'launch-timing.json')
    }
    return (Join-Path (Split-Path -Parent $PSScriptRoot) 'launch-timing.json')
}

# 读取已固化的耗时配置。没有 / 损坏 / 样本未验证成功 → 返回 $null
function Get-LaunchTiming {
    $p = Get-TimingPath
    if (-not (Test-Path $p)) { return $null }
    try {
        $raw = Get-Content $p -Raw -Encoding UTF8
        $o = $raw | ConvertFrom-Json
        if (-not $o.measuredSeconds -or [double]$o.measuredSeconds -le 0) { return $null }
        if (-not $o.verified) { return $null }
        return $o
    } catch { return $null }
}

# 按实测值算个性化超时上限：实测 × 余量 + 缓冲，夹在 [60, 240]
function Get-RecommendedWaitSeconds {
    param([double]$Measured, [double]$Margin = 1.6, [int]$Buffer = 20)
    $v = [int][math]::Ceiling($Measured * $Margin + $Buffer)
    if ($v -lt 60)  { $v = 60 }
    if ($v -gt 240) { $v = 240 }
    return $v
}

# 首次实测成功后固化。verified = 只有 verdict SUCCESS（无假 FULL、GL 落对卡）才写 true
# 防"越固化越长"：取历史最小实测值做基线，只有当本次明显更快（>10% 提升）才下调；
# 本次比基线慢不写（偶发慢不代表机器变慢，避免一次卡顿把上限永久拉高）。上限始终夹在 60~240。
function Save-LaunchTiming {
    param(
        [Parameter(Mandatory=$true)][double]$MeasuredSeconds,
        [Parameter(Mandatory=$true)][bool]$Verified,
        [string]$Verdict = '',
        [string]$GlDevice = ''
    )
    $p = Get-TimingPath
    $baseline = $MeasuredSeconds
    $old = Get-LaunchTiming
    if ($old -and [double]$old.measuredSeconds -gt 0) {
        $prev = [double]$old.measuredSeconds
        if ($MeasuredSeconds -ge $prev) {
            # 本次更慢：保留旧基线，不拉高上限
            $baseline = $prev
        } elseif ($MeasuredSeconds -lt ($prev * 0.9)) {
            # 本次明显更快（提升>10%）：下调基线
            $baseline = $MeasuredSeconds
        } else {
            # 略快但幅度不大：仍保留旧基线，避免抖动
            $baseline = $prev
        }
    }
    $obj = [ordered]@{
        measuredSeconds = [math]::Round($baseline, 1)
        waitSeconds     = Get-RecommendedWaitSeconds -Measured $baseline
        verified        = [bool]$Verified
        verdict         = $Verdict
        glDevice        = $GlDevice
        measuredAt      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        lastRunSeconds  = [math]::Round($MeasuredSeconds, 1)
        note = '实测基线取历次成功的最小值（不会越固化越长）；verified=true 表示无假FULL且GL落算卡，之后各选项才用它当超时上限'
    }
    $json = $obj | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText($p, $json, (New-Object System.Text.UTF8Encoding($false)))
    return $p
}

# 追加一条启动历史到 launch-history.jsonl（每次启动都记，成功/失败都记）。
# 只追加不覆盖；文件最多保留 200 行，防止无限增长（用户明确要求资源有上限）。
function Save-LaunchHistory {
    param(
        [Parameter(Mandatory=$true)][string]$Verdict,
        [double]$Seconds = 0,
        [string]$Gl = ''
    )
    try {
        if (Get-Command Get-GuardPaths -ErrorAction SilentlyContinue) { $root = (Get-GuardPaths).Root }
        else { $root = Split-Path -Parent $PSScriptRoot }
        $p = Join-Path $root 'launch-history.jsonl'
        $row = [ordered]@{
            at      = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            verdict = $Verdict
            seconds = [math]::Round($Seconds, 1)
            gl      = $Gl
        }
        $json = $row | ConvertTo-Json -Compress -Depth 3
        [System.IO.File]::AppendAllText($p, $json + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
        # 限制行数：超过 200 行只留最后 200 行
        $all = @(Get-Content $p -Encoding UTF8)
        if ($all.Count -gt 200) {
            $keep = $all | Select-Object -Last 200
            [System.IO.File]::WriteAllLines($p, $keep, (New-Object System.Text.UTF8Encoding($false)))
        }
        return $p
    } catch { return '' }
}

# 给 launch.ps1 启动时用：返回本次应采用的 WaitSeconds 与来源说明
function Resolve-WaitSeconds {
    param([int]$Explicit = 0, [int]$Fallback = 150)
    $t = Get-LaunchTiming
    if ($Explicit -gt 0) {
        return [pscustomobject]@{ Seconds=$Explicit; Source='显式 -WaitSeconds'; Measured=$null }
    }
    if ($t) {
        $w = [int]$t.waitSeconds
        if ($w -lt 60 -or $w -gt 240) { $w = Get-RecommendedWaitSeconds -Measured ([double]$t.measuredSeconds) }
        return [pscustomobject]@{ Seconds=$w; Source='本机实测固化（' + $t.measuredAt + '，实测 ' + $t.measuredSeconds + ' 秒）'; Measured=$t }
    }
    return [pscustomobject]@{ Seconds=$Fallback; Source='默认保守上限（首次运行，将实测并固化）'; Measured=$null }
}
