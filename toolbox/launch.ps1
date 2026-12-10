# launch.ps1 - 启动达芬奇的核心时序（通用版）
# 铁律：切仅屏 -> 启动 -> 等 GL 落算卡 + 第4个 context + 主窗口就绪 + 沉降 -> 恢复双屏。
# 宁可慢也要稳：用户明确要求「不要没彻底打开就撤虚拟屏」。
# -Auto：全自动模式，所有确认点自动按安全策略处理，绝不 Read-Host。
# -NoPause：结束后不等回车（供 auto.ps1 调用）。

param(
    [int]$WaitSeconds = 0,     # 0=用本机固化值/默认保守上限；>0=显式覆盖。见 lib\timing.ps1
    [switch]$NoSound,
    [switch]$Preview,         # 只预览提示，不碰屏幕/Resolve
    [switch]$Auto,            # 全自动：不询问任何 Y/N
    [switch]$NoPause,         # 结束后不暂停
    [switch]$NoAutoClean      # 成功后不做"自动清虚拟屏"（选项 10 有自己的两段式清理，传此开关）
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
# 2026-12-11：启动前只读体检（设备/ICD指向/GL落点/Resolve进程），不改启动路线
. (Join-Path $PSScriptRoot 'lib\preflight.ps1')
try { Show-Preflight -SkipGlProbe } catch { Warn ('启动前体检异常（忽略，不影响启动）：' + $_.Exception.Message) }
. (Join-Path $PSScriptRoot 'lib\window.ps1')
. (Join-Path $PSScriptRoot 'lib\timing.ps1')

$resolveExe = (Find-ResolveExe | Select-Object -First 1)
$displaySwitch = Join-Path $env:WINDIR 'System32\DisplaySwitch.exe'
$logPath = Join-Path $env:APPDATA 'Blackmagic Design\DaVinci Resolve\Support\logs\davinci_resolve.log'
$resultPath = Join-Path (Get-ToolboxRoot) 'launch-last-result.txt'
# 先作废上次结果，再开始本次流程。否则任何前置失败（含 ICD 预检）提前 return，
# quick.ps1 会读到上一次的 VERDICT=SUCCESS 并误清虚拟屏（老脚本原本的隐蔽坑）。
@('VERDICT=RUNNING', 'REASON=本次启动已开始，尚未产生最终判定') | Set-Content $resultPath -Encoding UTF8
$guardPaths = Get-GuardPaths

# 超时上限：显式 -WaitSeconds 优先；否则用本机实测固化值；都没有就 150 秒保守起步。
# 注意这只是"卡住多久报警"的上限，正常加载完会立刻切回，不会干等满。
$explicitWait = if ($PSBoundParameters.ContainsKey('WaitSeconds')) { $WaitSeconds } else { 0 }
$waitInfo = Resolve-WaitSeconds -Explicit $explicitWait -Fallback 150
$WaitSeconds = $waitInfo.Seconds

if (-not $Preview -and -not $resolveExe) { Err '找不到 Resolve.exe，无法启动'; return }

# ---------- 提示层 ----------
Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue

$synth = $null
if (-not $NoSound) {
    try { $synth = New-Object System.Speech.Synthesis.SpeechSynthesizer } catch { $synth = $null }
}
function Voice {
    param([string]$text)
    if (-not $synth) { return }
    try {
        $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($text))
        $decoded = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
        $synth.SpeakAsync($decoded) | Out-Null
    } catch {}
}
function Wait-Voice {
    param([double]$maxSeconds = 2)
    if (-not $synth) { return }
    $t = 0
    while ($synth.IsBusy -and $t -lt $maxSeconds) { Start-Sleep -Milliseconds 200; $t += 0.2 }
}

$notice = $null
function Show-Notice {
    param([string]$text, [int]$countdown = 0)
    try {
        $form = New-Object System.Windows.Forms.Form
        $form.FormBorderStyle = 'None'
        $form.StartPosition = 'CenterScreen'
        $form.TopMost = $true
        $form.BackColor = [System.Drawing.Color]::FromArgb(20, 20, 24)
        $form.Size = New-Object System.Drawing.Size(760, 180)
        $lbl = New-Object System.Windows.Forms.Label
        $lbl.Text = $text
        $lbl.ForeColor = [System.Drawing.Color]::White
        $lbl.Font = New-Object System.Drawing.Font('Microsoft YaHei', 16, [System.Drawing.FontStyle]::Bold)
        $lbl.Dock = 'Fill'
        $lbl.TextAlign = 'MiddleCenter'
        $form.Controls.Add($lbl)
        $script:notice = $form
        $form.Show()
        [System.Windows.Forms.Application]::DoEvents()
        if ($countdown -gt 0) {
            for ($i = $countdown; $i -ge 1; $i--) {
                $lbl.Text = $text + "`n`n" + $i
                [System.Windows.Forms.Application]::DoEvents()
                Start-Sleep -Milliseconds 900
            }
        }
    } catch {}
}
function Hide-Notice {
    if ($script:notice) { try { $script:notice.Close() } catch {}; $script:notice = $null }
}

# 黑屏提示语：用本机"固化的实测耗时"，不再写死 10~15 秒。
# measuredSeconds = 实测"启动 → 达芬奇主界面就绪"，最接近真实黑屏时长；
# 首次运行没有固化值才退回保守的 1~2 分钟表述。
# 注意：这只影响提示文案，不改变"等真正就绪才恢复物理屏"的时序（宁可慢也要稳）。
function Get-BlackScreenHint {
    $hint = ''
    try {
        $t = Get-LaunchTiming
        if ($t -and [double]$t.measuredSeconds -gt 0) {
            $sec = [math]::Round([double]$t.measuredSeconds)
            $lo  = [math]::Max(10, $sec - 10)
            $hi  = $sec + 20
            $hint = '物理屏将黑屏约 ' + $lo + '~' + $hi + ' 秒（本机实测 ' + $sec + ' 秒，等主界面就绪才恢复）—— 请勿关机或拔线'
        }
    } catch {}
    if (-not $hint) {
        $hint = '首次运行：物理屏可能黑屏 1~2 分钟（脚本会实测记住，下次提示更准）—— 请勿关机或拔线'
    }
    return $hint
}

function Set-LedHeartbeatJob {
    Start-Job -ScriptBlock {
        while ($true) {
            try { $k = New-Object -ComObject WScript.Shell; $k.SendKeys('{SCROLLLOCK}') } catch {}
            Start-Sleep -Milliseconds 500
        }
    } | Out-Null
}

# ---------- 日志轮询（字节偏移 FileStream，与历史成功脚本一致）----------
function Get-LogLength {
    if (Test-Path $logPath) { return [long](Get-Item $logPath).Length }
    return [long]0
}
function Read-NewLog {
    param([long]$offset)
    if (-not (Test-Path $logPath)) { return '' }
    try {
        $len = (Get-Item $logPath).Length
        if ($len -lt $offset) { $offset = 0 }   # 日志被轮转/截断
        if ($len -le $offset) { return '' }
        $fs = [System.IO.File]::Open($logPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $fs.Seek($offset, [System.IO.SeekOrigin]::Begin) | Out-Null
        $sr = [System.IO.StreamReader]::new($fs, [System.Text.Encoding]::UTF8, $true)
        $text = $sr.ReadToEnd()
        $sr.Close(); $fs.Close()
        return $text
    } catch { return '' }
}

# ---------- 主流程 ----------
$lines = @()
function L { param([string]$m)
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    Write-Host $line
    $script:lines += $line
}
# 全自动模式下所有确认点走这里：打印决定、直接继续，绝不弹 Read-Host。
function Ask {
    param([string]$prompt, [switch]$DefaultYes)
    if ($Auto) { L ('[自动确认] ' + $prompt + ' -> 继续'); return $true }
    return (Confirm $prompt -DefaultYes:$DefaultYes)
}

if ($Preview) {
    L '预览模式：即将显示黑屏前倒计时提示（不碰屏幕/Resolve）'
    Show-Notice ('达芬奇算力卡启动中 —— ' + (Get-BlackScreenHint)) -countdown 5
    Voice '注意，达芬奇即将启动，物理屏幕会短暂黑屏，这是正常现象，请不要关机'
    Wait-Voice -maxSeconds 3
    Hide-Notice
    L '预览结束'
    Pause-BeforeExit
    return
}

L 'BEGIN（通用快速时序）'
if ($resolveExe) { L ('Resolve.exe = ' + $resolveExe) }

# 硬件前提：不满足就明确拦住，不静默失灵
$topo = Test-TargetTopology
if (-not $topo.Ready) {
    Show-TopologyWarning
    if ($Auto) { Err '全自动模式中止：硬件结构不满足，强行试也不会成功'; return }
    if (-not (Confirm '硬件结构不满足，仍要强行试一次？')) { return }
}

# Sunshine【真在串流】时：切仅屏/恢复双屏会改变显示拓扑，可能中断串流。
# 注意 Sunshine 是常驻服务，进程在≠串流中；旧写法用进程名误判，导致每次启动都弹 Y/N
# 卡住全自动/GUI 调用（无控制台时 Ask 读不到输入）。改为读日志判真会话。
$sunStream = Test-SunshineStreaming
if ([bool]$sunStream.Streaming) {
    Warn ('检测到活动串流会话（' + $sunStream.Client + '）：接管 Zako 会中断当前串流。')
    Info '达芬奇退出后会自动把 Zako 解绑交还 Sunshine，串流结束它会自己重建虚拟屏。'
    if (-not (Ask '仍要继续启动达芬奇？')) { return }
} else {
    Info ('Sunshine 无活动串流会话（' + $sunStream.Reason + '）：不影响本次启动。')
}

# ===== 一键配屏（菜单 2/3/9 共用）=====
# 用户原则：看哪块驱动真的出了屏就直接用它；自动绑卡、启用目标、禁用冲突的另一块。
# 不再让用户回答 Y/N、也不再因为"多屏并存"就停下来问——脚本自己处理。
# 先确保至少有一块虚拟显示驱动：有 Zako 用 Zako，没有就在全自动模式自动装 MTT VDD。
# 这一步必须在 Ensure-VddReady 之前——否则无驱动时配屏必失败，却又硬着头皮启动，
# 结果 GL 落到物理显示卡、白黑屏一场（用户实测选项 10 的 BUG）。
. (Join-Path $PSScriptRoot 'lib\ensure-vdd.ps1')
$present = Ensure-VddPresent -Auto:$Auto
Info ('虚拟驱动就位：' + ($present.Actions -join '；'))
if (-not $present.Ok) {
    Err '虚拟显示驱动未就位，已停止启动（不黑屏、不硬启）。'
    Info '请用工具箱 BAT（自动提权）打开后重试；或走菜单 6 手动安装 MTT VDD。'
    if (-not $NoPause) { Pause-BeforeExit }
    return
}

Info '正在自动配屏（选已出屏且已绑算卡的那块，关掉冲突屏）...'
$prep = Ensure-VddReady
foreach ($a in $prep.Actions) { Info ('  ' + $a) }
if (-not $prep.Ok) {
    Err '自动配屏失败：' + ($prep.Actions -join '；')
    # 全自动模式绝不能"失败也硬启动"：那会 GL 落错卡、白黑屏一场（原 BUG）。
    if ($Auto) {
        Info '全自动模式已停止启动（不黑屏）。请按上面的原因处理后重试。'
        if (-not $NoPause) { Pause-BeforeExit }
        return
    }
    if (-not (Confirm '仍要按当前状态强行启动（大概率 FULL）？')) { return }
} else {
    Ok ('虚拟屏已就绪：只用 ' + $prep.Target + '（已绑 ' + $prep.Compute + ' 且已出屏）')
}
$enabledVdd = @(Get-VirtualDevices | Where-Object { $_.Enabled -and $_.Kind -in @('MTT','Zako') })
L ('当前启用的虚拟屏：' + $(if ($enabledVdd.Count) { ($enabledVdd | ForEach-Object { $_.Kind }) -join ',' } else { '无' }))

$ok = $false
$glDevice = ''
$interopOk = $false
$fullError = $false
$verdict = 'TIMEOUT'
$blackSeconds = 0
$virtualOnlyDevices = @()
$windowResult = $null
$managerReadySeconds = 0
# BUG 防护：finally 无条件用 $blackStart 算黑屏秒数。若 try 内在赋值前抛异常，
# $null 参与减法会抛错，导致 finally 后续 /extend（恢复物理屏）不执行 = 黑屏卡死。
# 所以在 try 之前先给安全初值，try 内再用启动那一刻的真实时间覆盖。
$blackStart = Get-Date

# ===== 2026-12-11 GUI/脚本统一：切屏前只做检测 + 原厂备份（不写注册表）=====
# 耗时较重的 DriverStore 扫描、WMI 拓扑查询、备份写文件都放在这里。
# 预检失败 = 不切屏、不黑屏、不启动达芬奇；切屏后只做快速写入 + 回读。
$lcdPrep = $null
try {
    . (Join-Path $PSScriptRoot 'lib\icd-register.ps1')
    $lcdPrep = Prepare-LcdIcd
    foreach ($ln in $lcdPrep.Log) { Info ('  [ICD预检] ' + $ln) }
    if (-not $lcdPrep.Ok) {
        Err ('LCD/ICD 预检失败，停止启动（不切屏、不黑屏）：' + $lcdPrep.Message)
        if (-not $NoPause) { Pause-BeforeExit }
        return
    }
    L ('LCD/ICD 预检就绪：' + $lcdPrep.Message)
} catch {
    Err ('LCD/ICD 预检异常，停止启动（不切屏、不黑屏）：' + $_.Exception.Message)
    if (-not $NoPause) { Pause-BeforeExit }
    return
}

try {
    # 黑屏前提示（物理屏还亮着）
    Show-Notice (Get-BlackScreenHint) -countdown 3
    Voice '注意，达芬奇即将启动，物理屏幕会短暂黑屏，请不要关机'
    Wait-Voice -maxSeconds 2
    Hide-Notice

    # 关键：先关掉旧 Resolve。GL 落点在进程启动瞬间固化，旧实例不清就启动 =
    # Start-Process 可能只激活旧窗口，GL 永远停在旧卡上（历史成功脚本第一步就是 Stop-Resolve）。
    if (Stop-ResolveProcess) { L '已关闭旧的 Resolve 进程（确保 GL 重新落点）' }

    # 紧急守卫 + 活动标志
    Set-Content -Path $guardPaths.ActiveFlag -Value 'active' -Encoding ASCII
    Start-EmergencyGuard | Out-Null

    # 标记"本次启动会话拉起了守卫"：任务结束按 ENTER 时由 Pause-BeforeExit 自动收掉。
    # 同时启动看门狗：若用户直接点 CMD 的 X 强关窗口，宿主进程消失，看门狗用内核等待
    # 感知并自动收守卫，杜绝孤儿守卫白占资源（看门狗本身零 CPU）。
    Set-Content -Path $guardPaths.SessionGuardFlag -Value ('PID=' + $PID) -Encoding ASCII
    try {
        . (Join-Path $PSScriptRoot 'lib\guard-host.ps1')
        Start-GuardWatchdog -HostPid $PID | Out-Null
    } catch { Warn ('看门狗启动失败（不影响本次启动）：' + $_.Exception.Message) }

    # 日志起点放在启动前一刻（字节偏移），只读本次新增内容
    $logOffset = Get-LogLength

    $blackStart = Get-Date
    L 'DisplaySwitch /external（物理屏离线，只剩虚拟屏）'
    & $displaySwitch /external
    # 记下"仅虚拟屏"时的设备名：/extend 后用差集锁定真正恢复的物理屏，供窗口归位用。
    $virtualOnlyDevices = @(Get-WmMonitors | ForEach-Object { $_.Device })
    L ('仅虚拟屏在线：' + $(if ($virtualOnlyDevices.Count) { $virtualOnlyDevices -join ',' } else { '未枚举到（差集将退化为按适配器描述识别）' }))
    # 关键：切屏是异步的。必须等主屏真正从 RX580 挪到虚拟屏，再启动 Resolve。
    # 否则 Resolve 启动瞬间主屏还在显示卡，OpenGL 固化在 RX580 -> 假 FULL。
    # 曾把这里压到 1.2s 导致 GL 落错卡；恢复到 4s（与历史成功测试一致）。
    Start-Sleep -Milliseconds 4000

    # ===== 2026-12-11 双保险：切屏完成、Resolve 启动前，快速注册 LCD（纯 PS 自包含）=====
    # 老流程主路线仍是"虚拟屏挂算卡"落 GL；这里把亮机卡 ICD 注册到计算卡驱动，两条路线叠加互为兜底。
    # 快路径：使用切屏前 Prepare-LcdIcd 的结果，黑屏期只做轻量复核 + 写值 + 回读，不再扫 DriverStore。
    # 注册失败 = 停止启动（保守），return 会触发 finally 恢复物理屏。
    try {
        $icdReg = Register-LcdIcd -Prepared $lcdPrep
        foreach ($ln in $icdReg.Log) { Info ('  [ICD] ' + $ln) }
        if (-not $icdReg.Ok) {
            Err ('LCD/ICD 注册失败，停止启动（避免带病运行）：' + $icdReg.Message)
            return
        }
        L ('LCD/ICD 就绪：' + $icdReg.Message)
    } catch {
        Err ('LCD/ICD 注册环节异常，停止启动：' + $_.Exception.Message)
        return
    }

    # LED 心跳在后台跑，finally 里统一停掉
    L '黑屏提示已启动（ScrollLock 灯慢闪 = 脚本仍在工作；卡死请按 Ctrl+Shift+Alt+Q）'
    Set-LedHeartbeatJob

    L 'starting Resolve'
    $resolveProc = Start-Process -FilePath $resolveExe -PassThru
    $resolvePid = [int]$resolveProc.Id
    L ('Resolve PID = ' + $resolvePid)

    # 达芬奇已真正启动：写"带本次 PID"的占用标志，并挂退出清理守卫。
    # MTT / Zako 两条路线都挂：用户退出达芬奇后自动销毁虚拟屏，不占用资源。
    # 守卫用内核 WaitForExit（零 CPU 轮询），达芬奇一退出就清理完自己退出；
    # flag 里记 PID，旧会话遗留的守卫醒来发现 PID 对不上会立刻退出，绝不误清新会话。
    if ($prep.Ok -and $prep.Target -in @('MTT','Zako')) {
        $gpNow = Get-GuardPaths
        $flagPath = if ($prep.Target -eq 'MTT') { $gpNow.MttFlag } else { $gpNow.ZakoFlag }
        # 记录 PID（+ MTT 设备实例），供守卫做"是不是本次接管"的判定
        $flagValue = 'PID=' + $resolvePid
        if ($prep.Target -eq 'MTT' -and $prep.DeviceId) { $flagValue += ' DEV=' + $prep.DeviceId }
        Set-Content -Path $flagPath -Value $flagValue -Encoding ASCII
        L ('已标记占用：' + $prep.Target + '（PID=' + $resolvePid + '）')

        $returnGuard = Join-Path (Get-ToolboxRoot) 'lib\vdd-exit-guard.ps1'
        if (Test-Path $returnGuard) {
            $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
            if (-not (Test-Path $psExe)) { $psExe = 'powershell.exe' }
            $rgArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $returnGuard + '"'),
                        '-ResolvePid', ([string]$resolvePid), '-Target', $prep.Target,
                        '-DeviceId', ('"' + [string]$prep.DeviceId + '"'))
            $rgProc = Start-Process -FilePath $psExe -ArgumentList $rgArgs -WindowStyle Hidden -PassThru
            # 记录退出守卫 PID：现有流程仍靠它退出后清理；"省心模式"成功后按这个 PID 主动结束，不再常驻
            Set-Content -Path $gpNow.ExitGuardPid -Value ([string]$rgProc.Id) -Encoding ASCII
            if ($prep.Target -eq 'MTT') {
                L '已启动"退出达芬奇后自动销毁 MTT 虚拟屏"守卫（零 CPU）'
            } else {
                L '已启动"退出达芬奇后自动交还 Zako 给 Sunshine"守卫（零 CPU）'
            }
        } else {
            Warn '缺少 vdd-exit-guard.ps1，退出后不会自动清理；请到菜单手动处理'
        }
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $nextVoice = 12

    # ===== 切回判据（用户实测后重写）=====
    # MainWindowTitle 是假信号：启动画面就有标题，不能当"加载完成"。
    # 真正可靠的信号是日志里的 "Launching project manager"（达芬奇主界面就绪），
    # 它实测比第 4 个 context 晚约 60 秒；第 5 个 context 更晚，在项目管理器阶段才建。
    # 之前在第 4 context + 6 秒就 /extend，后续 context 在物理屏恢复后才建立 -> 假 FULL。
    # 用户明确要求：忽略"缩短黑屏"，完完整整等加载完成再切回。
    $settleSeconds = 8      # 项目管理器出现后再沉降，确保后续 context 建完
    $managerReady = $false
    $settleStart = $null
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ((Get-Date) -lt $deadline) {
        $chunk = Read-NewLog $logOffset

        $m = [regex]::Match($chunk, "Initialized OpenGL[^\r\n]*device '([^']+)'")
        if ($m.Success -and -not $glDevice) {
            $glDevice = $m.Groups[1].Value
            L ('GL_LANDED_ON = ' + $glDevice)
        }
        if ($chunk -match 'OpenGL interop was initialized' -and -not $interopOk) { $interopOk = $true; L 'INTEROP = initialized' }
        if ($chunk -match 'cudaErrorOperatingSystem|GPU memory is full') {
            if (-not $fullError) { L 'FULL_ERROR detected in log' }
            $fullError = $true
        }
        if ($chunk -match 'shared OpenGL context for this thread \(4 total\)' -and -not $ok) {
            L 'GL_READY (4 GL contexts)'
            $ok = $true
        }
        # 唯一可信的"加载完成"信号
        if ($chunk -match 'Launching project manager' -and -not $managerReady) {
            $managerReady = $true
            $settleStart = Get-Date
            $managerReadySeconds = [math]::Round($sw.Elapsed.TotalSeconds, 1)
            L ('PROJECT_MANAGER_READY（达芬奇主界面已加载，用时 ' + $managerReadySeconds + ' 秒，再沉降 ' + $settleSeconds + ' 秒）')
        }
        if ($managerReady -and $settleStart -and ((Get-Date) - $settleStart).TotalSeconds -ge $settleSeconds) {
            L 'INIT_COMPLETE（项目管理器就绪 + 沉降完成）'
            break
        }
        if ($sw.Elapsed.TotalSeconds -ge $nextVoice) {
            if ($nextVoice -eq 12) { Voice '仍在初始化，请稍候' }
            else { Voice '时间偏长，如果卡住请按 Ctrl Shift Alt Q 紧急恢复' }
            $phase = if ($managerReady) { '（沉降中）' } elseif ($ok) { '（GL就绪，等达芬奇主界面）' } else { '' }
            L ('已等待 ' + [int]$sw.Elapsed.TotalSeconds + ' 秒' + $phase)
            $nextVoice += 18
        }
        Start-Sleep -Milliseconds 500
    }
    $sw.Stop()
} catch {
    L ('异常：' + $_.Exception.Message)
} finally {
    try { $blackSeconds = [math]::Round(((Get-Date) - $blackStart).TotalSeconds, 1) } catch { $blackSeconds = 0 }
    # 恢复物理屏是最高优先级——单独 try 兜底，任何异常都不能让它缺席（否则黑屏卡死）
    L 'DisplaySwitch /extend（恢复物理屏）'
    try { & $displaySwitch /extend } catch { Err ('恢复物理屏失败，请按 Ctrl+Shift+Alt+Q 紧急恢复：' + $_.Exception.Message) }
    Start-Sleep -Milliseconds 2500   # 等物理屏真正回来再搬窗口
    Hide-Notice

    # ===== 窗口归位：把达芬奇窗口搬到物理屏（选项 2/3/9 共用，此处一处生效）=====
    # 只搬窗口位置，不碰 GL context——context 在启动瞬间已固化，18:25 实测证明之后搬回仍稳定。
    L '正在检查达芬奇窗口位置并归位到物理屏...'
    $windowResult = Move-WmWindowsToPhysical -ProcessName 'Resolve' -ExcludeDevices $virtualOnlyDevices
    if ($windowResult.Ok) {
        Ok ('窗口归位完成：目标 ' + $windowResult.Monitor + '（' + $windowResult.Adapter + '），搬动 ' + $windowResult.Moved + ' 个，本就在物理屏 ' + $windowResult.Already + ' 个')
    } else {
        Warn ('窗口归位未完全成功：' + $(if ($windowResult.Reason) { $windowResult.Reason } else { '未找到达芬奇窗口或识别物理屏失败' }) + '（不影响 GL/假 FULL 判定）')
    }

    Get-Job | Where-Object { $_.State -eq 'Running' } | Stop-Job -ErrorAction SilentlyContinue
    Get-Job | Remove-Job -ErrorAction SilentlyContinue | Out-Null
    Remove-Item $guardPaths.ActiveFlag -Force -ErrorAction SilentlyContinue
}

# 判定：4 个 context 只说明"建好了"，还要看 GL 是否落在无接口算卡上
$glOnCompute = $false
foreach ($g in $topo.ComputeGpus) {
    $short = $g -replace '^NVIDIA\s+', ''
    if ($short -and $glDevice -match [regex]::Escape($short)) { $glOnCompute = $true }
}
if (-not $glOnCompute -and $glDevice -match 'NVIDIA' -and $glDevice -notmatch 'AMD|ATI|Intel|Radeon') { $glOnCompute = $true }

if ($ok -and $glOnCompute -and -not $fullError)   { $verdict = 'SUCCESS' }
elseif ($ok -and -not $glOnCompute)               { $verdict = 'GL_ON_WRONG_GPU' }
elseif ($fullError)                               { $verdict = 'FULL_ERROR' }
else                                              { $verdict = 'TIMEOUT' }

# ===== 耗时固化：只有真正成功（无假 FULL + GL 落算卡 + 项目管理器就绪）才写配置 =====
# 启动历史：每次启动都记一条（成功/失败都记），供 GUI「启动历史」对比黑屏耗时。
try { Save-LaunchHistory -Verdict $verdict -Seconds $managerReadySeconds -Gl $glDevice | Out-Null } catch { }

# 首次实测 → 之后所有选项复用同一上限；失败不写，避免把错误值固化下去。
$timingSaved = ''
if ($verdict -eq 'SUCCESS' -and $managerReady -and $managerReadySeconds -gt 0) {
    try {
        $timingSaved = Save-LaunchTiming -MeasuredSeconds $managerReadySeconds -Verified $true -Verdict $verdict -GlDevice $glDevice
        Ok ('已固化本机加载耗时：实测 ' + $managerReadySeconds + ' 秒 → 后续超时上限 ' + (Get-RecommendedWaitSeconds -Measured $managerReadySeconds) + ' 秒（' + $timingSaved + '）')
    } catch { Warn ('耗时固化失败（不影响本次结果）：' + $_.Exception.Message) }
} elseif (-not (Get-LaunchTiming) -and $managerReadySeconds -gt 0) {
    Info ('本次未达"成功"判据，实测 ' + $managerReadySeconds + ' 秒但不固化；下次仍用保守上限重测。')
}

# ===== 播放就绪后自动清虚拟屏 =====
# 用户要求：所有需要达芬奇的选项，在"能正常播放"后自动关虚拟屏，桌面保持干净。
# 原理：GL 已固化到算卡，清屏不影响本次播放（用户实测禁用/卸载虚拟屏都不影响）。
# 只在 SUCCESS 时做；选项 10 传 -NoAutoClean 跳过（它有自己的两段式清理节奏）。
$autoCleaned = $false
if ($verdict -eq 'SUCCESS' -and -not $NoAutoClean) {
    try {
        . (Join-Path $PSScriptRoot 'lib\screen-clean.ps1')
        Invoke-ScreenClean -DelaySeconds 12
        $autoCleaned = $true
    } catch { Warn ('自动清屏失败（不影响本次播放）：' + $_.Exception.Message) }
}

L '=== RESULT ==='
L ('VERDICT      = ' + $verdict)
L ('BLACK_SECONDS= ' + $blackSeconds)
L ('MANAGER_SEC  = ' + $managerReadySeconds)
L ('WAIT_LIMIT   = ' + $WaitSeconds + '（' + $waitInfo.Source + '）')
L ('GL_DEVICE    = ' + $(if ($glDevice) { $glDevice } else { '未捕获（可能日志被轮转）' }))
L ('INTEROP_OK   = ' + $interopOk)
L ('FULL_ERROR   = ' + $fullError)
L ('INIT_OK      = ' + $ok)
L ('WINDOW_MOVED = ' + $(if ($windowResult) { $windowResult.Moved } else { 0 }) + ' / ' + $(if ($windowResult) { $windowResult.Total } else { 0 }) + ' → ' + $(if ($windowResult) { $windowResult.Monitor } else { 'n/a' }))
L 'NOTE = 最后必须在达芬奇界面里：进项目 → 点播放 → 不弹 FULL 且画面在动'
L 'HOTKEY = 卡死按 Ctrl+Shift+Alt+Q（杀达芬奇 + 恢复物理屏）'

@(
    'VERDICT=' + $verdict,
    'BLACK_SECONDS=' + $blackSeconds,
    'MANAGER_SECONDS=' + $managerReadySeconds,
    'WAIT_LIMIT=' + $WaitSeconds,
    'WAIT_SOURCE=' + $waitInfo.Source,
    'GL_DEVICE=' + $glDevice,
    'INTEROP_OK=' + $interopOk,
    'FULL_ERROR=' + $fullError,
    'INIT_OK=' + $ok,
    'PROJECT_MANAGER_READY=' + $managerReady,
    'WINDOW_MOVED=' + $(if ($windowResult) { $windowResult.Moved } else { 0 }),
    'WINDOW_TOTAL=' + $(if ($windowResult) { $windowResult.Total } else { 0 }),
    'WINDOW_TARGET=' + $(if ($windowResult) { $windowResult.Monitor } else { '' }),
    'WINDOW_OK=' + $(if ($windowResult) { [bool]$windowResult.Ok } else { $false }),
    'VDD_TARGET=' + $prep.Target,
    'AUTO=' + [bool]$Auto,
    'TIMING_SAVED=' + $timingSaved,
    'AUTO_SCREEN_CLEANED=' + $autoCleaned,
    'HOTKEY=Ctrl+Shift+Alt+Q'
) | Set-Content $resultPath -Encoding UTF8
L ('结果已存：' + $resultPath)

if (-not $NoSound) {
    if ($verdict -eq 'SUCCESS') { Voice '启动完成，请进入项目点击播放确认' }
    elseif ($verdict -eq 'FULL_ERROR') { Voice '检测到假 FULL，请关闭达芬奇后重试' }
    else { Voice '启动可能未完全成功，请查看结果' }
    Wait-Voice -maxSeconds 4
}
if (-not $NoPause) { Pause-BeforeExit }
