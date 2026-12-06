# history.ps1 - 启动历史（只读展示）
# 从 launch-history.jsonl 读最近 N 次启动结果，按时间倒序显示：成功/失败、耗时、判定、GL 落点。
# 如果还没有历史文件，提示"成功启动一次后会自动记录"——不制造假数据。
# 用法：history.ps1 [-NoPause] [-Limit 15]
param([switch]$NoPause, [int]$Limit = 15)

. (Join-Path $PSScriptRoot 'lib\common.ps1')

$gp = Get-GuardPaths
$hist = Join-Path $gp.Root 'launch-history.jsonl'

HR
Say '启动历史（最近 ' + $Limit + ' 次）'
HR

if (-not (Test-Path $hist)) {
    Info '还没有历史记录。'
    Info '成功启动一次达芬奇后（verdict=SUCCESS），会自动写入 launch-history.jsonl。'
    Info '有了历史，就能对比每次的黑屏耗时，验证"会不会越来越长"。'
    if (-not $NoPause) { Pause-BeforeExit }
    return
}

$rows = @()
Get-Content $hist -Tail $Limit -Encoding UTF8 | ForEach-Object {
    if (-not $_.Trim()) { return }
    try { $rows += ($_ | ConvertFrom-Json) } catch { }
}

if ($rows.Count -eq 0) {
    Warn '历史文件存在但无可解析记录。'
    if (-not $NoPause) { Pause-BeforeExit }
    return
}

foreach ($r in ($rows | Sort-Object { [datetime]$_.at } -Descending)) {
    $mark = if ($r.verdict -eq 'SUCCESS') { '[OK]' } else { '[!] ' }
    Say ($mark + ' ' + $r.at + '  耗时 ' + $r.seconds + 's  判定=' + $r.verdict + '  GL=' + $(if ($r.gl) { $r.gl } else { '?' }))
}

HR
$secs = @($rows | Where-Object { $_.verdict -eq 'SUCCESS' -and $_.seconds } | ForEach-Object { [double]$_.seconds })
if ($secs.Count -ge 2) {
    $min = ($secs | Measure-Object -Minimum).Minimum
    $max = ($secs | Measure-Object -Maximum).Maximum
    $avg = [math]::Round(($secs | Measure-Object -Average).Average, 1)
    Info ('成功启动 ' + $secs.Count + ' 次：最快 ' + $min + 's / 最慢 ' + $max + 's / 平均 ' + $avg + 's')
    Info '耗时固化取最快值做基线，偶发慢不会把上限永久拉高。'
}
if (-not $NoPause) { Pause-BeforeExit }
