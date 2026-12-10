# quick.ps1 - 省心模式（测试）：全自动启动 → 成功后退守卫 → 缓冲 20 秒 → 清两个虚拟屏 → 自动退出
# 不动现有成功流程：选项 2/3/9 仍走 launch.ps1 原路；本脚本是外面的包装，只在"判定成功"后追加清理。
# 用户实测依据：达芬奇正常播放后，禁用/启用/卸载虚拟显示器都不影响播放（GL context 启动瞬间已固化）。
# 所以成功后不必再挂"达芬奇退出后清理"的守卫，也不必占热键监听的常驻进程。

param(
    [int]$CleanDelaySeconds = 20,   # 成功后缓冲秒数：给用户进项目点播放确认的时间
    [switch]$NoSound,
    [switch]$NoPause                # GUI 隐藏窗口调用：绝不 Read-Host（否则无控制台会永久卡死）
)
function Pause-BeforeExit {
    param([string]$m = '按回车键返回菜单...')
    if ($NoPause) { return }
    Write-Host ''
    Read-Host ('  ' + $m) | Out-Null
}

. (Join-Path $PSScriptRoot 'lib\common.ps1')
# 2026-12-11：启动前只读体检（设备/ICD指向/GL落点/Resolve进程），不改启动路线
. (Join-Path $PSScriptRoot 'lib\preflight.ps1')
try { Show-Preflight } catch { Warn ('启动前体检异常（忽略，不影响启动）：' + $_.Exception.Message) }
. (Join-Path $PSScriptRoot 'lib\play-clean.ps1')

$root = Get-ToolboxRoot
$resultPath = Join-Path $root 'launch-last-result.txt'
$quickResult = Join-Path $root 'quick-last-result.txt'
function L { param([string]$m) Write-Host ('[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m) }

HR
Say '       省 心 模 式   （测试版 · 成功后自动收尾）'
HR
Info '和选项 9 用同一套成功启动流程；这里只在"判定成功"之后多做收尾：'
Info ('  1) 立刻结束退出守卫（零 CPU 的那个常驻进程），热键守卫再保留 ' + $CleanDelaySeconds + ' 秒兜底；')
Info ('  2) 缓冲 ' + $CleanDelaySeconds + ' 秒，这期间你进项目点播放，看画面在动、不弹 FULL；')
Info '  3) 时间一到自动结束热键守卫，并把两个虚拟屏清掉：MTT 禁用设备实例、Zako 解绑回 default；'
Info '  4) 脚本自动退出，不用按回车。'
Warn '注意：本模式结束后 Ctrl+Shift+Alt+Q 热键不再监听（需要时按菜单 8 或双击"紧急恢复.bat"重开）。'
Info '守卫退出时机：退出守卫判定成功即结束，热键守卫缓冲 ' + $CleanDelaySeconds + ' 秒后结束，脚本自动退出不用按回车；'
Info '若中途直接点窗口 X 关掉，看门狗会兜底收守卫；缓冲期间卡死仍可按 Ctrl+Shift+Alt+Q。'
Warn '达芬奇本次播放不受影响；但下次要再开达芬奇，请重新走选项 9/10（脚本会自动重建虚拟屏）。'
HR

# ---------- 1) 走现有成功流程（全自动、零输入）----------
L '第 1 步：调用全自动启动（与选项 9 完全相同，不询问、不等回车）'
& (Join-Path $root 'launch.ps1') -Auto -NoPause -NoAutoClean -NoSound:$NoSound

# ---------- 2) 判定是否真的成功 ----------
$verdict = 'UNKNOWN'
if (Test-Path $resultPath) {
    foreach ($line in (Get-Content $resultPath -ErrorAction SilentlyContinue)) {
        if ($line -match '^VERDICT=(.+)$') { $verdict = $Matches[1].Trim() }
    }
}
L ('启动结果：' + $verdict)

if ($verdict -ne 'SUCCESS') {
    Warn '本次未判定为成功（可能有假 FULL / GL 落错卡 / 未就绪）——为安全起见，不清理虚拟屏、两个守卫保持原样。'
    Warn '请按 Ctrl+Shift+Alt+Q 紧急恢复，或用菜单 1 检测后重试。'
    @('VERDICT=' + $verdict, 'CLEANED=False', 'REASON=启动未判定成功，跳过清理') | Set-Content $quickResult -Encoding UTF8
    Pause-BeforeExit
    return
}

# ---------- 3) 成功：第一段只退退出守卫，热键守卫留到缓冲结束 ----------
L '第 2 步：结束退出守卫（零 CPU 常驻进程），热键守卫保留到缓冲结束'
$null = Invoke-PlayClean -GuardsOnly

# ---------- 4) 缓冲 N 秒（倒计时刻在屏幕上，用户可进项目点播放确认）----------
L ('第 3 步：缓冲 ' + $CleanDelaySeconds + ' 秒 —— 现在进项目点播放，确认不弹 FULL、画面在动')
for ($i = $CleanDelaySeconds; $i -ge 1; $i--) {
    Write-Host ("`r    自动清理倒计时 " + $i.ToString().PadLeft(2) + ' 秒（按 Ctrl+Shift+Alt+Q 可紧急恢复）  ') -NoNewline
    Start-Sleep -Milliseconds 1000
}
Write-Host ''

# ---------- 5) 第二段：结束热键守卫 + 清两个虚拟屏 ----------
L '第 4 步：缓冲结束，结束热键守卫并清理两个虚拟屏（不影响达芬奇本次播放）'
$steps = @(Invoke-PlayClean)

# ---------- 6) 写结果 + 自动退出 ----------
@(
    'VERDICT=' + $verdict,
    'CLEANED=True',
    'CLEAN_DELAY_SECONDS=' + $CleanDelaySeconds,
    'HOTKEY_AFTER=False',
    'STEPS=' + ($steps -join ' | ')
) | Set-Content $quickResult -Encoding UTF8
L ('省心模式完成，结果已存：' + $quickResult)
L '脚本 3 秒后自动退出，无需按回车。'
Start-Sleep -Seconds 3
