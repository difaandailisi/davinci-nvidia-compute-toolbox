# icd-register.ps1 - 自包含的纯 PowerShell ICD/LCD 注册（把亮机卡槽位指向计算卡 OpenGL 驱动）
#
# 2026-12-11 新增。老版本脚本版专用：**不依赖新版工具箱任何文件**，可随源代码分享。
# 由启动项在「切仅屏完成、Resolve 启动前」调用，作为双保险（老流程主路线仍是虚拟屏挂算卡）。
#
# 原理（2026-12-10 实测根因）：
#   GL 的 device 落在哪由「亮机卡（当前挂桌面的卡）注册表槽位的 OpenGLVendorName」决定。
#   把这个值指向计算卡的 OpenGL ICD（NVIDIA = nvoglv64.dll），opengl32 就 LoadLibrary 它，
#   GL 落在计算卡上，与窗口 DC 属于谁无关。
#
# 踩过的坑（全部处理）：
#   ① OpenGLVendorName 是 REG_MULTI_SZ（原厂两条重复路径）。备份必须记 ValueKind；
#      还原必须 -Type MultiString。写成 String 会被空格拼成一个串 → error 126 → 整机 OpenGL 报废。
#   ② 管理员门必须在碰备份文件之前（非管理员写入抛异常会让备份"说谎"Applied=true）。
#   ③ 写后回读校验，不一致立即回滚。
#   ④ 已有未还原备份时不覆盖原厂值。
#
# 用法：
#   . (Join-Path $PSScriptRoot 'lib\icd-register.ps1')
#   $r = Register-LcdIcd            # 返回 {Ok, Message, Slot, Icd, Changed, Log}
#   if (-not $r.Ok) { ... 停止启动 ... }
#
# 只读探测用：Get-LcdIcdState（不写）

# ICD 路径候选文件名（NVIDIA 固定 ICD 名；其他厂商不硬编码，走已注册值）
$script:NvIcdNames = @('nvoglv64.dll', 'nvoglv32.dll')

# 管理员门单独抽成函数：真实启动由 UAC 提权后的进程满足；离线测试可覆盖此函数做正反用例。
function Test-IcdAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Find-NvIcdPath {
    # 在 DriverStore 里找最新的 nvoglv64.dll（64 位优先）。找不到返回 $null。
    $roots = @(
        (Join-Path $env:WINDIR 'System32\DriverStore\FileRepository'),
        (Join-Path $env:WINDIR 'System32')
    )
    $best = $null; $bestTime = [datetime]::MinValue
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        foreach ($name in $script:NvIcdNames) {
            Get-ChildItem -Path $root -Filter $name -File -Recurse -ErrorAction SilentlyContinue |
                ForEach-Object {
                    $t = $_.LastWriteTime
                    if ($t -gt $bestTime) { $best = $_.FullName; $bestTime = $t }
                }
        }
        if ($best) { break }
    }
    return $best
}

function Get-LcdIcdState {
    # 只读：返回每张物理卡槽的 {Slot, DriverDesc, Vendor, VendorKind, Flags, Version, IsNvidia, HasScreen}
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    $rows = @()
    try {
        Get-ChildItem $base -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^000\d$' } |
            ForEach-Object {
                $k = $_
                $p = Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue
                if ($p -and $p.DriverDesc) {
                    $v = $p.OpenGLVendorName
                    $vendor = if ($v -is [array]) { @($v) } elseif ($null -ne $v) { @([string]$v) } else { @() }
                    $kind = 'None'
                    try { $kind = (Get-Item $k.PSPath).GetValueKind('OpenGLVendorName').ToString() } catch {}
                    $rows += [pscustomobject]@{
                        Slot       = $k.PSChildName
                        DriverDesc = [string]$p.DriverDesc
                        Vendor     = $vendor
                        VendorKind = $kind
                        Flags      = $p.OpenGLFlags
                        Version    = $p.OpenGLVersion
                        IsNvidia   = ([string]$p.DriverDesc -match 'NVIDIA|Tesla|Quadro|RTX|GTX|CMP')
                    }
                }
            }
    } catch { }
    return $rows
}

function Get-DisplayOwnerSlot {
    # 亮机卡 = 当前挂着物理屏的非 NVIDIA 卡。用 Win32_VideoController 的分辨率判断。
    # 返回注册表槽号（如 0000）；找不到返回 $null。
    $screenNames = @()
    try {
        $screenNames = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
            Where-Object { $_.CurrentHorizontalResolution -gt 0 -and $_.CurrentVerticalResolution -gt 0 } |
            ForEach-Object { [string]$_.Name })
    } catch { }
    $states = @(Get-LcdIcdState)
    # 优先：有物理屏 + 非 NVIDIA
    foreach ($s in $states) {
        if ($s.IsNvidia) { continue }
        foreach ($n in $screenNames) {
            # 卡名匹配放宽：取前 12 个字符比对（注册表 DriverDesc 与 WMI Name 常有后缀差异）
            if ($n -and $s.DriverDesc -and ($n.StartsWith($s.DriverDesc.Substring(0, [Math]::Min(12, $s.DriverDesc.Length))) -or $s.DriverDesc.StartsWith($n.Substring(0, [Math]::Min(12, $n.Length))))) {
                return $s
            }
        }
    }
    # 兜底：只有一张非 NVIDIA 卡时就是它（切仅屏时物理屏离线，上面的分辨率判断会失效）
    $nonNv = @($states | Where-Object { -not $_.IsNvidia })
    if ($nonNv.Count -eq 1) { return $nonNv[0] }
    return $null
}

function Backup-IcdValue {
    param([string]$Slot, [string]$BackupPath)
    # 备份原值：记 ValueKind + 原始数据；已有未还原备份且不覆盖。
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    $key = Join-Path $base $Slot
    $st = @(Get-LcdIcdState) | Where-Object { $_.Slot -eq $Slot } | Select-Object -First 1
    $obj = [pscustomobject]@{
        Slot       = $Slot
        TakenAt    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        VendorName = $st.Vendor
        VendorKind = $st.VendorKind
        Flags      = $st.Flags
        Version    = $st.Version
        Applied    = $false
    }
    try {
        $dir = Split-Path $BackupPath -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if (Test-Path $BackupPath) {
            $old = Get-Content $BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($old.Applied) {
                return [pscustomobject]@{ Ok = $false; Message = '已有未还原的 ICD 备份（Applied=true），拒绝覆盖原厂值。请先恢复。'; Obj = $null }
            }
        }
        $obj | ConvertTo-Json -Depth 5 | Set-Content $BackupPath -Encoding UTF8
        return [pscustomobject]@{ Ok = $true; Message = '已备份原厂 ICD'; Obj = $obj }
    } catch {
        return [pscustomobject]@{ Ok = $false; Message = ('备份失败：' + $_.Exception.Message); Obj = $null }
    }
}

function Restore-LcdIcd {
    param([string]$BackupPath)
    # 从备份还原（按记录的 ValueKind 写回）——独立的恢复入口。
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    if (-not (Test-Path $BackupPath)) { return [pscustomobject]@{ Ok=$false; Message='没有 ICD 备份可恢复。' } }
    try {
        $b = Get-Content $BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $key = Join-Path $base $b.Slot
        if ($b.VendorKind -eq 'None') {
            Remove-ItemProperty -Path $key -Name 'OpenGLVendorName' -ErrorAction SilentlyContinue
        } else {
            $kind = [Microsoft.Win32.RegistryValueKind]$b.VendorKind
            $val = if ($kind -eq [Microsoft.Win32.RegistryValueKind]::MultiString) { [string[]]$b.VendorName } else { [string]($b.VendorName -join '') }
            New-ItemProperty -Path $key -Name 'OpenGLVendorName' -Value $val -PropertyType $kind -Force | Out-Null
        }
        if ($null -ne $b.Flags) { New-ItemProperty -Path $key -Name 'OpenGLFlags' -Value ([int]$b.Flags) -PropertyType DWord -Force | Out-Null }
        if ($null -ne $b.Version) { New-ItemProperty -Path $key -Name 'OpenGLVersion' -Value ([int]$b.Version) -PropertyType DWord -Force | Out-Null }
        $b.Applied = $false
        $b | ConvertTo-Json -Depth 5 | Set-Content $BackupPath -Encoding UTF8
        return [pscustomobject]@{ Ok=$true; Message=('已恢复原厂 ICD（槽 '+$b.Slot+'）') }
    } catch {
        return [pscustomobject]@{ Ok=$false; Message=('恢复失败：'+$_.Exception.Message) }
    }
}

function Prepare-LcdIcd {
    param(
        [string]$BackupPath = (Join-Path (Get-ToolboxRoot) 'icd-backup.json')
    )
    # 2026-12-11 加速：在【切屏前】完成只读检测 + 原厂备份，不写注册表。
    # 切屏后调用 Register-LcdIcd -Prepared $prepared，只做写值/回读/标记，缩短黑屏。
    $log = @()
    $fail = {
        param($m)
        [pscustomobject]@{
            Ok=$false; Message=$m; Slot=''; Icd=''; Vendor=@(); Already=$false
            BackupPath=$BackupPath; Log=$log
        }
    }

    # 管理员门必须在备份之前（非管理员写备份会"说谎"）
    if (-not (Test-IcdAdmin)) { return & $fail '需要管理员权限才能准备 LCD/ICD 注册。' }
    $log += '管理员权限：OK'

    # 找 ICD（DriverStore 递归较慢，放在切屏前做）
    $icd = Find-NvIcdPath
    if (-not $icd -or -not (Test-Path $icd)) { return & $fail '找不到 NVIDIA ICD（nvoglv64.dll），无法准备注册。' }
    $log += ('ICD 路径：' + $icd)

    # 找亮机卡槽位：切屏前物理屏还在线，命中率最高
    $owner = Get-DisplayOwnerSlot
    if (-not $owner) { return & $fail '找不到亮机卡（挂物理屏的非 NVIDIA 卡）注册表槽位。' }
    $slot = $owner.Slot
    $log += ('亮机卡槽位：' + $slot + '（' + $owner.DriverDesc + '）')

    $already = @($owner.Vendor | Where-Object { $_ -and ($_ -ieq $icd) }).Count -gt 0
    if ($already) {
        # 已指向目标：不备份、不覆盖任何已有备份状态，避免误伤原厂值
        $log += '当前已指向目标 ICD，切屏后只需复核，无需重写。'
        return [pscustomobject]@{
            Ok=$true; Message='预备完成：ICD 已指向计算卡（切屏后复核即可）'
            Slot=$slot; Icd=$icd; Vendor=$owner.Vendor; Already=$true
            BackupPath=$BackupPath; Log=$log
        }
    }

    # 未指向目标：在切屏前备份原厂值（只写备份文件，不动注册表）
    $bk = Backup-IcdValue -Slot $slot -BackupPath $BackupPath
    if (-not $bk.Ok) { return & $fail $bk.Message }
    $log += $bk.Message
    $log += '预备完成：切屏后只写 MultiString + Flags/Version 并回读。'
    return [pscustomobject]@{
        Ok=$true; Message='预备完成：已检测设备并备份原厂 ICD，等待切屏后写入'
        Slot=$slot; Icd=$icd; Vendor=$owner.Vendor; Already=$false
        BackupPath=$BackupPath; Log=$log
    }
}

function Register-LcdIcd {
    param(
        [string]$BackupPath = (Join-Path (Get-ToolboxRoot) 'icd-backup.json'),
        [object]$Prepared = $null
    )
    $log = @()
    $fail = { param($m) [pscustomobject]@{ Ok=$false; Message=$m; Slot=''; Icd=''; Changed=$false; Log=$log } }

    # 门 1：管理员（碰备份之前）
    if (-not (Test-IcdAdmin)) { return & $fail '需要管理员权限才能写 ICD 注册表。' }
    $log += '管理员权限：OK'

    $backupDone = $false
    $icd = ''
    $slot = ''

    if ($Prepared -and $Prepared.Ok -and $Prepared.Slot -and $Prepared.Icd) {
        # 切屏后快速路径：直接用切屏前预检缓存，省掉 DriverStore 递归扫描 + WMI 查询
        $icd = [string]$Prepared.Icd
        $slot = [string]$Prepared.Slot
        $BackupPath = [string]$Prepared.BackupPath
        if (-not $BackupPath) { $BackupPath = Join-Path (Get-ToolboxRoot) 'icd-backup.json' }
        $log += '使用切屏前预检结果（跳过 DriverStore 扫描 + WMI 拓扑查询，缩短黑屏）'
        if (-not (Test-Path $icd)) { return & $fail ('预备的 ICD 路径已不存在：' + $icd) }

        # 切屏后仍做一次轻量复核：确认槽位存在、当前仍未指向目标才写
        $stNow = @(Get-LcdIcdState) | Where-Object { $_.Slot -eq $slot } | Select-Object -First 1
        if (-not $stNow) { return & $fail ('切屏后复核失败：注册表槽 ' + $slot + ' 不存在') }
        $alreadyNow = @($stNow.Vendor | Where-Object { $_ -and ($_ -ieq $icd) }).Count -gt 0
        if ($alreadyNow) {
            $log += '切屏后复核：已指向目标 ICD，无需重写。'
            return [pscustomobject]@{ Ok=$true; Message='切屏后复核：ICD 已指向计算卡（无需重写）'; Slot=$slot; Icd=$icd; Changed=$false; Log=$log }
        }
        $log += '切屏后复核：尚未指向目标 ICD，执行快速写入。'
        # 预备阶段已备份则不再备份；若预备时判定"已指向"但这里漂移了，则现在补备份
        if ([bool]$Prepared.Already) { $backupDone = $false } else { $backupDone = $true }
    } else {
        # 兼容路径：没有预检对象时走原来的完整检测（供独立脚本调用）
        $icd = Find-NvIcdPath
        if (-not $icd -or -not (Test-Path $icd)) { return & $fail '找不到 NVIDIA ICD（nvoglv64.dll），无法注册。' }
        $log += ('ICD 路径：' + $icd)

        $owner = Get-DisplayOwnerSlot
        if (-not $owner) { return & $fail '找不到亮机卡（挂物理屏的非 NVIDIA 卡）注册表槽位。' }
        $slot = $owner.Slot
        $log += ('亮机卡槽位：' + $slot + '（' + $owner.DriverDesc + '）')

        $already = @($owner.Vendor | Where-Object { $_ -and ($_ -ieq $icd) }).Count -gt 0
        if ($already) {
            $log += '当前已指向目标 ICD，无需重写。'
            return [pscustomobject]@{ Ok=$true; Message='ICD 已指向计算卡（无需重写）'; Slot=$slot; Icd=$icd; Changed=$false; Log=$log }
        }
    }

    # 门 4：备份（已有未还原备份则拒绝）；预备阶段已备份则跳过
    if (-not $backupDone) {
        $bk = Backup-IcdValue -Slot $slot -BackupPath $BackupPath
        if (-not $bk.Ok) { return & $fail $bk.Message }
        $log += $bk.Message
    } else {
        $log += '复用切屏前已完成的原厂备份，跳过黑屏期备份。'
    }

    # 门 5：写（MultiString + Flags/Version）
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    $key = Join-Path $base $slot
    try {
        New-ItemProperty -Path $key -Name 'OpenGLVendorName' -Value ([string[]]@($icd)) -PropertyType MultiString -Force | Out-Null
        New-ItemProperty -Path $key -Name 'OpenGLFlags' -Value 3 -PropertyType DWord -Force | Out-Null
        New-ItemProperty -Path $key -Name 'OpenGLVersion' -Value 1 -PropertyType DWord -Force | Out-Null
        $log += '已写 OpenGLVendorName(MultiString) + Flags=3 + Version=1'
    } catch {
        # 写失败：立即回滚备份
        $null = Restore-LcdIcd -BackupPath $BackupPath
        return & $fail ('写注册表失败，已回滚：' + $_.Exception.Message)
    }

    # 门 6：回读校验
    $st = @(Get-LcdIcdState) | Where-Object { $_.Slot -eq $slot } | Select-Object -First 1
    $readOk = $st -and (@($st.Vendor | Where-Object { $_ -ieq $icd }).Count -gt 0)
    if (-not $readOk) {
        $null = Restore-LcdIcd -BackupPath $BackupPath
        return & $fail '回读校验失败（写入值与读回不符），已回滚。'
    }
    $log += '回读校验：OK'

    # 标记备份 Applied=true
    try {
        $b = Get-Content $BackupPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $b.Applied = $true
        $b | ConvertTo-Json -Depth 5 | Set-Content $BackupPath -Encoding UTF8
    } catch { $log += '（警告）标记备份 Applied 失败，下次注册会拒绝覆盖——请手动处理备份文件。' }

    return [pscustomobject]@{ Ok=$true; Message=('LCD/ICD 已注册：槽 '+$slot+' → 计算卡驱动'); Slot=$slot; Icd=$icd; Changed=$true; Log=$log }
}
