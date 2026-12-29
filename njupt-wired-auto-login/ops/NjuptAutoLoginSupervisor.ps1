#requires -Version 5.1
<#
.SYNOPSIS
    NJUPT 有线自动登录的“非认证调度外壳”（PowerShell 5.1）。

.DESCRIPTION
    只做进程调度、固定文本分类、状态持久化、日志脱敏/轮转和调用上游原版 CLI。
    不读取 njupt_autologin.conf，不读取/保存/输出任何凭据，不实现任何网络或认证逻辑。
    唯一执行的脚本是同级上一级目录中的原版 njupt_autologin.py，且只传 --once / --test。

    生产任务不传任何参数，全部使用默认值：
      --once 超时 75000 ms，--test 超时 30000 ms，状态/日志/temp 均在 ops/。
    其余路径/超时参数只用于隔离夹具测试；计划任务安装脚本不会传它们。

.NOTES
    正常调度判定（包括上游失败计数、暂停、冷却、离线）以脚本退出码 0 结束；
    只有外壳内部异常或状态写入失败才退出 1。退出码 0 不代表登录成功，必须看状态和日志。
#>
[CmdletBinding()]
param(
    # 路径默认值在脚本底部（仅直接运行时）用 $PSScriptRoot 填充；点源测试不需要。
    [string]$RuntimeConfigPath,
    [string]$StatePath,
    [string]$LogPath,
    [string]$TempDir,
    [string]$PauseMarkerPath,
    [AllowNull()][AllowEmptyString()][string]$PythonExe,
    # 以下两个超时覆盖仅用于脱敏夹具测试；默认值即 Plan §4.1 的生产值。
    [ValidateRange(100, 600000)][int]$OnceTimeoutMs = 75000,
    [ValidateRange(100, 600000)][int]$TestTimeoutMs = 30000
)

Set-StrictMode -Version 2.0

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$script:InvariantCulture = [System.Globalization.CultureInfo]::InvariantCulture
$script:LogMaxBytes = [int64](2 * 1024 * 1024)
$script:LastAclWarning = $null
$script:UtcFormat = "yyyy-MM-dd'T'HH:mm:ss.fff'Z'"

# ---------------------------------------------------------------------------
# 时间、状态与校验
# ---------------------------------------------------------------------------

function Get-UtcText {
    param([DateTimeOffset]$Time)
    return $Time.UtcDateTime.ToString($script:UtcFormat, $script:InvariantCulture)
}

function Test-UtcTimestamp {
    param([AllowNull()]$Value)
    if ($Value -isnot [string]) { return $false }
    if ($Value -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?Z$') { return $false }
    $parsed = [DateTimeOffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    return [DateTimeOffset]::TryParse($Value, $script:InvariantCulture, $styles, [ref]$parsed)
}

function ConvertFrom-UtcText {
    param([string]$Value)
    $parsed = [DateTimeOffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal
    if ([DateTimeOffset]::TryParse($Value, $script:InvariantCulture, $styles, [ref]$parsed)) { return $parsed }
    throw "Invalid UTC timestamp in state: $Value"
}

function Test-IsJsonInteger {
    param($Value)
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [int16] -or $Value -is [byte])
}

function New-InitialSupervisorState {
    return [ordered]@{
        schemaVersion  = 1
        failures       = 0
        paused         = $false
        pauseReason    = $null
        pausedAt       = $null
        nextEligibleAt = $null
        lastFailureAt  = $null
        lastSuccessAt  = $null
        lastCompletedAt = $null
        lastDecision   = $null
        inflight       = $null
    }
}

function Test-SupervisorStateObject {
    # 返回 $null 表示合法；否则返回不含原始状态内容的错误代码。
    param([AllowNull()]$Obj)
    if ($null -eq $Obj) { return 'state_not_object' }
    if ($Obj.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') { return 'state_not_object' }

    $required = @(
        'schemaVersion', 'failures', 'paused', 'pauseReason', 'pausedAt',
        'nextEligibleAt', 'lastFailureAt', 'lastSuccessAt', 'lastCompletedAt',
        'lastDecision', 'inflight'
    )
    foreach ($name in $required) {
        if ($null -eq $Obj.PSObject.Properties[$name]) { return "missing_field:$name" }
    }

    $schemaVersion = $Obj.PSObject.Properties['schemaVersion'].Value
    if (-not (Test-IsJsonInteger $schemaVersion) -or [int]$schemaVersion -ne 1) { return 'invalid_schemaVersion' }

    $failures = $Obj.PSObject.Properties['failures'].Value
    if (-not (Test-IsJsonInteger $failures)) { return 'invalid_failures' }
    $failureCount = [int]$failures
    if ($failureCount -lt 0 -or $failureCount -gt 3) { return 'invalid_failures' }

    $paused = $Obj.PSObject.Properties['paused'].Value
    if ($paused -isnot [bool]) { return 'invalid_paused' }

    $pauseReason = $Obj.PSObject.Properties['pauseReason'].Value
    $pausedAt = $Obj.PSObject.Properties['pausedAt'].Value
    $nextEligibleAt = $Obj.PSObject.Properties['nextEligibleAt'].Value
    $inflight = $Obj.PSObject.Properties['inflight'].Value

    if ($paused) {
        if ($failureCount -lt 1) { return 'paused_without_failures' }
        if ($pauseReason -isnot [string] -or [string]::IsNullOrWhiteSpace($pauseReason)) { return 'invalid_pauseReason' }
        if (-not (Test-UtcTimestamp $pausedAt)) { return 'invalid_pausedAt' }
        if ($null -ne $nextEligibleAt) { return 'paused_with_nextEligibleAt' }
        if ($null -ne $inflight) { return 'paused_with_inflight' }
    } else {
        if ($failureCount -gt 2) { return 'too_many_failures_without_pause' }
        if ($null -ne $pauseReason) { return 'pauseReason_set_while_running' }
        if ($null -ne $pausedAt) { return 'pausedAt_set_while_running' }
        if ($failureCount -eq 0 -and $null -ne $nextEligibleAt) { return 'nextEligibleAt_without_failures' }
        if ($null -ne $nextEligibleAt -and -not (Test-UtcTimestamp $nextEligibleAt)) { return 'invalid_nextEligibleAt' }
    }

    foreach ($name in @('lastFailureAt', 'lastSuccessAt', 'lastCompletedAt')) {
        $value = $Obj.PSObject.Properties[$name].Value
        if ($null -ne $value -and -not (Test-UtcTimestamp $value)) { return "invalid_$name" }
    }

    $lastDecision = $Obj.PSObject.Properties['lastDecision'].Value
    if ($null -ne $lastDecision) {
        if ($lastDecision -isnot [string] -or [string]::IsNullOrWhiteSpace($lastDecision)) { return 'invalid_lastDecision' }
    }

    if ($null -ne $inflight) {
        if ($inflight.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') { return 'invalid_inflight' }
        $startedProp = $inflight.PSObject.Properties['startedAt']
        if ($null -eq $startedProp -or -not (Test-UtcTimestamp $startedProp.Value)) { return 'invalid_inflight_startedAt' }
    }

    return $null
}

function ConvertTo-SupervisorState {
    param($Obj)
    $state = New-InitialSupervisorState
    $state.failures = [int]$Obj.failures
    $state.paused = [bool]$Obj.paused
    $state.pauseReason = $Obj.pauseReason
    $state.pausedAt = $Obj.pausedAt
    $state.nextEligibleAt = $Obj.nextEligibleAt
    $state.lastFailureAt = $Obj.lastFailureAt
    $state.lastSuccessAt = $Obj.lastSuccessAt
    $state.lastCompletedAt = $Obj.lastCompletedAt
    $state.lastDecision = $Obj.lastDecision
    if ($null -ne $Obj.inflight) {
        $state.inflight = [ordered]@{ startedAt = [string]$Obj.inflight.startedAt }
    }
    return $state
}

# ---------------------------------------------------------------------------
# ACL、日志与诊断脱敏
# ---------------------------------------------------------------------------

function Protect-SupervisorPath {
    # 仅授予当前用户、SYSTEM、Administrators 完全控制；屏蔽继承。尽力而为，
    # 失败只记录异常类型（例如受限沙箱令牌无 WRITE_DAC），不把任何凭据写入日志。
    param([string]$Path, [switch]$Directory)
    try {
        $userSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $systemSid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::LocalSystemSid, $null)
        $adminsSid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::BuiltinAdministratorsSid, $null)
        $sids = @($userSid, $systemSid, $adminsSid)

        if ($Directory) { $acl = [System.IO.Directory]::GetAccessControl($Path) }
        else { $acl = [System.IO.File]::GetAccessControl($Path) }
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($rule in @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))) {
            [void]$acl.RemoveAccessRuleSpecific($rule)
        }
        foreach ($sid in $sids) {
            $accessRule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                $sid,
                [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.AccessControlType]::Allow
            )
            $acl.AddAccessRule($accessRule)
        }
        if ($Directory) { [System.IO.Directory]::SetAccessControl($Path, $acl) }
        else { [System.IO.File]::SetAccessControl($Path, $acl) }
        return $true
    } catch {
        if ($null -eq $script:LastAclWarning) {
            $aclException = $_.Exception
            while ($null -ne $aclException.InnerException) { $aclException = $aclException.InnerException }
            $script:LastAclWarning = $aclException.GetType().Name
        }
        return $false
    }
}

function Write-Utf8FileAtomic {
    # 同目录临时文件 + Flush(true) + Replace/Move，UTF-8 无 BOM。
    param([string]$Path, [string]$Text)
    $directory = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrEmpty($directory) -and -not [System.IO.Directory]::Exists($directory)) {
        [void][System.IO.Directory]::CreateDirectory($directory)
    }
    $tempPath = $Path + '.tmp-' + [Guid]::NewGuid().ToString('N')
    try {
        $bytes = $script:Utf8NoBom.GetBytes($Text)
        $stream = New-Object System.IO.FileStream(
            $tempPath,
            [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None
        )
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally {
            $stream.Dispose()
        }
        [void](Protect-SupervisorPath -Path $tempPath)
        if ([System.IO.File]::Exists($Path)) {
            # Windows PowerShell 5.1 会把 $null 转成空字符串，必须用 NullString 才是真正的 null backup。
            [System.IO.File]::Replace($tempPath, $Path, [NullString]::Value, $true)
        } else {
            [System.IO.File]::Move($tempPath, $Path)
        }
    } finally {
        if ([System.IO.File]::Exists($tempPath)) {
            try { [System.IO.File]::Delete($tempPath) } catch { }
        }
    }
}

function Write-SupervisorState {
    param([string]$Path, $State)
    $json = $State | ConvertTo-Json -Depth 5
    Write-Utf8FileAtomic -Path $Path -Text $json
}

function Invoke-SupervisorLogRotation {
    # exact：supervisor.log -> supervisor.log.1 -> supervisor.log.2，仅保留两份旧日志。
    param([string]$Path)
    if (-not [System.IO.File]::Exists($Path)) { return }
    $length = (New-Object System.IO.FileInfo($Path)).Length
    if ($length -le $script:LogMaxBytes) { return }
    $log1 = $Path + '.1'
    $log2 = $Path + '.2'
    if ([System.IO.File]::Exists($log2)) { [System.IO.File]::Delete($log2) }
    if ([System.IO.File]::Exists($log1)) { [System.IO.File]::Move($log1, $log2) }
    [System.IO.File]::Move($Path, $log1)
}

function Add-SupervisorLogLine {
    param([string]$Path, [AllowEmptyString()][string]$Line)
    $directory = [System.IO.Path]::GetDirectoryName($Path)
    if (-not [string]::IsNullOrEmpty($directory) -and -not [System.IO.Directory]::Exists($directory)) {
        [void][System.IO.Directory]::CreateDirectory($directory)
    }
    Invoke-SupervisorLogRotation -Path $Path
    if (-not [System.IO.File]::Exists($Path)) {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
        $stream.Dispose()
    }
    [void](Protect-SupervisorPath -Path $Path)
    [System.IO.File]::AppendAllText($Path, $Line + "`r`n", $script:Utf8NoBom)
}

function ConvertTo-SanitizedDiagnosticText {
    # 只做“减少泄露”的输出脱敏（不是网络/URL 处理，也不解析门户响应）：
    #   1) 上游打印的“尝试登录 <账号>”整段遮成“尝试登录 ***”；
    #   2) 任何 http(s) URL 与残余查询串都遮掉（防御上游异常/网关 msg 带出请求 URL）；
    #   3) 去掉可能污染日志的控制字符。
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ($null -eq $Text) { return '' }
    $safe = $Text
    $safe = [regex]::Replace($safe, '尝试登录[^\S\r\n]+[^\r\n]+', '尝试登录 ***')
    $safe = [regex]::Replace($safe, '(?i)https?://[^\s<>"''\)\]\}）】]+', '[URL已隐去]')
    $safe = [regex]::Replace($safe, '\?[^\s''"<>]+', '?…')
    $safe = [regex]::Replace($safe, '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '')
    return $safe
}

function Add-SupervisorDiagnostic {
    param(
        [string]$LogPath,
        [string]$Phase,
        [string]$Stream,
        [AllowNull()][AllowEmptyString()][string]$Text
    )
    if ([string]::IsNullOrEmpty($Text)) { return }
    $safe = ConvertTo-SanitizedDiagnosticText -Text $Text
    $timestamp = Get-UtcText ([DateTimeOffset]::UtcNow)
    foreach ($part in [regex]::Split($safe, "\r\n|\n|\r")) {
        if ([string]::IsNullOrWhiteSpace($part)) { continue }
        Add-SupervisorLogLine -Path $LogPath -Line ("{0} diag phase={1} stream={2} {3}" -f $timestamp, $Phase, $Stream, $part)
    }
}

function Write-SupervisorPauseMarker {
    param(
        [string]$Path,
        [string]$Reason,
        [string]$UtcTimestamp,
        [int]$Failures
    )
    $reasonText = switch ($Reason) {
        'failure_limit' { '连续失败达到上限（第 3 次失败，已进入暂停）' }
        'credential_error' { '上游报告账号/密码/运营商类确定性错误，立即暂停' }
        'state_corrupt' { '状态文件损坏/不可解析，fail-closed 暂停' }
        default { '暂停（原因代码见下方）' }
    }
    $lines = @(
        'NJUPT-Wired-AutoLogin 自动调度已暂停 (paused)'
        "时间(UTC): $UtcTimestamp"
        "失败计数: $Failures"
        "原因代码: $Reason"
        "原因: $reasonText"
        ''
        '自动调度不会启动上游认证程序，直到操作者人工处理并复位状态。'
        '请人工查看 supervisor.log、上游配置（如有必要，由用户本人编辑）、网络链路和本机时间。'
        '请勿在本文件、日志或任务定义中写入密码。'
        ''
        '人工恢复：修复问题后，删除 supervisor-state.json（推荐同时删除本文件）；'
        '下一次计划任务触发会以首次运行重新开始。仅删除 state 即可恢复，过期的本文件会被外壳清理。'
    )
    Write-Utf8FileAtomic -Path $Path -Text ($lines -join "`r`n")
}

# ---------------------------------------------------------------------------
# 固定文本分类（只针对已核对的上游原版输出；不访问网络）
# ---------------------------------------------------------------------------

function Get-OnceOutputClassification {
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return 'unknown' }
    $t = $Text.TrimStart([char]0xFEFF)

    # 确定性凭据/运营商错误：上游在登录失败消息里包含 账号/密码/运营商，
    # 并会打印“账号或运营商错误…”。必须优先于 exit code 判断，立即暂停。
    if ($t.Contains('账号或运营商错误，停止重试；请检查 suffix 配置') -or
        $t.Contains('账号或运营商错误,停止重试;请检查 suffix 配置') -or
        $t -match '账号或运营商错误[，,]\s*停止重试[；;]\s*请检查\s*suffix\s*配置' -or
        $t -match '登录失败[:：][^\r\n]*(?:账号|密码|运营商)') {
        return 'credential_error'
    }

    if ($t -match '登录[:：]\s*(?:登录成功|终端 IP 已在线)') { return 'login_success' }
    if ($t.Contains('探测: 在线')) { return 'online' }

    if ($t -match '登录[:：]\s*登录失败') { return 'login_failed' }
    if ($t -match '(?m)^[ \t]*(?:\[[^\]\r\n]+\][ \t]*)?登录[:：]') { return 'login_failed' }

    if ($t.Contains('探测: 离线')) { return 'offline' }

    # 只有这些“链路断”提示的纯输出才属于不计数、不清零的离线态。
    $lines = @([regex]::Split($t, "\r\n|\n|\r") | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($lines.Count -gt 0) {
        $pattern = '^(?:\[\d{1,2}(?::\d{2}){1,2}\][ \t]*)?(?:链路断|链路不可达[，,][ \t]*等待网络恢复|等待网络恢复|静默时段且链路断(?:[，,][ \t]*跳过登录)?)$'
        $allNeutral = $true
        foreach ($line in $lines) {
            if ($line.Trim() -notmatch $pattern) { $allNeutral = $false; break }
        }
        if ($allNeutral) { return 'offline' }
    }

    return 'unknown'
}

# ---------------------------------------------------------------------------
# 运行时配置解析
# ---------------------------------------------------------------------------

function Resolve-PythonExecutable {
    param(
        [AllowNull()][AllowEmptyString()][string]$OverridePythonExe,
        [string]$RuntimeConfigPath
    )
    $candidate = $null
    $reason = 'python_invalid'
    $detail = $null

    if (-not [string]::IsNullOrWhiteSpace($OverridePythonExe)) {
        $candidate = $OverridePythonExe.Trim()
    } else {
        $reason = 'runtime_invalid'
        if (-not [System.IO.File]::Exists($RuntimeConfigPath)) {
            return [pscustomobject]@{ Ok = $false; Path = $null; Reason = 'runtime_missing'; Detail = 'runtime config not found' }
        }
        try {
            $bytes = [System.IO.File]::ReadAllBytes($RuntimeConfigPath)
            $raw = $script:Utf8Strict.GetString($bytes)
            if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
            $obj = $raw | ConvertFrom-Json -ErrorAction Stop
        } catch {
            return [pscustomobject]@{ Ok = $false; Path = $null; Reason = 'runtime_invalid'; Detail = 'runtime config is not valid UTF-8 JSON' }
        }
        if ($null -eq $obj -or $obj.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') {
            return [pscustomobject]@{ Ok = $false; Path = $null; Reason = 'runtime_invalid'; Detail = 'runtime config root is not an object' }
        }
        $prop = $obj.PSObject.Properties['pythonExe']
        if ($null -eq $prop -or $prop.Value -isnot [string] -or [string]::IsNullOrWhiteSpace($prop.Value)) {
            return [pscustomobject]@{ Ok = $false; Path = $null; Reason = 'runtime_invalid'; Detail = 'runtime config pythonExe is missing or invalid' }
        }
        $candidate = $prop.Value.Trim()
    }

    try {
        if (-not [System.IO.Path]::IsPathRooted($candidate)) {
            return [pscustomobject]@{ Ok = $false; Path = $null; Reason = $reason; Detail = 'python path must be absolute' }
        }
        $full = [System.IO.Path]::GetFullPath($candidate)
        if (-not [string]::Equals([System.IO.Path]::GetFileName($full), 'python.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
            return [pscustomobject]@{ Ok = $false; Path = $null; Reason = $reason; Detail = 'python path must point to python.exe' }
        }
        if (-not [System.IO.File]::Exists($full)) {
            return [pscustomobject]@{ Ok = $false; Path = $null; Reason = $reason; Detail = 'python executable not found' }
        }
        return [pscustomobject]@{ Ok = $true; Path = $full; Reason = $null; Detail = $null }
    } catch {
        return [pscustomobject]@{ Ok = $false; Path = $null; Reason = $reason; Detail = 'python path validation failed' }
    }
}

# ---------------------------------------------------------------------------
# 上游进程（唯一允许的子进程：python.exe ... --once / --test；超时用 taskkill /T /F）
# ---------------------------------------------------------------------------

function Invoke-UpstreamProcess {
    param(
        [string]$PythonExe,
        [string]$UpstreamScript,
        [string]$WorkingDirectory,
        [ValidateSet('once', 'test')][string]$Mode,
        [int]$TimeoutMs,
        [string]$TempDir
    )

    $result = [ordered]@{
        Launched      = $false
        ExitCode      = $null
        TimedOut      = $false
        Stdout        = ''
        Stderr        = ''
        StdoutDecoded = $true
        StderrDecoded = $true
        StdoutBytes   = 0
        StderrBytes   = 0
        DurationMs    = [int64]0
        Error         = $null
        KillError     = $null
    }

    if (-not [System.IO.Directory]::Exists($TempDir)) {
        [void][System.IO.Directory]::CreateDirectory($TempDir)
    }
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $previousUtf8 = [System.Environment]::GetEnvironmentVariable('PYTHONUTF8', 'Process')
    $previousIo = [System.Environment]::GetEnvironmentVariable('PYTHONIOENCODING', 'Process')
    $process = $null
    $stdoutTask = $null
    $stderrTask = $null
    try {
        [System.Environment]::SetEnvironmentVariable('PYTHONUTF8', '1', 'Process')
        [System.Environment]::SetEnvironmentVariable('PYTHONIOENCODING', 'utf-8', 'Process')

        # 只调用上游公开 CLI。两路管道各自异步拷贝原始字节到 MemoryStream，避免管道
        # 写满造成死锁；不经过 StreamReader 的编码/BOM 自动检测（它会把 FF FE 当成
        # UTF-16LE BOM 而不报错），字节收齐后由 $script:Utf8Strict 严格解码。
        # 不落盘原始 stdout/stderr（避免账号或无效字节进入日志/temp）。
        $argLine = '-X utf8 -u "{0}" --{1}' -f $UpstreamScript, $Mode
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $PythonExe
        $startInfo.Arguments = $argLine
        $startInfo.WorkingDirectory = $WorkingDirectory
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $startInfo

        $started = $false
        try {
            $started = $process.Start()
            if (-not $started) { $result.Error = 'launch: Process.Start returned false' }
        } catch {
            $result.Error = 'launch: ' + $_.Exception.GetType().FullName + ': ' + $_.Exception.Message
        }

        if ($started) {
            $result.Launched = $true
            $stdoutBuffer = New-Object System.IO.MemoryStream
            $stderrBuffer = New-Object System.IO.MemoryStream
            $stdoutTask = $process.StandardOutput.BaseStream.CopyToAsync([System.IO.Stream]$stdoutBuffer)
            $stderrTask = $process.StandardError.BaseStream.CopyToAsync([System.IO.Stream]$stderrBuffer)

            $exited = $false
            try { $exited = $process.WaitForExit($TimeoutMs) }
            catch {
                $exited = $false
                $result.Error = 'wait: ' + $_.Exception.GetType().FullName + ': ' + $_.Exception.Message
            }

            if (-not $exited) {
                $result.TimedOut = $true
                $cleanupNote = $null
                try {
                    $killInfo = New-Object System.Diagnostics.ProcessStartInfo
                    $killInfo.FileName = Join-Path $env:SystemRoot 'System32\taskkill.exe'
                    $killInfo.Arguments = ("/PID {0} /T /F" -f $process.Id)
                    $killInfo.UseShellExecute = $false
                    $killInfo.CreateNoWindow = $true
                    $killInfo.RedirectStandardOutput = $true
                    $killInfo.RedirectStandardError = $true
                    $killer = [System.Diagnostics.Process]::Start($killInfo)
                    if ($null -eq $killer) {
                        $cleanupNote = 'taskkill did not start'
                    } else {
                        if (-not $killer.WaitForExit(5000)) {
                            try { $killer.Kill() } catch { }
                            $cleanupNote = 'taskkill did not finish within 5000 ms'
                        } elseif ($killer.ExitCode -ne 0) {
                            $cleanupNote = "taskkill exit code $($killer.ExitCode)"
                        }
                        try { [void]$killer.StandardOutput.ReadToEnd(); [void]$killer.StandardError.ReadToEnd() } catch { }
                    }
                } catch {
                    $cleanupNote = 'taskkill failed: ' + $_.Exception.GetType().Name
                }

                $stillRunning = $true
                try { $stillRunning = -not $process.WaitForExit(2000) }
                catch { try { $stillRunning = -not $process.HasExited } catch { $stillRunning = $true } }
                if ($stillRunning) {
                    # 兜底：taskkill 被外部策略拒绝时至少终止直接子进程，避免外壳挂死。
                    try {
                        $process.Kill()
                        [void]$process.WaitForExit(2000)
                    } catch { }
                    if ($null -ne $cleanupNote) { $cleanupNote += '; .NET Kill fallback used' }
                    else { $cleanupNote = '.NET Kill fallback used because taskkill did not stop the process' }
                }
                if ($null -ne $cleanupNote) { $result.KillError = $cleanupNote }
            }

            try {
                if ($process.HasExited) { $result.ExitCode = [int]$process.ExitCode }
            } catch {
                if ($null -eq $result.Error) { $result.Error = 'exitcode: ' + $_.Exception.GetType().Name }
            }

            $readErrors = New-Object System.Collections.Generic.List[string]
            foreach ($item in @(
                    @{ Task = $stdoutTask; Name = 'stdout'; Buffer = $stdoutBuffer },
                    @{ Task = $stderrTask; Name = 'stderr'; Buffer = $stderrBuffer }
                )) {
                $streamName = [string]$item.Name
                $task = $item.Task
                $buffer = $item.Buffer
                $completed = $false
                try { $completed = $task.AsyncWaitHandle.WaitOne(5000) } catch { $completed = $task.IsCompleted }
                if (-not $completed) {
                    if ($streamName -eq 'stdout') { $result.StdoutDecoded = $false } else { $result.StderrDecoded = $false }
                    $readErrors.Add("$streamName read did not complete")
                    try {
                        if ($streamName -eq 'stdout') { $process.StandardOutput.Close() } else { $process.StandardError.Close() }
                    } catch { }
                    continue
                }
                if ($task.IsFaulted) {
                    if ($streamName -eq 'stdout') { $result.StdoutDecoded = $false } else { $result.StderrDecoded = $false }
                    $inner = $task.Exception.GetBaseException()
                    $readErrors.Add("$streamName not valid UTF-8: " + $inner.GetType().Name)
                    continue
                }
                try {
                    # 原始字节 → 严格 UTF-8 解码：任何无效字节序列都会抛异常（fail-closed）。
                    $rawBytes = $buffer.ToArray()
                    try {
                        $decoded = $script:Utf8Strict.GetString($rawBytes)
                    } catch {
                        if ($streamName -eq 'stdout') { $result.StdoutDecoded = $false } else { $result.StderrDecoded = $false }
                        $readErrors.Add("$streamName not valid UTF-8: " + $_.Exception.GetBaseException().GetType().Name)
                        continue
                    }
                    if ($decoded.IndexOf([char]0xFFFD) -ge 0) {
                        if ($streamName -eq 'stdout') { $result.StdoutDecoded = $false } else { $result.StderrDecoded = $false }
                        $readErrors.Add("$streamName not valid UTF-8: replacement character detected")
                        continue
                    }
                    if ($decoded.Length -gt 0 -and $decoded[0] -eq [char]0xFEFF) { $decoded = $decoded.Substring(1) }
                    if ($streamName -eq 'stdout') {
                        $result.Stdout = $decoded
                        $result.StdoutBytes = $rawBytes.Length
                    } else {
                        $result.Stderr = $decoded
                        $result.StderrBytes = $rawBytes.Length
                    }
                } catch {
                    if ($streamName -eq 'stdout') { $result.StdoutDecoded = $false } else { $result.StderrDecoded = $false }
                    $readErrors.Add("$streamName read failed: " + $_.Exception.GetType().Name)
                }
            }
            if ($readErrors.Count -gt 0) {
                $readNote = ($readErrors -join '; ')
                if ($null -eq $result.Error) { $result.Error = $readNote } else { $result.Error = $result.Error + '; ' + $readNote }
            }
        }
    } finally {
        [System.Environment]::SetEnvironmentVariable('PYTHONUTF8', $previousUtf8, 'Process')
        [System.Environment]::SetEnvironmentVariable('PYTHONIOENCODING', $previousIo, 'Process')
        $stopwatch.Stop()
        $result.DurationMs = [int64][Math]::Round($stopwatch.Elapsed.TotalMilliseconds)
        if ($null -ne $process) { try { $process.Dispose() } catch { } }
    }
    return $result
}
# ---------------------------------------------------------------------------
# 状态迁移
# ---------------------------------------------------------------------------

function Update-FailureState {
    param(
        $State,
        [string]$Reason,
        [string]$Decision,
        [bool]$ImmediatePause,
        [DateTimeOffset]$Now
    )
    $next = [int]$State.failures + 1
    if ($next -gt 3) { $next = 3 }
    if ($next -lt 1) { $next = 1 }
    $State.failures = $next
    $State.inflight = $null
    $State.lastFailureAt = Get-UtcText $Now
    $State.lastCompletedAt = Get-UtcText $Now
    $State.lastDecision = $Decision
    if ($ImmediatePause) {
        $State.paused = $true
        $State.pauseReason = $Reason
        $State.pausedAt = Get-UtcText $Now
        $State.nextEligibleAt = $null
    } elseif ($next -ge 3) {
        $State.paused = $true
        $State.pauseReason = 'failure_limit'
        $State.pausedAt = Get-UtcText $Now
        $State.nextEligibleAt = $null
    } else {
        $State.paused = $false
        $State.pauseReason = $null
        $State.pausedAt = $null
        if ($next -eq 1) { $State.nextEligibleAt = Get-UtcText ($Now.AddMinutes(5)) }
        else { $State.nextEligibleAt = Get-UtcText ($Now.AddMinutes(30)) }
    }
}

function Update-SuccessState {
    param($State, [string]$Decision, [DateTimeOffset]$Now)
    $State.failures = 0
    $State.paused = $false
    $State.pauseReason = $null
    $State.pausedAt = $null
    $State.nextEligibleAt = $null
    $State.inflight = $null
    $State.lastSuccessAt = Get-UtcText $Now
    $State.lastCompletedAt = Get-UtcText $Now
    $State.lastDecision = $Decision
}

function Update-OfflineState {
    # 明确离线/仅链路断：不计数、不清零、不动 nextEligibleAt/paused。
    param($State, [DateTimeOffset]$Now)
    $State.inflight = $null
    $State.lastCompletedAt = Get-UtcText $Now
    $State.lastDecision = 'offline'
}

function Save-SupervisorStateOutcome {
    param(
        [string]$StatePath,
        $State,
        $Ctx,
        [string]$Decision,
        [string]$LogPath
    )
    try {
        Write-SupervisorState -Path $StatePath -State $State
    } catch {
        $Ctx.decision = 'state_write_failed'
        try {
            Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' `
                -Text ('state write failed: ' + $_.Exception.GetType().Name)
        } catch { }
        return $false
    }
    $Ctx.decision = $Decision
    $Ctx.failures = [int]$State.failures
    $Ctx.nextEligibleAt = $State.nextEligibleAt
    $Ctx.paused = [bool]$State.paused
    $Ctx.pauseReason = $State.pauseReason
    return $true
}

function Complete-SupervisorFailure {
    param(
        $State,
        [string]$StatePath,
        [string]$PauseMarkerPath,
        [string]$LogPath,
        $Ctx,
        [string]$Reason,
        [DateTimeOffset]$Now,
        [bool]$ImmediatePause = $false
    )
    Update-FailureState -State $State -Reason $Reason -Decision $Reason -ImmediatePause $ImmediatePause -Now $Now
    $saved = Save-SupervisorStateOutcome -StatePath $StatePath -State $State -Ctx $Ctx -Decision $Reason -LogPath $LogPath
    if ($saved -and $State.paused) {
        try {
            Write-SupervisorPauseMarker -Path $PauseMarkerPath -Reason ([string]$State.pauseReason) `
                -UtcTimestamp (Get-UtcText $Now) -Failures ([int]$State.failures)
        } catch {
            try {
                Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' `
                    -Text ('pause marker write failed: ' + $_.Exception.GetType().Name)
            } catch { }
        }
    }
    return [bool]$saved
}

function Complete-SupervisorSuccess {
    param(
        $State,
        [string]$StatePath,
        [string]$LogPath,
        $Ctx,
        [string]$Decision,
        [DateTimeOffset]$Now
    )
    Update-SuccessState -State $State -Decision $Decision -Now $Now
    return [bool](Save-SupervisorStateOutcome -StatePath $StatePath -State $State -Ctx $Ctx -Decision $Decision -LogPath $LogPath)
}

function Complete-SupervisorOffline {
    param(
        $State,
        [string]$StatePath,
        [string]$LogPath,
        $Ctx,
        [DateTimeOffset]$Now
    )
    Update-OfflineState -State $State -Now $Now
    return [bool](Save-SupervisorStateOutcome -StatePath $StatePath -State $State -Ctx $Ctx -Decision 'offline' -LogPath $LogPath)
}

# ---------------------------------------------------------------------------
# 主流程（每轮恰好写一行 JSON 摘要到 supervisor.log）
# ---------------------------------------------------------------------------

function Invoke-SupervisorCore {
    param(
        [string]$OpsDir,
        [string]$RuntimeConfigPath,
        [string]$StatePath,
        [string]$LogPath,
        [string]$TempDir,
        [string]$PauseMarkerPath,
        [AllowNull()][AllowEmptyString()][string]$PythonExe,
        [int]$OnceTimeoutMs,
        [int]$TestTimeoutMs,
        $Ctx
    )

    foreach ($directoryPath in @(
            [System.IO.Path]::GetDirectoryName($StatePath),
            [System.IO.Path]::GetDirectoryName($LogPath),
            [System.IO.Path]::GetDirectoryName($PauseMarkerPath),
            $TempDir
        )) {
        if (-not [string]::IsNullOrEmpty($directoryPath) -and -not [System.IO.Directory]::Exists($directoryPath)) {
            [void][System.IO.Directory]::CreateDirectory($directoryPath)
        }
    }
    [void](Protect-SupervisorPath -Path $TempDir -Directory)

    # 清理之前被强杀时遗留的原始捕获文件（必须足够旧，避免碰到并发人工运行）。
    try {
        $staleBefore = [DateTime]::UtcNow.AddMinutes(-10)
        foreach ($staleFile in [System.IO.Directory]::GetFiles($TempDir, 'supervisor-*.tmp')) {
            try {
                if ([System.IO.File]::GetLastWriteTimeUtc($staleFile) -lt $staleBefore) {
                    [System.IO.File]::Delete($staleFile)
                }
            } catch { }
        }
    } catch { }

    # 1) 读取并严格校验自己的状态（不读任何其他配置）。
    $state = $null
    $stateProblem = $null
    $stateExists = [System.IO.File]::Exists($StatePath) -or [System.IO.Directory]::Exists($StatePath)
    if (-not $stateExists) {
        $state = New-InitialSupervisorState
    } else {
        try {
            if ([System.IO.Directory]::Exists($StatePath)) {
                $stateProblem = 'state_path_is_directory'
            } else {
                $rawBytes = [System.IO.File]::ReadAllBytes($StatePath)
                $rawText = $script:Utf8Strict.GetString($rawBytes)
                if ($rawText.Length -gt 0 -and $rawText[0] -eq [char]0xFEFF) { $rawText = $rawText.Substring(1) }
                $rawObject = $rawText | ConvertFrom-Json -ErrorAction Stop
                $problem = Test-SupervisorStateObject -Obj $rawObject
                if ($null -ne $problem) { $stateProblem = [string]$problem }
                else { $state = ConvertTo-SupervisorState -Obj $rawObject }
            }
        } catch {
            $stateProblem = 'state_parse_error:' + $_.Exception.GetType().Name
        }
    }

    if ($null -ne $stateProblem) {
        # fail-closed：损坏/不可解析不是首次运行。直接暂停，绝不启动上游。
        $now = [DateTimeOffset]::UtcNow
        $state = New-InitialSupervisorState
        $state.failures = 1
        $state.paused = $true
        $state.pauseReason = 'state_corrupt'
        $state.pausedAt = Get-UtcText $now
        $state.lastFailureAt = Get-UtcText $now
        $state.lastCompletedAt = Get-UtcText $now
        $state.lastDecision = 'state_corrupt'
        $Ctx.failures = 1
        $Ctx.nextEligibleAt = $null
        $Ctx.paused = $true
        $Ctx.pauseReason = 'state_corrupt'
        try {
            Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' -Text ('state validation failed: ' + $stateProblem)
        } catch { }
        $persisted = $false
        try {
            Write-SupervisorState -Path $StatePath -State $state
            $persisted = $true
            $Ctx.decision = 'state_corrupt'
        } catch {
            $Ctx.decision = 'state_write_failed'
            try {
                Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' -Text ('state rewrite failed: ' + $_.Exception.GetType().Name)
            } catch { }
        }
        try {
            Write-SupervisorPauseMarker -Path $PauseMarkerPath -Reason 'state_corrupt' -UtcTimestamp (Get-UtcText $now) -Failures 1
        } catch {
            try {
                Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' -Text ('pause marker write failed: ' + $_.Exception.GetType().Name)
            } catch { }
        }
        if ($persisted) { return 0 } else { return 1 }
    }

    $Ctx.failures = [int]$state.failures
    $Ctx.nextEligibleAt = $state.nextEligibleAt
    $Ctx.paused = [bool]$state.paused
    $Ctx.pauseReason = $state.pauseReason

    # 2) 暂停：快速退出，绝不读 runtime.json、绝不启动上游。
    if ($state.paused) {
        if (-not [System.IO.File]::Exists($PauseMarkerPath)) {
            try {
                Write-SupervisorPauseMarker -Path $PauseMarkerPath -Reason ([string]$state.pauseReason) `
                    -UtcTimestamp ([string]$state.pausedAt) -Failures ([int]$state.failures)
            } catch {
                try {
                    Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' `
                        -Text ('pause marker write failed: ' + $_.Exception.GetType().Name)
                } catch { }
            }
        }
        $Ctx.decision = 'paused'
        return 0
    }

    # 恢复后的非暂停状态若残留旧 marker，视为过期标记并清理（状态文件是唯一权威）。
    if ([System.IO.File]::Exists($PauseMarkerPath)) {
        try {
            [System.IO.File]::Delete($PauseMarkerPath)
        } catch {
            try {
                Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'info' `
                    -Text ('stale pause marker cleanup failed: ' + $_.Exception.GetType().Name)
            } catch { }
        }
    }

    # 3) 上次 inflight 未闭合：按上一次失败计数并进入相同冷却/暂停，本轮不启动上游。
    if ($null -ne $state.inflight) {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'inflight_unclosed' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    # 4) 冷却：快速退出，不启动上游。
    if ($null -ne $state.nextEligibleAt) {
        $nextEligible = ConvertFrom-UtcText ([string]$state.nextEligibleAt)
        if ([DateTimeOffset]::UtcNow -lt $nextEligible) {
            $Ctx.decision = 'cooldown'
            return 0
        }
    }

    # 5) 启动前先原子持久化 inflight（不清 nextEligibleAt，保持“离线不清零”的语义）。
    $state.inflight = [ordered]@{ startedAt = Get-UtcText ([DateTimeOffset]::UtcNow) }
    $state.lastDecision = 'inflight'
    try {
        Write-SupervisorState -Path $StatePath -State $state
    } catch {
        $Ctx.decision = 'state_write_failed'
        try {
            Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' -Text ('inflight persist failed: ' + $_.Exception.GetType().Name)
        } catch { }
        return 1
    }

    # 6) 解析 runtime.json（或测试用 -PythonExe 参数）；缺失/非法算一次失败并冷却。
    $python = Resolve-PythonExecutable -OverridePythonExe $PythonExe -RuntimeConfigPath $RuntimeConfigPath
    if (-not $python.Ok) {
        $reasonCode = [string]$python.Reason
        try {
            Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' `
                -Text ("python executable resolution failed ({0}): {1}" -f $reasonCode, [string]$python.Detail)
        } catch { }
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason $reasonCode -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    # 7) 只允许唯一固定的上游原版脚本：<ops 的上一级>\njupt_autologin.py。
    $upstreamDir = [System.IO.Path]::GetDirectoryName($OpsDir.TrimEnd('\', '/'))
    $upstreamScript = Join-Path $upstreamDir 'njupt_autologin.py'
    if (-not [System.IO.File]::Exists($upstreamScript) -or
        $upstreamScript.IndexOf('"') -ge 0 -or ([string]$python.Path).IndexOf('"') -ge 0) {
        try {
            Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' -Text 'upstream njupt_autologin.py missing or path invalid'
        } catch { }
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'upstream_missing' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    # 8) --once
    $onceResult = Invoke-UpstreamProcess -PythonExe ([string]$python.Path) -UpstreamScript $upstreamScript `
        -WorkingDirectory $upstreamDir -Mode 'once' -TimeoutMs $OnceTimeoutMs -TempDir $TempDir
    $Ctx.exitCode = $onceResult.ExitCode
    $Ctx.onceTimedOut = [bool]$onceResult.TimedOut
    try {
        if ($onceResult.StdoutDecoded) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'once' -Stream 'stdout' -Text ([string]$onceResult.Stdout) }
        elseif ($onceResult.Launched) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'once' -Stream 'info' -Text 'stdout was not valid UTF-8; raw bytes omitted' }
        if ($onceResult.StderrDecoded) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'once' -Stream 'stderr' -Text ([string]$onceResult.Stderr) }
        elseif ($onceResult.Launched) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'once' -Stream 'info' -Text 'stderr was not valid UTF-8; raw bytes omitted' }
        if ($null -ne $onceResult.Error) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'once' -Stream 'info' -Text ('process note: ' + [string]$onceResult.Error) }
        if ($null -ne $onceResult.KillError) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'once' -Stream 'info' -Text ('timeout cleanup note: ' + [string]$onceResult.KillError) }
    } catch { }

    if (-not $onceResult.Launched) {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'once_launch_failed' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }
    if ($onceResult.TimedOut) {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'once_timeout' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }
    if (-not $onceResult.StdoutDecoded -or -not $onceResult.StderrDecoded) {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'once_decode_failed' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    $classification = Get-OnceOutputClassification -Text ([string]$onceResult.Stdout)

    if ($classification -eq 'credential_error') {
        # 账号/密码/运营商类确定性错误：不看 exit code，立即暂停并写 marker。
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'credential_error' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $true
        if ($saved) { return 0 } else { return 1 }
    }

    if ($null -eq $onceResult.ExitCode -or [int]$onceResult.ExitCode -ne 0) {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'once_nonzero' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    if ($classification -eq 'online') {
        $saved = Complete-SupervisorSuccess -State $state -StatePath $StatePath -LogPath $LogPath -Ctx $Ctx `
            -Decision 'online' -Now ([DateTimeOffset]::UtcNow)
        if ($saved) { return 0 } else { return 1 }
    }

    if ($classification -eq 'offline') {
        $saved = Complete-SupervisorOffline -State $state -StatePath $StatePath -LogPath $LogPath -Ctx $Ctx `
            -Now ([DateTimeOffset]::UtcNow)
        if ($saved) { return 0 } else { return 1 }
    }

    if ($classification -eq 'login_failed') {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'login_failed' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    if ($classification -ne 'login_success') {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason 'unknown_output' -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    # 9) 登录成功候选：必须立即调用原版 --test，退出码 0（且两路 UTF-8 可解码）才清零。
    $testResult = Invoke-UpstreamProcess -PythonExe ([string]$python.Path) -UpstreamScript $upstreamScript `
        -WorkingDirectory $upstreamDir -Mode 'test' -TimeoutMs $TestTimeoutMs -TempDir $TempDir
    $Ctx.testExitCode = $testResult.ExitCode
    $Ctx.testTimedOut = [bool]$testResult.TimedOut
    try {
        if ($testResult.StdoutDecoded) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'test' -Stream 'stdout' -Text ([string]$testResult.Stdout) }
        elseif ($testResult.Launched) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'test' -Stream 'info' -Text 'stdout was not valid UTF-8; raw bytes omitted' }
        if ($testResult.StderrDecoded) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'test' -Stream 'stderr' -Text ([string]$testResult.Stderr) }
        elseif ($testResult.Launched) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'test' -Stream 'info' -Text 'stderr was not valid UTF-8; raw bytes omitted' }
        if ($null -ne $testResult.Error) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'test' -Stream 'info' -Text ('process note: ' + [string]$testResult.Error) }
        if ($null -ne $testResult.KillError) { Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'test' -Stream 'info' -Text ('timeout cleanup note: ' + [string]$testResult.KillError) }
    } catch { }

    $verifyReason = $null
    if (-not $testResult.Launched) { $verifyReason = 'verify_launch_failed' }
    elseif ($testResult.TimedOut) { $verifyReason = 'verify_timeout' }
    elseif (-not $testResult.StdoutDecoded -or -not $testResult.StderrDecoded) { $verifyReason = 'verify_decode_failed' }
    elseif ($null -eq $testResult.ExitCode -or [int]$testResult.ExitCode -ne 0) { $verifyReason = 'verify_nonzero' }

    if ($null -ne $verifyReason) {
        $saved = Complete-SupervisorFailure -State $state -StatePath $StatePath -PauseMarkerPath $PauseMarkerPath `
            -LogPath $LogPath -Ctx $Ctx -Reason $verifyReason -Now ([DateTimeOffset]::UtcNow) -ImmediatePause $false
        if ($saved) { return 0 } else { return 1 }
    }

    $saved = Complete-SupervisorSuccess -State $state -StatePath $StatePath -LogPath $LogPath -Ctx $Ctx `
        -Decision 'login_verified' -Now ([DateTimeOffset]::UtcNow)
    if ($saved) { return 0 } else { return 1 }
}

function Invoke-SupervisorMain {
    param(
        [string]$OpsDir,
        [string]$RuntimeConfigPath,
        [string]$StatePath,
        [string]$LogPath,
        [string]$TempDir,
        [string]$PauseMarkerPath,
        [AllowNull()][AllowEmptyString()][string]$PythonExe,
        [int]$OnceTimeoutMs,
        [int]$TestTimeoutMs
    )
    $ErrorActionPreference = 'Stop'
    $script:LastAclWarning = $null
    $roundWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $Ctx = [ordered]@{
        decision       = 'internal_error'
        exitCode       = $null
        testExitCode   = $null
        onceTimedOut   = $false
        testTimedOut   = $false
        failures       = 0
        nextEligibleAt = $null
        paused         = $false
        pauseReason    = $null
    }

    # 统一为绝对路径（默认值本来就在脚本目录 ops/ 下）。
    $OpsDir = [System.IO.Path]::GetFullPath($OpsDir)
    $RuntimeConfigPath = [System.IO.Path]::GetFullPath($RuntimeConfigPath)
    $StatePath = [System.IO.Path]::GetFullPath($StatePath)
    $LogPath = [System.IO.Path]::GetFullPath($LogPath)
    $TempDir = [System.IO.Path]::GetFullPath($TempDir)
    $PauseMarkerPath = [System.IO.Path]::GetFullPath($PauseMarkerPath)

    $fatal = $null
    $coreExit = 0
    try {
        $coreExit = Invoke-SupervisorCore -OpsDir $OpsDir -RuntimeConfigPath $RuntimeConfigPath -StatePath $StatePath `
            -LogPath $LogPath -TempDir $TempDir -PauseMarkerPath $PauseMarkerPath -PythonExe $PythonExe `
            -OnceTimeoutMs $OnceTimeoutMs -TestTimeoutMs $TestTimeoutMs -Ctx $Ctx
    } catch {
        $fatal = $_
        $Ctx.decision = 'internal_error'
    }

    $logFailed = $false
    try {
        if ($null -ne $fatal) {
            try {
                Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'error' `
                    -Text ('supervisor internal error: ' + $fatal.Exception.GetType().FullName + ': ' + $fatal.Exception.Message)
            } catch { }
        }
        if ($null -ne $script:LastAclWarning) {
            try {
                Add-SupervisorDiagnostic -LogPath $LogPath -Phase 'supervisor' -Stream 'info' `
                    -Text ('ACL hardening was not applied by this process token (' + $script:LastAclWarning + '); see README ACL section')
            } catch { }
        }
        $summary = [ordered]@{
            kind           = 'summary'
            ts             = Get-UtcText ([DateTimeOffset]::UtcNow)
            decision       = [string]$Ctx.decision
            exitCode       = $Ctx.exitCode
            testExitCode   = $Ctx.testExitCode
            durationMs     = [int64]$roundWatch.ElapsedMilliseconds
            timedOut       = [bool]($Ctx.onceTimedOut -or $Ctx.testTimedOut)
            onceTimedOut   = [bool]$Ctx.onceTimedOut
            testTimedOut   = [bool]$Ctx.testTimedOut
            failures       = [int]$Ctx.failures
            nextEligibleAt = $Ctx.nextEligibleAt
            paused         = [bool]$Ctx.paused
            pauseReason    = $Ctx.pauseReason
        }
        Add-SupervisorLogLine -Path $LogPath -Line ($summary | ConvertTo-Json -Compress)
    } catch {
        $logFailed = $true
        try {
            [Console]::Error.WriteLine('NJUPT supervisor: failed to append summary: ' + $_.Exception.GetType().Name)
        } catch { }
    }

    if ($null -ne $fatal -or $logFailed) { return 1 }
    return [int]$coreExit
}

# 仅直接运行时执行主流程；夹具测试可以点源本文件后调用上面的纯函数/分类函数。
if ($MyInvocation.InvocationName -ne '.') {
    if ([string]::IsNullOrEmpty($RuntimeConfigPath)) { $RuntimeConfigPath = Join-Path $PSScriptRoot 'runtime.json' }
    if ([string]::IsNullOrEmpty($StatePath)) { $StatePath = Join-Path $PSScriptRoot 'supervisor-state.json' }
    if ([string]::IsNullOrEmpty($LogPath)) { $LogPath = Join-Path $PSScriptRoot 'supervisor.log' }
    if ([string]::IsNullOrEmpty($TempDir)) { $TempDir = Join-Path $PSScriptRoot 'temp' }
    if ([string]::IsNullOrEmpty($PauseMarkerPath)) { $PauseMarkerPath = Join-Path $PSScriptRoot 'AUTO_LOGIN_PAUSED.txt' }
    $exitCode = Invoke-SupervisorMain -OpsDir $PSScriptRoot -RuntimeConfigPath $RuntimeConfigPath `
        -StatePath $StatePath -LogPath $LogPath -TempDir $TempDir -PauseMarkerPath $PauseMarkerPath `
        -PythonExe $PythonExe -OnceTimeoutMs $OnceTimeoutMs -TestTimeoutMs $TestTimeoutMs
    exit $exitCode
}
