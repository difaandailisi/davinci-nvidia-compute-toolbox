# zako-return-guard.ps1 - 兼容旧入口：转发到通用退出守卫 vdd-exit-guard.ps1
# 新逻辑（MTT / Zako 通用）都在 vdd-exit-guard.ps1，本文件保留只为不破坏旧引用。
param(
    [Parameter(Mandatory=$true)][int]$ResolvePid
)
& (Join-Path $PSScriptRoot 'vdd-exit-guard.ps1') -ResolvePid $ResolvePid -Target 'Zako'
