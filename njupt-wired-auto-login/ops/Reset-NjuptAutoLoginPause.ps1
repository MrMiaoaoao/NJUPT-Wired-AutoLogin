#requires -Version 5.1
<#
.SYNOPSIS
    人工复位 NJUPT 自动登录：只删除 ops\supervisor-state.json 与 ops\AUTO_LOGIN_PAUSED.txt。

.DESCRIPTION
    - 必须在修好导致暂停的原因之后由人工运行（例如改对 .conf、恢复网络、修复磁盘/ACL）。
    - 本脚本只操作 ops 目录下这两个固定状态文件，不删除日志、runtime.json、.conf 或上游文件。
    - 复位后下一次计划任务触发会以“首次运行”重新开始；若原因未修复，会再次计数/暂停。
    - 支持 -WhatIf 查看将删除什么；如当前有调度轮次正在运行，请等它结束（最长约 3 分钟）再复位。
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$opsDir = [System.IO.Path]::GetFullPath($PSScriptRoot)
$opsPrefix = $opsDir.TrimEnd('\') + '\'
$targets = @(
    (Join-Path $opsDir 'supervisor-state.json'),
    (Join-Path $opsDir 'AUTO_LOGIN_PAUSED.txt')
)

foreach ($target in $targets) {
    $full = [System.IO.Path]::GetFullPath($target)
    # 防御性校验：只允许删除 ops 目录下这两个精确文件名，绝不跟随其它路径。
    if (-not $full.StartsWith($opsPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "拒绝删除 ops 目录之外的文件：$full"
    }
    $leaf = [System.IO.Path]::GetFileName($full)
    if ($leaf -ne 'supervisor-state.json' -and $leaf -ne 'AUTO_LOGIN_PAUSED.txt') {
        throw "拒绝删除非复位目标文件：$full"
    }
    if ([System.IO.Directory]::Exists($full)) {
        throw "状态路径是目录而非文件，未自动删除，请人工检查：$full"
    }
    if (-not [System.IO.File]::Exists($full)) {
        Write-Host "不存在，无需删除：$full"
        continue
    }
    if ($PSCmdlet.ShouldProcess($full, '删除自动登录状态/暂停标记')) {
        [System.IO.File]::Delete($full)
        Write-Host "已删除：$full"
    }
}

if ($WhatIfPreference) {
    Write-Host '（-WhatIf：以上仅预览，未实际删除任何文件。）'
} else {
    Write-Host '复位完成：仅处理了 ops\supervisor-state.json 与 ops\AUTO_LOGIN_PAUSED.txt；日志、runtime.json、.conf 均未改动。'
    Write-Host '下一次计划任务触发时会重新尝试；请确认暂停原因已经修复（见 ops\supervisor.log 与 ops\README.md）。'
}
