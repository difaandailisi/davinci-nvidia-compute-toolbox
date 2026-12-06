# update.ps1 - 检查更新（只读）：从 GitHub 仓库读取最新 Release，对比本地版本
# 仓库：https://github.com/difaandailisi/davinci-nvidia-compute-toolbox
# 用法：
#   .\update.ps1                      检测；结束时问是否打开仓库页
#   .\update.ps1 -NoPause              GUI 调用：检测，不提问不打开
#   .\update.ps1 -NoPause -Open        GUI 按钮：检测并打开仓库页
param(
    [switch]$NoPause,
    [switch]$Open
)

. (Join-Path $PSScriptRoot 'lib\common.ps1')
$root = Get-ToolboxRoot

$Repo    = 'difaandailisi/davinci-nvidia-compute-toolbox'
$RepoUrl = 'https://github.com/difaandailisi/davinci-nvidia-compute-toolbox'
$RelUrl  = $RepoUrl + '/releases'
$ApiUrl  = 'https://api.github.com/repos/' + $Repo + '/releases/latest'

# 本地版本：优先读 version.txt，缺失时用内置默认
$verFile = Join-Path $root 'version.txt'
$local = 'v1.0'
if (Test-Path $verFile) {
    $v = (Get-Content $verFile -Raw -ErrorAction SilentlyContinue).Trim()
    if ($v) { $local = $v }
}

HR
Say '      检查更新（只读 · 不改系统）'
HR
Info ('仓库：' + $RepoUrl)
Info ('本地版本：' + $local)

# PowerShell 5.1 默认 TLS 可能不含 1.2，GitHub API 需要
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

$latest = $null
$status = 'network-error'
try {
    $r = Invoke-RestMethod -Uri $ApiUrl -Headers @{'User-Agent' = 'DaVinciComputeToolbox'} -TimeoutSec 10 -ErrorAction Stop
    if ($r -and $r.tag_name) { $latest = [string]$r.tag_name; $status = 'found' }
    else { $status = 'empty' }
} catch {
    $code = $null
    if ($_.Exception.Response) { try { $code = [int]$_.Exception.Response.StatusCode } catch {} }
    if ($code -eq 404) { $status = 'no-release' }
}

switch ($status) {
    'found' {
        Ok ('最新发布：' + $latest)
        if ($latest -eq $local) { Ok '已是最新版本。' }
        else { Warn ('本地 ' + $local + ' → 最新 ' + $latest + '，建议到发布页更新。') }
        Info ('发布页：' + $RelUrl)
    }
    'no-release' {
        Info '仓库目前还没有正式 Release，可先看 README 与提交记录。'
        Info ('打开仓库：' + $RepoUrl)
    }
    'empty' {
        Info 'GitHub 返回空数据，请打开仓库页手动查看。'
        Info ('打开仓库：' + $RepoUrl)
    }
    'network-error' {
        Warn '网络不可用或 GitHub 访问失败，未取到版本信息。'
        Info ('可手动打开：' + $RelUrl)
    }
}
HR

if ($Open) {
    try { Start-Process $RepoUrl; Ok '已在浏览器打开仓库页面' }
    catch { Warn ('自动打开失败，请手动复制：' + $RepoUrl) }
} elseif (-not $NoPause) {
    Say ''
    $ans = Read-Host '  按回车打开仓库页面（输入 n 跳过）'
    if ($ans.Trim().ToLower() -ne 'n') {
        try { Start-Process $RepoUrl } catch { Warn ('请手动打开：' + $RepoUrl) }
    }
}
