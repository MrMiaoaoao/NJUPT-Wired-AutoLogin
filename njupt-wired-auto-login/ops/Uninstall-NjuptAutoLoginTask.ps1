#requires -Version 5.1
<#
.SYNOPSIS
    注销 NJUPT 有线自动登录的计划任务（不删除 .conf、日志或上游文件）。

.DESCRIPTION
    - 只注销任务 NJUPT-Wired-AutoLogin；任务不存在时视为成功（幂等）。
    - 默认保留 ops\runtime.json；传入 -RemoveRuntimeConfig 才删除该文件。
    - 永不删除 njupt_autologin.conf、ops\supervisor.log*、ops\supervisor-state.json、
      ops\AUTO_LOGIN_PAUSED.txt、ops\temp 或上游任何文件。
    - 不改网络、hosts、PATH、网卡或上游自启动项；不停止/启动任何 Python 进程。
      注销后已在运行的一轮调度可能自然结束（最长约 3 分钟），但不会再产生新触发。
#>
[CmdletBinding()]
param(
    [switch]$RemoveRuntimeConfig
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$taskName = 'NJUPT-Wired-AutoLogin'
$opsDir = $PSScriptRoot
$runtimePath = Join-Path $opsDir 'runtime.json'

Import-Module -Name ScheduledTasks -ErrorAction Stop

$existingTask = $null
try {
    $existingTask = Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
} catch {
    # 任务不存在是正常的幂等卸载场景；其它错误（例如访问被拒）必须如实抛出。
    $isNotFound = ($_.FullyQualifiedErrorId -like '*NotFound*') -or
        ($_.CategoryInfo.Category -eq [System.Management.Automation.ErrorCategory]::ObjectNotFound)
    if (-not $isNotFound) { throw }
    $existingTask = $null
}

if ($null -ne $existingTask) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction Stop
    Write-Host "已注销计划任务：$taskName"
} else {
    Write-Host "计划任务不存在，无需注销：$taskName"
}

if ($RemoveRuntimeConfig) {
    if ([System.IO.File]::Exists($runtimePath)) {
        [System.IO.File]::Delete($runtimePath)
        Write-Host "已删除 runtime.json：$runtimePath"
    } else {
        Write-Host "runtime.json 不存在，无需删除：$runtimePath"
    }
} else {
    Write-Host "已保留 runtime.json：$runtimePath（需要删除时加 -RemoveRuntimeConfig）"
}

Write-Host '已保留：njupt_autologin.conf、ops\supervisor.log*、ops\supervisor-state.json、ops\AUTO_LOGIN_PAUSED.txt、ops\temp 与上游文件。'
Write-Host '手动恢复：浏览器打开 p.njupt.edu.cn 按门户提示登录；本工具没有修改任何网络配置。需要重新自动调度时，按 ops\README.md 重新运行 Install-NjuptAutoLoginTask.ps1。'
