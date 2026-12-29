#requires -Version 5.1
<#
.SYNOPSIS
    注册/更新 NJUPT 有线自动登录的 Windows 计划任务（仅配置，不启动任务）。

.DESCRIPTION
    - 任务名固定为 NJUPT-Wired-AutoLogin。
    - 当前用户 AtLogOn + 从下一分钟开始每 1 分钟重复（indefinite）；
      MultipleInstances=IgnoreNew、ExecutionTimeLimit=3 分钟、电池策略、StartWhenAvailable。
    - 主体当前用户 Interactive + Limited；动作是系统自带 Windows PowerShell 5.1 运行
      同目录的 NjuptAutoLoginSupervisor.ps1，工作目录为 ops。
    - 先校验 -PythonExe（绝对路径、文件名为 python.exe、文件存在、不是 DSH 自带运行时），
      再以 UTF-8 无 BOM 写入 ops\runtime.json；不调用 Python、不读取 .conf/密码。
    - 幂等：同名任务用 -Force 重注册，不启动任务、不调用 Start-ScheduledTask。
    - 不删除/修改 supervisor-state.json、supervisor.log、AUTO_LOGIN_PAUSED.txt 或上游文件。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$PythonExe
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$taskName = 'NJUPT-Wired-AutoLogin'
$opsDir = $PSScriptRoot
$runtimePath = Join-Path $opsDir 'runtime.json'
$supervisorPath = Join-Path $opsDir 'NjuptAutoLoginSupervisor.ps1'
$upstreamPath = Join-Path (Split-Path -Parent $opsDir) 'njupt_autologin.py'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

# ---------------------------------------------------------------------------
# 1) 校验 Python 绝对路径（只做路径/文件检查，绝不执行它）
# ---------------------------------------------------------------------------
$candidate = $PythonExe.Trim()
if ([string]::IsNullOrWhiteSpace($candidate)) { throw '-PythonExe 不能为空。' }
if (-not [System.IO.Path]::IsPathRooted($candidate)) {
    throw "-PythonExe 必须是绝对路径（例如 D:\workspace\NJUPT-Wired-AutoLogin\runtime\python312\python.exe）：$candidate"
}
try {
    $resolvedPython = [System.IO.Path]::GetFullPath($candidate)
} catch {
    throw "-PythonExe 不是有效的 Windows 路径：$candidate"
}
if ($resolvedPython.IndexOf('"') -ge 0) { throw '-PythonExe 路径不能包含双引号。' }
if (-not [string]::Equals([System.IO.Path]::GetFileName($resolvedPython), 'python.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "-PythonExe 必须指向 python.exe 文件：$resolvedPython"
}
if (-not [System.IO.File]::Exists($resolvedPython)) {
    throw "-PythonExe 指向的文件不存在：$resolvedPython"
}
# Plan §4.3：必须使用官方 python.org 安装的独立 Python，不能借用 DSH 自带运行时。
if ($resolvedPython -match '(?i)(^|\\)\.dsh(\\|$)') {
    throw "不能使用 DSH 自带/依赖目录中的 Python（.dsh 路径），请用官方 python.org 安装的 python.exe：$resolvedPython"
}

if (-not [System.IO.File]::Exists($supervisorPath)) { throw "找不到调度外壳：$supervisorPath" }
if (-not [System.IO.File]::Exists($upstreamPath)) { throw "找不到原版上游脚本：$upstreamPath" }
$winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not [System.IO.File]::Exists($winPs)) { throw "找不到 Windows PowerShell 5.1 绝对路径：$winPs" }
$pythonwExe = Join-Path (Split-Path -Parent $resolvedPython) 'pythonw.exe'
$launcherPath = Join-Path $opsDir 'launch_supervisor_hidden.pyw'
$useSilentLauncher = ([System.IO.File]::Exists($pythonwExe) -and [System.IO.File]::Exists($launcherPath))

# ---------------------------------------------------------------------------
# 2) 加载系统自带 ScheduledTasks 模块，并构造任务对象（尚未产生注册副作用）
# ---------------------------------------------------------------------------
Import-Module -Name ScheduledTasks -ErrorAction Stop

$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$atLogOn = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
# 不给 -RepetitionDuration：按 Task Scheduler 语义表示无限期重复；首次边界设在 1 分钟后，
# 安装脚本本身不会立刻触发任务。
$repeatTrigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) -RepetitionInterval (New-TimeSpan -Minutes 1)
$triggers = @($atLogOn, $repeatTrigger)

$settings = New-ScheduledTaskSettingsSet `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 3) `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable
$principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Limited
if ($useSilentLauncher) {
    $actionExe = $pythonwExe
    $arguments = '-B "{0}"' -f $launcherPath
} else {
    $actionExe = $winPs
    $arguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $supervisorPath
}
$action = New-ScheduledTaskAction -Execute $actionExe -Argument $arguments -WorkingDirectory $opsDir
$description = 'NJUPT wired auto-login: non-authentication scheduling wrapper for njupt_autologin.py (--once/--test only).'
$task = New-ScheduledTask -Action $action -Trigger $triggers -Settings $settings -Principal $principal -Description $description

# ---------------------------------------------------------------------------
# 3) 原子写入 ops/runtime.json（UTF-8 无 BOM，只含 pythonExe）
# ---------------------------------------------------------------------------
$runtimeJson = ([ordered]@{ pythonExe = $resolvedPython } | ConvertTo-Json -Compress)
$runtimeTemp = $runtimePath + '.tmp-' + [Guid]::NewGuid().ToString('N')
try {
    [System.IO.File]::WriteAllText($runtimeTemp, $runtimeJson, $utf8NoBom)
    if ([System.IO.File]::Exists($runtimePath)) {
        # Windows PowerShell 5.1 中 $null 会被转换成空字符串；必须传 [NullString]::Value。
        [System.IO.File]::Replace($runtimeTemp, $runtimePath, [NullString]::Value, $true)
    } else {
        [System.IO.File]::Move($runtimeTemp, $runtimePath)
    }
} finally {
    if ([System.IO.File]::Exists($runtimeTemp)) { try { [System.IO.File]::Delete($runtimeTemp) } catch { } }
}

# ---------------------------------------------------------------------------
# 4) 幂等注册/更新（同名任务覆盖）；不启动任务
# ---------------------------------------------------------------------------
try {
    [void](Register-ScheduledTask -TaskName $taskName -InputObject $task -Force -ErrorAction Stop)
} catch {
    throw ("注册计划任务失败（可能需要在当前用户自己的提升 PowerShell 中运行；runtime.json 已更新，修正后重新运行本脚本）：" + $_.Exception.Message)
}

Write-Host "已注册/更新计划任务：$taskName"
Write-Host ("  运行身份：{0}（Interactive / Limited）" -f $currentUser)
Write-Host ("  任务动作：{0} {1}" -f $actionExe, $arguments)
Write-Host ("  工作目录：{0}" -f $opsDir)
Write-Host ("  runtime.json（UTF-8 无 BOM）：{0}" -f $runtimePath)
Write-Host '安装脚本没有启动任务、没有运行 Python、没有读取 njupt_autologin.conf/密码；登录是否成功只能由后续日志/门户核验。'
