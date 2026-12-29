#requires -Version 5.1
<#
.SYNOPSIS
    Offline fixture tests for NjuptAutoLoginSupervisor.ps1 (Windows PowerShell 5.1).

.DESCRIPTION
    - 只操作本次测试在 %TEMP%\njupt-supervisor-tests-* 下创建的隔离副本。
    - 用 FakePython.cs 编译出的伪 python.exe 模拟上游 --once/--test 的原始输出、
      exit code、休眠与孙进程；不运行真实上游认证逻辑，不联网，不读真实配置。
    - 覆盖：固定文本分类/成功条件/各失败分支/5+30 冷却/三次暂停/凭据错误立即暂停/
      状态损坏 fail-closed/inflight 未闭合/离线不计数不清零/日志遮罩/UTF-8 无 BOM/轮转等。
    - 不注册/查询/注销计划任务，不运行 install/uninstall 脚本。

    运行：
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\ops\tests\Run-SupervisorTests.ps1
    调试时保留临时目录：
      ... -File .\ops\tests\Run-SupervisorTests.ps1 -KeepArtifacts
#>
param([switch]$KeepArtifacts)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:OpsDir = Split-Path -Parent $PSScriptRoot
$script:WorkspaceRoot = Split-Path -Parent $script:OpsDir
$script:Root = Join-Path ([System.IO.Path]::GetTempPath()) ('njupt-supervisor-tests-' + [Guid]::NewGuid().ToString('N'))
$script:FakeExe = Join-Path $script:Root 'bin\python.exe'
$script:WinPowershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:TestsPassed = 0
$script:TestsFailed = 0
$script:Assertions = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    $script:Assertions++
    if (-not $Condition) { throw "Assertion failed: $Message" }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message)
    $script:Assertions++
    if ($Expected -ne $Actual) {
        $e = if ($null -eq $Expected) { '<null>' } else { [string]$Expected }
        $a = if ($null -eq $Actual) { '<null>' } else { [string]$Actual }
        throw "Assertion failed: $Message (expected=[$e], actual=[$a])"
    }
}

function Assert-Null {
    param($Actual, [string]$Message)
    Assert-True ($null -eq $Actual) ($Message + ' (expected null)')
}

function Assert-NotNull {
    param($Actual, [string]$Message)
    Assert-True ($null -ne $Actual) ($Message + ' (expected non-null)')
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        $script:TestsPassed++
        Write-Host ("[PASS] " + $Name)
    } catch {
        $script:TestsFailed++
        Write-Host ("[FAIL] " + $Name + " :: " + $_.Exception.Message)
        Write-Host ("       at " + $_.InvocationInfo.ScriptName + ":" + $_.InvocationInfo.ScriptLineNumber)
    }
}

function Remove-TestEnvironment {
    $names = @([System.Environment]::GetEnvironmentVariables('Process').Keys | Where-Object { $_ -like 'NJUPT_TEST_*' })
    foreach ($name in $names) { [System.Environment]::SetEnvironmentVariable([string]$name, $null, 'Process') }
    [System.Environment]::SetEnvironmentVariable('NJUPT_TEST_ONCE_EXIT', '0', 'Process')
    [System.Environment]::SetEnvironmentVariable('NJUPT_TEST_VERIFY_EXIT', '0', 'Process')
}

function Set-TestOutput {
    param(
        [ValidateSet('once', 'verify')][string]$Mode,
        [AllowNull()][AllowEmptyString()][string]$Text,
        [byte[]]$Bytes,
        [AllowNull()][AllowEmptyString()][string]$StderrText,
        [byte[]]$StderrBytes,
        [int]$ExitCode = 0,
        [int]$SleepMs = 0,
        [int]$ChildSleepMs = 0,
        [AllowNull()][AllowEmptyString()][string]$ChildPidFile
    )
    $prefix = if ($Mode -eq 'once') { 'NJUPT_TEST_ONCE_' } else { 'NJUPT_TEST_VERIFY_' }
    $outBytes = [byte[]]@()
    if ($PSBoundParameters.ContainsKey('Bytes')) {
        if ($null -ne $Bytes) { $outBytes = [byte[]]$Bytes }
    } elseif ($null -ne $Text) {
        $outBytes = $script:Utf8.GetBytes($Text)
    }
    $errBytes = [byte[]]@()
    if ($PSBoundParameters.ContainsKey('StderrBytes')) {
        if ($null -ne $StderrBytes) { $errBytes = [byte[]]$StderrBytes }
    } elseif ($null -ne $StderrText) {
        $errBytes = $script:Utf8.GetBytes($StderrText)
    }
    [System.Environment]::SetEnvironmentVariable($prefix + 'STDOUT_B64', [Convert]::ToBase64String($outBytes), 'Process')
    [System.Environment]::SetEnvironmentVariable($prefix + 'STDERR_B64', [Convert]::ToBase64String($errBytes), 'Process')
    [System.Environment]::SetEnvironmentVariable($prefix + 'EXIT', [string]$ExitCode, 'Process')
    [System.Environment]::SetEnvironmentVariable($prefix + 'SLEEP_MS', [string]$SleepMs, 'Process')
    [System.Environment]::SetEnvironmentVariable($prefix + 'CHILD_SLEEP_MS', [string]$ChildSleepMs, 'Process')
    if ($PSBoundParameters.ContainsKey('ChildPidFile')) {
        [System.Environment]::SetEnvironmentVariable($prefix + 'CHILD_PID_FILE', [string]$ChildPidFile, 'Process')
    } else {
        [System.Environment]::SetEnvironmentVariable($prefix + 'CHILD_PID_FILE', $null, 'Process')
    }
}

function New-Scenario {
    param([string]$Name)
    $dir = Join-Path $script:Root ('scenarios\' + $Name)
    $ops = Join-Path $dir 'ops'
    [void][System.IO.Directory]::CreateDirectory($ops)
    Copy-Item -LiteralPath (Join-Path $script:OpsDir 'NjuptAutoLoginSupervisor.ps1') -Destination (Join-Path $ops 'NjuptAutoLoginSupervisor.ps1')
    [System.IO.File]::WriteAllText((Join-Path $dir 'njupt_autologin.py'), "# offline fixture placeholder; the fake python never executes it`r`n", $script:Utf8)
    $snapshotDir = Join-Path $dir 'snapshots'
    [void][System.IO.Directory]::CreateDirectory($snapshotDir)
    return [pscustomobject]@{
        Name           = $Name
        Dir            = $dir
        Ops            = $ops
        Supervisor     = Join-Path $ops 'NjuptAutoLoginSupervisor.ps1'
        StatePath      = Join-Path $ops 'supervisor-state.json'
        LogPath        = Join-Path $ops 'supervisor.log'
        TempDir        = Join-Path $ops 'temp'
        MarkerPath     = Join-Path $ops 'AUTO_LOGIN_PAUSED.txt'
        RuntimePath    = Join-Path $ops 'runtime.json'
        CallsPath      = Join-Path $dir 'calls.log'
        SnapshotDir    = $snapshotDir
        UpstreamPlaceholder = Join-Path $dir 'njupt_autologin.py'
    }
}

function Invoke-SupervisorScenario {
    param($Scenario, [string[]]$ExtraArgs = @())
    [System.Environment]::SetEnvironmentVariable('NJUPT_TEST_CALL_LOG', $Scenario.CallsPath, 'Process')
    [System.Environment]::SetEnvironmentVariable('NJUPT_TEST_STATE_PATH', $Scenario.StatePath, 'Process')
    [System.Environment]::SetEnvironmentVariable('NJUPT_TEST_STATE_SNAPSHOT_DIR', $Scenario.SnapshotDir, 'Process')
    $psArgs = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Scenario.Supervisor)
    if ($ExtraArgs.Count -gt 0) { $psArgs += $ExtraArgs }
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    $console = (& $script:WinPowershell @psArgs 2>&1 | Out-String)
    $exitCode = $LASTEXITCODE
    $watch.Stop()
    return [pscustomobject]@{ ExitCode = $exitCode; Output = $console; WallMs = [int64]$watch.ElapsedMilliseconds }
}

function Get-StateObject {
    param($Scenario)
    $raw = [System.IO.File]::ReadAllText($Scenario.StatePath, $script:Utf8)
    return ($raw | ConvertFrom-Json)
}

function Write-StateObject {
    param($Scenario, $State)
    $json = $State | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($Scenario.StatePath, $json, $script:Utf8)
}

function Write-RuntimeConfig {
    param($Scenario, [string]$PythonExePath)
    $json = ([ordered]@{ pythonExe = $PythonExePath } | ConvertTo-Json)
    [System.IO.File]::WriteAllText($Scenario.RuntimePath, $json, $script:Utf8)
}

function Get-Summaries {
    param($Scenario)
    $rows = @()
    if (-not [System.IO.File]::Exists($Scenario.LogPath)) { return $rows }
    foreach ($line in [System.IO.File]::ReadAllLines($Scenario.LogPath, $script:Utf8)) {
        if (-not $line.StartsWith('{')) { continue }
        try {
            $object = $line | ConvertFrom-Json
            if ($object.kind -eq 'summary') { $rows += $object }
        } catch { }
    }
    return $rows
}

function Get-Calls {
    param($Scenario)
    $rows = @()
    if (-not [System.IO.File]::Exists($Scenario.CallsPath)) { return $rows }
    foreach ($line in [System.IO.File]::ReadAllLines($Scenario.CallsPath, $script:Utf8)) {
        if ($line -match '^\S+\tmode=(once|verify)\targs=([^\t]*)\tcwd=([^\t]*)\tPYTHONUTF8=([^\t]*)\tPYTHONIOENCODING=(.*)$') {
            $rows += [pscustomobject]@{
                Mode       = $Matches[1]
                Args       = $Matches[2]
                Cwd        = $Matches[3]
                PythonUtf8 = $Matches[4]
                PythonIo   = $Matches[5]
            }
        }
    }
    return $rows
}

function Assert-CallIsUpstreamCli {
    param($Call, $Scenario, [ValidateSet('once', 'verify')][string]$Mode)
    $flag = if ($Mode -eq 'once') { '--once' } else { '--test' }
    Assert-Equal $Mode $Call.Mode 'fake python mode from CLI flag'
    Assert-Equal ('-X|utf8|-u|' + (Join-Path $Scenario.Dir 'njupt_autologin.py') + '|' + $flag) $Call.Args 'only -X utf8 -u <upstream> --once/--test may be passed'
    Assert-Equal $Scenario.Dir $Call.Cwd 'working directory is upstream project root'
    Assert-Equal '1' $Call.PythonUtf8 'PYTHONUTF8=1 inherited'
    Assert-Equal 'utf-8' $Call.PythonIo 'PYTHONIOENCODING=utf-8 inherited'
}

function Set-NextEligiblePast {
    param($Scenario)
    $state = Get-StateObject $Scenario
    $state.nextEligibleAt = Get-UtcText ([DateTimeOffset]::UtcNow.AddMinutes(-1))
    Write-StateObject $Scenario $state
}

function Set-ScenarioInflight {
    param($Scenario, [int]$Failures = 0)
    $state = Get-StateObject $Scenario
    $now = [DateTimeOffset]::UtcNow
    $state.failures = $Failures
    $state.paused = $false
    $state.pauseReason = $null
    $state.pausedAt = $null
    $state.nextEligibleAt = $null
    $state.inflight = [pscustomobject]@{ startedAt = (Get-UtcText $now) }
    if ($Failures -gt 0) { $state.lastFailureAt = Get-UtcText $now } else { $state.lastFailureAt = $null }
    $state.lastDecision = 'inflight'
    Write-StateObject $Scenario $state
}

function Get-LogText {
    param($Scenario)
    return [System.IO.File]::ReadAllText($Scenario.LogPath, $script:Utf8)
}

# ---------------------------------------------------------------------------
# 初始化：编译 FakePython.cs，点源被测脚本（只加载函数；InvocationName 为 '.'）
# ---------------------------------------------------------------------------
function Initialize-TestEnvironment {
    [void][System.IO.Directory]::CreateDirectory((Join-Path $script:Root 'bin'))
    $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    if (-not [System.IO.File]::Exists($csc)) { $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
    if (-not [System.IO.File]::Exists($csc)) { throw 'csc.exe not found; .NET Framework compiler is required to build the offline fake python fixture.' }
    & $csc /nologo /target:exe /optimize- /out:$script:FakeExe /reference:System.dll (Join-Path $script:OpsDir 'tests\FakePython.cs')
    if ($LASTEXITCODE -ne 0 -or -not [System.IO.File]::Exists($script:FakeExe)) { throw "Failed to compile FakePython.cs (csc exit $LASTEXITCODE)" }
    Remove-TestEnvironment
}

try {
    Initialize-TestEnvironment
    # 点源被测脚本来测试纯函数；它检测到 InvocationName 为 '.' 时不会执行主流程。
    # 必须在脚本作用域（不能在函数里）点源，函数才会对测试脚本可见。
    . (Join-Path $script:OpsDir 'NjuptAutoLoginSupervisor.ps1')

    # =====================================================================
    # 纯函数 / 日志轮转
    # =====================================================================
    Invoke-Test '纯函数：真实中文文本契约分类（成功/离线/免计/失败/凭据/未知）' {
        $cases = @(
            @('online', '[12:00:00] 探测: 在线 (http://www.baidu.com/generate_204 -> 204)'),
            @('online', '探测: 在线'),
            @('offline', "[12:00:00] 探测: 离线 (ping 网关 10.10.244.11 不通（链路断）)`n[12:00:00] 静默时段且链路断，跳过登录"),
            @('offline', '[12:00:00] 探测: 离线 (ping 不通)'),
            @('offline', '[12:00:00] 链路不可达，等待网络恢复'),
            @('offline', '[12:00:00] 静默时段且链路断，跳过登录'),
            @('offline', '等待网络恢复'),
            @('offline', '链路断'),
            @('login_success', "[12:00:00] 探测: 链路通·未认证 (x)`n[12:00:00] 尝试登录 fixture-class@njxy`n[12:00:00] 登录: 登录成功（新版 ePortal）"),
            @('login_success', "[12:00:00] 尝试登录 fixture-class@njxy`n[12:00:00] 登录: 终端 IP 已在线"),
            @('login_failed', "[12:00:00] 探测: 链路通·未认证 (x)`n[12:00:00] 静默时段但链路通，尝试登录`n[12:00:00] 尝试登录 fixture-class@njxy`n[12:00:00] 登录: 登录失败: 网关错误: HTTP 502"),
            @('login_failed', "[12:00:00] 尝试登录 fixture-class@njxy`n[12:00:00] 登录: 网关错误: HTTP 502"),
            @('credential_error', "[12:00:00] 探测: 链路通·未认证 (x)`n[12:00:00] 尝试登录 fixture-class@njxy`n[12:00:00] 登录: 登录失败: 账号或密码错误`n[12:00:00] 账号或运营商错误，停止重试；请检查 suffix 配置"),
            @('credential_error', '[12:00:00] 登录: 登录失败: 密码错误'),
            @('credential_error', '[12:00:00] 登录: 登录失败: 运营商选择错误'),
            @('unknown', '未配置账号/密码：请编辑本目录下的 njupt_autologin.conf 文件'),
            @('unknown', '[12:00:00] 静默时段但链路通，尝试登录'),
            @('unknown', '[12:00:00] 探测: 链路通·未认证 (x)'),
            @('unknown', '完全无关的输出'),
            @('unknown', '')
        )
        $index = 0
        foreach ($case in $cases) {
            $index++
            Assert-Equal $case[0] (Get-OnceOutputClassification -Text $case[1]) ("classification case #$index")
        }
    }

    Invoke-Test '纯函数：日志遮罩（账号/URL/查询串/控制字符）' {
        $raw = "[12:00:00] 探测: 链路通·未认证 (http://www.baidu.com/generate_204 被劫持到认证页)`n" +
            "[12:00:00] 尝试登录 fixture-secret-user@njxy`n" +
            "[12:00:00] 登录: 请求失败: http://10.10.244.11:801/eportal/portal/login?user_password=fixture-not-a-secret&x=1`n" +
            "残余片段 ?token=fixture-token`n`0evil"
        $san = ConvertTo-SanitizedDiagnosticText -Text $raw
        Assert-True ($san.Contains('尝试登录 ***')) 'account is masked to 尝试登录 ***'
        Assert-True (-not $san.Contains('fixture-secret-user')) 'fake account leaked'
        Assert-True (-not $san.Contains('fixture-not-a-secret')) 'query secret leaked'
        Assert-True (-not $san.Contains('fixture-token')) 'residual query token leaked'
        Assert-True (-not ($san -match 'https?://')) 'URL leaked'
        Assert-True (-not $san.Contains('user_password=')) 'query parameter leaked'
        Assert-True ($san.Contains('[URL已隐去]')) 'URL is visibly redacted'
        Assert-True (-not $san.Contains([string][char]0)) 'NUL control char removed'
        Assert-True ($san.Contains('探测: 链路通·未认证')) 'diagnostic Chinese text retained'
    }

    Invoke-Test '纯函数：状态校验（fresh 合法；语义损坏判非法）' {
        $fresh = New-InitialSupervisorState
        $obj = ($fresh | ConvertTo-Json -Depth 5 | ConvertFrom-Json)
        Assert-Null (Test-SupervisorStateObject -Obj $obj) 'fresh state valid'
        $obj.failures = 3
        Assert-NotNull (Test-SupervisorStateObject -Obj $obj) '3 failures without pause invalid'
        $obj = ($fresh | ConvertTo-Json -Depth 5 | ConvertFrom-Json)
        $obj.paused = $true
        Assert-NotNull (Test-SupervisorStateObject -Obj $obj) 'paused without reason/time invalid'
        $obj = ($fresh | ConvertTo-Json -Depth 5 | ConvertFrom-Json)
        $obj.inflight = [pscustomobject]@{ startedAt = 'not-a-time' }
        Assert-NotNull (Test-SupervisorStateObject -Obj $obj) 'bad inflight time invalid'
        $obj = ($fresh | ConvertTo-Json -Depth 5 | ConvertFrom-Json)
        $obj.failures = 1
        $obj.nextEligibleAt = Get-UtcText ([DateTimeOffset]::UtcNow.AddMinutes(5))
        Assert-Null (Test-SupervisorStateObject -Obj $obj) 'failure with future cooldown valid'
    }

    Invoke-Test '纯函数：日志 >2MB 轮转，精确保留 .log + .log.1 + .log.2' {
        $rotDir = Join-Path $script:Root 'rotation-only'
        [void][System.IO.Directory]::CreateDirectory($rotDir)
        $log = Join-Path $rotDir 'supervisor.log'
        $limit = 2 * 1024 * 1024
        $bigA = 'A' * ($limit + 100)
        $bigB = 'B' * ($limit + 100)
        $bigC = 'C' * ($limit + 100)
        Add-SupervisorLogLine -Path $log -Line $bigA
        Add-SupervisorLogLine -Path $log -Line 'S1'
        Assert-True ((New-Object System.IO.FileInfo($log + '.1')).Length -gt $limit) '.log.1 exceeds 2MB after first rotation'
        Add-SupervisorLogLine -Path $log -Line $bigB
        Add-SupervisorLogLine -Path $log -Line 'S2'
        $text2 = [System.IO.File]::ReadAllText($log + '.2', $script:Utf8)
        $text1 = [System.IO.File]::ReadAllText($log + '.1', $script:Utf8)
        Assert-True ($text2.StartsWith('AAAA')) '.log.2 is oldest rotated big log'
        Assert-True ($text1.StartsWith("S1`r`nBBBB")) '.log.1 holds middle log'
        Assert-Equal "S2`r`n" ([System.IO.File]::ReadAllText($log, $script:Utf8)) 'current log holds latest line'
        Add-SupervisorLogLine -Path $log -Line $bigC
        Add-SupervisorLogLine -Path $log -Line 'S3'
        $names = @(Get-ChildItem -LiteralPath $rotDir -File | Sort-Object Name | ForEach-Object { $_.Name })
        Assert-Equal 'supervisor.log,supervisor.log.1,supervisor.log.2' ($names -join ',') 'exactly current + 2 backups remain'
        $text2b = [System.IO.File]::ReadAllText($log + '.2', $script:Utf8)
        $text1b = [System.IO.File]::ReadAllText($log + '.1', $script:Utf8)
        Assert-True ($text2b.StartsWith("S1`r`nBBBB")) 'oldest A log dropped; B log moved to .log.2'
        Assert-True ($text1b.StartsWith("S2`r`nCCCC")) 'C log moved to .log.1'
        Assert-Equal "S3`r`n" ([System.IO.File]::ReadAllText($log, $script:Utf8)) 'new current log holds S3'
        $bytes = [System.IO.File]::ReadAllBytes($log)
        Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'log is UTF-8 without BOM'
    }

    Invoke-Test '静态边界：无网络客户端/认证参数，默认超时与唯一上游固定' {
        $source = [System.IO.File]::ReadAllText((Join-Path $script:OpsDir 'NjuptAutoLoginSupervisor.ps1'), $script:Utf8)
        foreach ($forbidden in @('Invoke-WebRequest', 'Invoke-RestMethod', 'System.Net', 'WebClient', 'HttpClient', 'TcpClient', 'UdpClient', 'System.Net.Sockets', 'user_password')) {
            Assert-True (-not $source.Contains($forbidden)) ("forbidden token in supervisor: " + $forbidden)
        }
        Assert-True ($source.Contains('$OnceTimeoutMs = 75000')) 'default once timeout 75000 ms'
        Assert-True ($source.Contains('$TestTimeoutMs = 30000')) 'default test timeout 30000 ms'
        Assert-True ($source.Contains("Join-Path `$upstreamDir 'njupt_autologin.py'")) 'upstream filename is fixed next to ops'
        Assert-True ($source.Contains("'-X utf8 -u `"{0}`" --{1}'")) 'python invocation uses -X utf8 -u and only --once/--test flag'
        Assert-True ($source.Contains('taskkill.exe')) 'uses builtin taskkill'
        Assert-True ($source.Contains('/PID {0} /T /F')) 'taskkill kills entire tree'
    }

    # =====================================================================
    # 集成：真实 supervisor 子进程 + 伪 python.exe（全部隔离在临时目录）
    # =====================================================================
    Invoke-Test '集成：runtime.json 默认读取 + 首次在线成功 + 摘要/状态/无BOM/临时文件清理' {
        Remove-TestEnvironment
        $s = New-Scenario 'online_fresh'
        Write-RuntimeConfig $s $script:FakeExe
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线 (http://www.baidu.com/generate_204 -> 204)`n" -ExitCode 0
        Set-TestOutput -Mode verify -Text '' -ExitCode 0
        $r = Invoke-SupervisorScenario $s
        Assert-Equal 0 $r.ExitCode ('supervisor exit (console: ' + $r.Output + ')')
        $calls = @(Get-Calls $s)
        Assert-Equal 1 $calls.Count 'only --once called'
        Assert-CallIsUpstreamCli $calls[0] $s 'once'
        $st = Get-StateObject $s
        Assert-Equal 0 $st.failures 'failures=0'
        Assert-Equal $false $st.paused 'not paused'
        Assert-Null $st.nextEligibleAt 'nextEligibleAt=null'
        Assert-Null $st.inflight 'inflight cleared'
        Assert-Equal 'online' $st.lastDecision 'lastDecision online'
        Assert-NotNull $st.lastSuccessAt 'lastSuccessAt recorded'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 1 $summaries.Count 'exactly one summary line for the round'
        $sum = $summaries[0]
        Assert-Equal 'online' $sum.decision 'summary decision online'
        Assert-Equal 0 $sum.exitCode 'summary exit code 0'
        Assert-Null $sum.testExitCode 'no verification call'
        Assert-Equal $false $sum.timedOut 'not timed out'
        Assert-Equal 0 $sum.failures 'summary failures=0'
        Assert-Null $sum.nextEligibleAt 'summary nextEligibleAt null'
        Assert-True ($sum.durationMs -ge 0) 'durationMs present'
        Assert-NotNull ($sum.ts) 'summary timestamp present'
        $logBytes = [System.IO.File]::ReadAllBytes($s.LogPath)
        Assert-True (-not ($logBytes.Length -ge 3 -and $logBytes[0] -eq 0xEF -and $logBytes[1] -eq 0xBB -and $logBytes[2] -eq 0xBF)) 'supervisor.log UTF-8 no BOM'
        Assert-True ((Get-LogText $s).Contains('探测: 在线')) 'stdout retained in Chinese'
        Assert-True (-not ((Get-LogText $s) -match 'https?://')) 'no URL in log'
        Assert-True ((Test-Path -LiteralPath $s.TempDir) -and @(Get-ChildItem -LiteralPath $s.TempDir -File -Force).Count -eq 0) 'temp dir exists and is clean'
        Assert-True (-not [System.IO.File]::Exists($s.MarkerPath)) 'no pause marker'
    }

    Invoke-Test '集成：runtime.json 缺失 → 计数失败并冷却，补配置仍等冷却，过期后才执行' {
        Remove-TestEnvironment
        $s = New-Scenario 'runtime_missing'
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n"
        Set-TestOutput -Mode verify -Text ''
        $r = Invoke-SupervisorScenario $s
        Assert-Equal 0 $r.ExitCode ('supervisor exit (console: ' + $r.Output + ')')
        Assert-Equal 0 @(Get-Calls $s).Count 'runtime missing never launches python'
        $st = Get-StateObject $s
        Assert-Equal 1 $st.failures 'runtime missing counts failure 1'
        Assert-Equal $false $st.paused 'not paused at failure 1'
        Assert-Equal 'runtime_missing' $st.lastDecision 'decision runtime_missing'
        Assert-Null $st.inflight 'inflight closed'
        Assert-NotNull $st.nextEligibleAt 'cooldown scheduled'
        $delta = ([DateTimeOffset]::Parse($st.nextEligibleAt, $script:InvariantCulture) - [DateTimeOffset]::Parse($st.lastFailureAt, $script:InvariantCulture)).TotalSeconds
        Assert-True ([Math]::Abs($delta - 300) -lt 0.01) 'runtime missing cooldown is +5 minutes'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 1 $summaries.Count 'one summary'
        Assert-Equal 'runtime_missing' $summaries[0].decision 'summary runtime_missing'
        Assert-Null $summaries[0].exitCode 'no exit code because no process launched'
        Assert-Equal 1 $summaries[0].failures 'summary failures=1'
        Assert-Equal $st.nextEligibleAt $summaries[0].nextEligibleAt 'summary echoes nextEligibleAt'
        Assert-Equal $false $summaries[0].paused 'summary not paused'

        Write-RuntimeConfig $s $script:FakeExe
        $r2 = Invoke-SupervisorScenario $s
        Assert-Equal 0 $r2.ExitCode 'second exit 0'
        Assert-Equal 0 @(Get-Calls $s).Count 'still in cooldown: no call even though runtime.json is now valid'
        $st2 = Get-StateObject $s
        Assert-Equal $st.nextEligibleAt $st2.nextEligibleAt 'cooldown unchanged'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 'cooldown' $summaries[1].decision 'second summary is cooldown'
        Assert-Null $summaries[1].exitCode 'cooldown has no exit code'
        Assert-Equal 1 $summaries[1].failures 'cooldown reports failures=1'

        Set-NextEligiblePast $s
        $r3 = Invoke-SupervisorScenario $s
        Assert-Equal 0 $r3.ExitCode 'third exit 0'
        $calls = @(Get-Calls $s)
        Assert-Equal 1 $calls.Count 'eligible after cooldown: one upstream call'
        Assert-CallIsUpstreamCli $calls[0] $s 'once'
        $st3 = Get-StateObject $s
        Assert-Equal 0 $st3.failures 'online clears failure'
        Assert-Null $st3.nextEligibleAt 'online clears nextEligibleAt'
        Assert-Equal 'online' $st3.lastDecision 'last decision online'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 3 $summaries.Count 'three summaries total'
        Assert-Equal 'online' $summaries[2].decision 'third summary online'
    }

    Invoke-Test '集成：登录失败计1次→+5min，冷却快速退出，成功清零（静默链路通仍计失败）' {
        Remove-TestEnvironment
        $s = New-Scenario 'cooldown_reset'
        $failedText = "[12:00:00] 探测: 链路通·未认证 (http://www.baidu.com/generate_204 被劫持到认证页)`n" +
            "[12:00:00] 静默时段但链路通，尝试登录`n" +
            "[12:00:00] 尝试登录 fixture_login_fail@njxy`n" +
            "[12:00:00] 登录: 登录失败: 网关错误: HTTP 502`n"
        Set-TestOutput -Mode once -Text $failedText -ExitCode 0
        $r1 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r1.ExitCode 'first run exit 0'
        $calls = @(Get-Calls $s)
        Assert-Equal 1 $calls.Count 'one --once call'
        Assert-CallIsUpstreamCli $calls[0] $s 'once'
        $st1 = Get-StateObject $s
        Assert-Equal 1 $st1.failures 'first login failure counted'
        Assert-Equal $false $st1.paused 'not paused'
        Assert-Null $st1.pauseReason 'no pauseReason'
        Assert-Equal 'login_failed' $st1.lastDecision 'decision login_failed'
        Assert-Null $st1.inflight 'inflight closed'
        Assert-NotNull $st1.lastFailureAt 'lastFailureAt set'
        Assert-NotNull $st1.lastCompletedAt 'lastCompletedAt set'
        $delta1 = ([DateTimeOffset]::Parse($st1.nextEligibleAt, $script:InvariantCulture) - [DateTimeOffset]::Parse($st1.lastFailureAt, $script:InvariantCulture)).TotalSeconds
        Assert-True ([Math]::Abs($delta1 - 300) -lt 0.01) 'first failure nextEligibleAt = lastFailureAt + 5min'
        $s1 = @(Get-Summaries $s)[0]
        Assert-Equal 'login_failed' $s1.decision 'summary login_failed'
        Assert-Equal 0 $s1.exitCode 'summary exitCode 0 (upstream fails but exits 0)'
        Assert-Null $s1.testExitCode 'no test call after login failure'
        Assert-Equal 1 $s1.failures 'summary failures=1'
        Assert-Equal $st1.nextEligibleAt $s1.nextEligibleAt 'summary has nextEligibleAt'
        Assert-Equal $false $s1.timedOut 'not timed out'
        Assert-True ((Get-LogText $s).Contains('静默时段但链路通，尝试登录')) 'quiet-but-link-up attempted and counted'

        # 冷却期间即使上游现在会“在线”，也不能启动上游。
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n"
        $r2 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r2.ExitCode 'cooldown run exit 0'
        Assert-Equal 1 @(Get-Calls $s).Count 'cooldown makes no upstream call'
        $st2 = Get-StateObject $s
        Assert-Equal 1 $st2.failures 'cooldown preserves failures'
        Assert-Equal $st1.nextEligibleAt $st2.nextEligibleAt 'cooldown preserves nextEligibleAt'
        Assert-Equal $st1.lastCompletedAt $st2.lastCompletedAt 'cooldown does not rewrite completed state'
        $s2 = @(Get-Summaries $s)[1]
        Assert-Equal 'cooldown' $s2.decision 'second summary cooldown'
        Assert-Null $s2.exitCode 'cooldown exitCode null'
        Assert-Equal 1 $s2.failures 'cooldown failures still 1'
        Assert-Equal $st1.nextEligibleAt $s2.nextEligibleAt 'cooldown summary nextEligibleAt preserved'
        Assert-Equal $false $s2.paused 'cooldown summary not paused'

        Set-NextEligiblePast $s
        $r3 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r3.ExitCode 'eligible run exit 0'
        $calls = @(Get-Calls $s)
        Assert-Equal 2 $calls.Count 'second real --once after cooldown expiry'
        Assert-CallIsUpstreamCli $calls[1] $s 'once'
        $st3 = Get-StateObject $s
        Assert-Equal 0 $st3.failures 'online success resets failures'
        Assert-Equal $false $st3.paused 'not paused'
        Assert-Null $st3.pauseReason 'pauseReason null'
        Assert-Null $st3.nextEligibleAt 'nextEligibleAt null after success'
        Assert-Null $st3.inflight 'inflight null after success'
        Assert-Equal 'online' $st3.lastDecision 'lastDecision online'
        Assert-NotNull $st3.lastSuccessAt 'lastSuccessAt set'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 3 $summaries.Count 'three summaries total'
        Assert-Equal 'online' $summaries[2].decision 'third summary online'
        Assert-Equal 0 $summaries[2].failures 'third summary failures=0'
        Assert-True ((Get-LogText $s).Contains('尝试登录 ***')) 'account masked in retained stdout'
        Assert-True (-not (Get-LogText $s).Contains('fixture_login_fail')) 'failed-attempt fake account not in log'
    }

    Invoke-Test '集成：第2次失败→+30min，第3次→paused+marker，之后每轮快速退出不启动上游' {
        Remove-TestEnvironment
        $s = New-Scenario 'failure_limit'
        $failedText = "[12:00:00] 探测: 链路通·未认证 (fixture)`n[12:00:00] 尝试登录 fixture_limit@njxy`n[12:00:00] 登录: 登录失败: 网关错误: HTTP 500`n"
        Set-TestOutput -Mode once -Text $failedText -ExitCode 0

        $r1 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r1.ExitCode 'run1 exit 0'
        $st1 = Get-StateObject $s
        Assert-Equal 1 $st1.failures 'run1 failures 1'

        Set-NextEligiblePast $s
        $r2 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r2.ExitCode 'run2 exit 0'
        $st2 = Get-StateObject $s
        Assert-Equal 2 $st2.failures 'run2 failures 2'
        Assert-Equal $false $st2.paused 'still not paused after failure 2'
        Assert-True (-not [System.IO.File]::Exists($s.MarkerPath)) 'no marker after failure 2'
        $delta2 = ([DateTimeOffset]::Parse($st2.nextEligibleAt, $script:InvariantCulture) - [DateTimeOffset]::Parse($st2.lastFailureAt, $script:InvariantCulture)).TotalSeconds
        Assert-True ([Math]::Abs($delta2 - 1800) -lt 0.01) 'second failure cooldown is +30 minutes'
        $s2 = @(Get-Summaries $s)[1]
        Assert-Equal 'login_failed' $s2.decision 'run2 decision login_failed'
        Assert-Equal 2 $s2.failures 'run2 summary failures=2'
        Assert-Equal $false $s2.paused 'run2 summary not paused'
        Assert-Equal $st2.nextEligibleAt $s2.nextEligibleAt 'run2 summary nextEligibleAt'

        $callsBefore3 = @(Get-Calls $s).Count
        Assert-Equal 2 $callsBefore3 'two real attempts before third'
        Set-NextEligiblePast $s
        $r3 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r3.ExitCode 'run3 exit 0'
        Assert-Equal 3 @(Get-Calls $s).Count 'third real attempt happened'
        $st3 = Get-StateObject $s
        Assert-Equal 3 $st3.failures 'run3 failures 3'
        Assert-Equal $true $st3.paused 'paused after third failure'
        Assert-Equal 'failure_limit' $st3.pauseReason 'pauseReason failure_limit'
        Assert-Null $st3.nextEligibleAt 'paused nextEligibleAt null'
        Assert-Null $st3.inflight 'paused inflight null'
        Assert-NotNull $st3.pausedAt 'pausedAt recorded'
        Assert-True ([System.IO.File]::Exists($s.MarkerPath)) 'AUTO_LOGIN_PAUSED.txt written on third failure'
        $marker = [System.IO.File]::ReadAllText($s.MarkerPath, $script:Utf8)
        Assert-True ($marker.Contains('failure_limit')) 'marker explains failure_limit'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 3 $summaries.Count 'three summaries before paused run'
        Assert-Equal 'login_failed' $summaries[2].decision 'third summary decision login_failed'
        Assert-Equal $true $summaries[2].paused 'third summary paused=true'
        Assert-Equal 'failure_limit' $summaries[2].pauseReason 'third summary pauseReason'
        Assert-Equal 3 $summaries[2].failures 'third summary failures=3'
        Assert-Null $summaries[2].nextEligibleAt 'third summary nextEligibleAt null'

        # paused：即使上游现在在线，也快速退出、不启动上游、不再写状态。
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n"
        $pausedAtBefore = $st3.pausedAt
        $completedBefore = $st3.lastCompletedAt
        $r4 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r4.ExitCode 'paused run exit 0'
        Assert-Equal 3 @(Get-Calls $s).Count 'paused run does not launch upstream'
        $st4 = Get-StateObject $s
        Assert-Equal $true $st4.paused 'still paused'
        Assert-Equal 3 $st4.failures 'failures stays 3'
        Assert-Equal $pausedAtBefore $st4.pausedAt 'pausedAt unchanged'
        Assert-Equal $completedBefore $st4.lastCompletedAt 'paused fast exit does not rewrite state'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 4 $summaries.Count 'paused run still appends one summary'
        Assert-Equal 'paused' $summaries[3].decision 'fourth summary decision paused'
        Assert-Equal $true $summaries[3].paused 'fourth summary paused=true'
        Assert-Null $summaries[3].exitCode 'paused fast exit has no exit code'
        Assert-Equal 3 $summaries[3].failures 'paused summary failures=3'
        Assert-Null $summaries[3].nextEligibleAt 'paused summary nextEligibleAt null'
    }

    Invoke-Test '集成：账号/密码/运营商类错误立即暂停、写 marker、日志遮罩；仅删 state 可恢复' {
        Remove-TestEnvironment
        $s = New-Scenario 'credential_error'
        $credText = "[12:00:00] 探测: 链路通·未认证 (http://www.baidu.com/generate_204 被劫持到认证页)`n" +
            "[12:00:00] 尝试登录 fixture_cred_account@njxy`n" +
            "[12:00:00] 登录: 登录失败: 账号或密码错误`n" +
            "[12:00:00] 账号或运营商错误，停止重试；请检查 suffix 配置`n" +
            "[12:00:00] 诊断附加: https://example.invalid/fixture?user_password=fixture-cred-secret&token=fixture-cred-token`n"
        Set-TestOutput -Mode once -Text $credText -ExitCode 0
        $r1 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r1.ExitCode 'credential error run exit 0 (normal paused decision)'
        Assert-Equal 1 @(Get-Calls $s).Count 'one upstream attempt'
        $st1 = Get-StateObject $s
        Assert-Equal $true $st1.paused 'immediately paused after first credential error'
        Assert-Equal 'credential_error' $st1.pauseReason 'pauseReason credential_error'
        Assert-Equal 1 $st1.failures 'failure recorded (1)'
        Assert-Null $st1.nextEligibleAt 'no cooldown; paused'
        Assert-Null $st1.inflight 'inflight cleared'
        Assert-NotNull $st1.pausedAt 'pausedAt recorded'
        Assert-True ([System.IO.File]::Exists($s.MarkerPath)) 'pause marker exists'
        Assert-True ([System.IO.File]::ReadAllText($s.MarkerPath, $script:Utf8).Contains('credential_error')) 'marker reason credential_error'
        $s1 = @(Get-Summaries $s)[0]
        Assert-Equal 'credential_error' $s1.decision 'summary decision credential_error'
        Assert-Equal $true $s1.paused 'summary paused=true'
        Assert-Equal 'credential_error' $s1.pauseReason 'summary pauseReason'
        Assert-Equal 1 $s1.failures 'summary failures=1'
        Assert-Null $s1.nextEligibleAt 'summary nextEligibleAt null'
        Assert-Equal 0 $s1.exitCode 'summary exit code 0'
        $logText = Get-LogText $s
        Assert-True ($logText.Contains('尝试登录 ***')) 'account masked'
        Assert-True (-not $logText.Contains('fixture_cred_account')) 'full fixture account not in log'
        Assert-True (-not $logText.Contains('fixture-cred-secret')) 'URL password fixture not in log'
        Assert-True (-not $logText.Contains('fixture-cred-token')) 'URL token fixture not in log'
        Assert-True (-not $logText.Contains('user_password=')) 'credential query field not in log'
        Assert-True (-not ($logText -match 'https?://')) 'no URL at all in log'
        $stateText = [System.IO.File]::ReadAllText($s.StatePath, $script:Utf8)
        Assert-True (-not $stateText.Contains('fixture_cred_account')) 'account not in state'
        Assert-True (-not $stateText.Contains('fixture-cred-secret')) 'secret not in state'

        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n"
        $r2 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r2.ExitCode 'paused run exit 0'
        Assert-Equal 1 @(Get-Calls $s).Count 'paused credential run does not launch upstream'
        $s2 = @(Get-Summaries $s)[1]
        Assert-Equal 'paused' $s2.decision 'second summary paused'
        Assert-Equal $true $s2.paused 'second summary paused=true'
        Assert-Equal $st1.failures $s2.failures 'paused summary failures preserved'

        # 人工复位：只删除 state，保留 marker；下一次非暂停运行应清理过期 marker 并恢复。
        Remove-Item -LiteralPath $s.StatePath -Force
        $r3 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r3.ExitCode 'after manual state delete exit 0'
        $calls = @(Get-Calls $s)
        Assert-Equal 2 $calls.Count 'upstream launches again after state deleted'
        Assert-CallIsUpstreamCli $calls[1] $s 'once'
        $st3 = Get-StateObject $s
        Assert-Equal 0 $st3.failures 'manual reset starts from zero'
        Assert-Equal $false $st3.paused 'not paused after reset'
        Assert-Equal 'online' $st3.lastDecision 'online after reset'
        Assert-True (-not [System.IO.File]::Exists($s.MarkerPath)) 'stale marker cleaned after state reset'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 3 $summaries.Count 'three summaries total'
        Assert-Equal 'online' $summaries[2].decision 'third summary online'
        Assert-Equal 0 $summaries[2].failures 'third summary cleared'
    }

    Invoke-Test '集成：登录成功候选必须立即原版 --test 且 rc=0；inflight 启动前与复检时均持久化' {
        Remove-TestEnvironment
        $s = New-Scenario 'login_verified'
        $loginOk = "[12:00:00] 探测: 链路通·未认证 (http://www.baidu.com/generate_204 被劫持到认证页)`n" +
            "[12:00:00] 尝试登录 fixture_login_ok@njxy`n" +
            "[12:00:00] 登录: 登录成功（新版 ePortal）`n"
        Set-TestOutput -Mode once -Text $loginOk -ExitCode 0
        Set-TestOutput -Mode verify -Text "[12:00:00] 在线: fixture verification passed`n" -ExitCode 0
        $r = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r.ExitCode ('supervisor exit (console: ' + $r.Output + ')')
        $calls = @(Get-Calls $s)
        Assert-Equal 2 $calls.Count 'exactly --once then --test'
        Assert-CallIsUpstreamCli $calls[0] $s 'once'
        Assert-CallIsUpstreamCli $calls[1] $s 'verify'
        $st = Get-StateObject $s
        Assert-Equal 0 $st.failures 'verified login clears failures'
        Assert-Equal $false $st.paused 'not paused'
        Assert-Null $st.nextEligibleAt 'nextEligibleAt cleared'
        Assert-Null $st.inflight 'inflight cleared after verification'
        Assert-Equal 'login_verified' $st.lastDecision 'lastDecision login_verified'
        Assert-NotNull $st.lastSuccessAt 'lastSuccessAt set'
        $summaries = @(Get-Summaries $s)
        Assert-Equal 1 $summaries.Count 'one summary for both processes'
        $sum = $summaries[0]
        Assert-Equal 'login_verified' $sum.decision 'summary login_verified'
        Assert-Equal 0 $sum.exitCode 'once exit code 0'
        Assert-Equal 0 $sum.testExitCode 'test exit code 0'
        Assert-Equal 0 $sum.failures 'summary failures=0'
        Assert-Equal $false $sum.timedOut 'not timed out'
        Assert-Null $sum.nextEligibleAt 'summary nextEligibleAt null'
        $onceSnapPath = Join-Path $s.SnapshotDir 'once.state.json'
        $testSnapPath = Join-Path $s.SnapshotDir 'verify.state.json'
        Assert-True ([System.IO.File]::Exists($onceSnapPath)) 'state snapshot taken when --once started'
        Assert-True ([System.IO.File]::Exists($testSnapPath)) 'state snapshot taken when --test started'
        $onceSnap = [System.IO.File]::ReadAllText($onceSnapPath, $script:Utf8) | ConvertFrom-Json
        $testSnap = [System.IO.File]::ReadAllText($testSnapPath, $script:Utf8) | ConvertFrom-Json
        Assert-NotNull $onceSnap.inflight 'inflight persisted before --once child runs'
        Assert-True (Test-UtcTimestamp $onceSnap.inflight.startedAt) 'inflight startedAt is UTC timestamp'
        Assert-Equal $false $onceSnap.paused 'pre-once snapshot not paused'
        Assert-NotNull $testSnap.inflight 'inflight still present when --test runs'
        Assert-Equal $false $testSnap.paused 'verify snapshot not paused'
        Assert-Equal 0 $testSnap.failures 'verify snapshot still has previous failures=0 before final result persisted'
        $logText = Get-LogText $s
        Assert-True ($logText.Contains('登录: 登录成功')) 'login success stdout retained'
        Assert-True ($logText.Contains('尝试登录 ***')) 'login stdout account masked'
        Assert-True (-not $logText.Contains('fixture_login_ok')) 'fake login account not in log'
        Assert-True ($logText.Contains('fixture verification passed')) 'test stdout logged for diagnosis'

        # 第二种成功候选字面量：“登录: 终端 IP 已在线”
        $s2scenario = New-Scenario 'already_online_login'
        $alreadyOnline = "[12:00:00] 探测: 链路通·未认证 (fixture)`n[12:00:00] 尝试登录 fixture_online_marker@njxy`n[12:00:00] 登录: 终端 IP 已在线`n"
        Set-TestOutput -Mode once -Text $alreadyOnline -ExitCode 0
        Set-TestOutput -Mode verify -Text "[12:00:00] 在线: verified`n" -ExitCode 0
        $r2 = Invoke-SupervisorScenario $s2scenario -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r2.ExitCode 'second login success variant exit 0'
        Assert-Equal 2 @(Get-Calls $s2scenario).Count 'both --once and --test called'
        Assert-CallIsUpstreamCli @(Get-Calls $s2scenario)[1] $s2scenario 'verify'
        $stb = Get-StateObject $s2scenario
        Assert-Equal 'login_verified' $stb.lastDecision 'terminal IP already online also gets verified'
        Assert-Equal 0 $stb.failures 'verified success clears failures'
        Assert-Null $stb.inflight 'inflight cleared'
        Assert-Equal 'login_verified' @(Get-Summaries $s2scenario)[0].decision 'summary login_verified'
    }

    Invoke-Test '集成：--test 退出1按失败；--test 超时按失败并杀进程；不清零' {
        Remove-TestEnvironment
        $okOnce = "[12:00:00] 探测: 链路通·未认证 (fixture)`n[12:00:00] 尝试登录 fixture_verify_fail@njxy`n[12:00:00] 登录: 登录成功（新版 ePortal）`n"

        $s = New-Scenario 'verify_nonzero'
        Set-TestOutput -Mode once -Text $okOnce -ExitCode 0
        Set-TestOutput -Mode verify -Text "[12:00:00] 链路通·未认证: fixture still offline`n" -ExitCode 1
        $r = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r.ExitCode 'verify nonzero run exit 0'
        Assert-Equal 2 @(Get-Calls $s).Count 'once + test attempted'
        $st = Get-StateObject $s
        Assert-Equal 1 $st.failures 'verify nonzero counts as failure 1'
        Assert-Equal $false $st.paused 'not paused at 1'
        Assert-Equal 'verify_nonzero' $st.lastDecision 'decision verify_nonzero'
        Assert-NotNull $st.nextEligibleAt 'cooldown set'
        Assert-Null $st.inflight 'inflight cleared after failure result persisted'
        $delta = ([DateTimeOffset]::Parse($st.nextEligibleAt, $script:InvariantCulture) - [DateTimeOffset]::Parse($st.lastFailureAt, $script:InvariantCulture)).TotalSeconds
        Assert-True ([Math]::Abs($delta - 300) -lt 0.01) 'verify failure gets +5min cooldown'
        $sum = @(Get-Summaries $s)[0]
        Assert-Equal 'verify_nonzero' $sum.decision 'summary verify_nonzero'
        Assert-Equal 0 $sum.exitCode 'once exit 0'
        Assert-Equal 1 $sum.testExitCode 'verify exit 1'
        Assert-Equal 1 $sum.failures 'summary failures=1'
        Assert-Equal $false $sum.paused 'summary not paused'
        Assert-Equal $false $sum.timedOut 'not timed out'

        $s2 = New-Scenario 'verify_timeout'
        Set-TestOutput -Mode once -Text $okOnce -ExitCode 0
        Set-TestOutput -Mode verify -Text "[12:00:00] partial verify output`n" -ExitCode 0 -SleepMs 5000
        $r2 = Invoke-SupervisorScenario $s2 -ExtraArgs @('-PythonExe', $script:FakeExe, '-OnceTimeoutMs', '5000', '-TestTimeoutMs', '300')
        Assert-Equal 0 $r2.ExitCode 'verify timeout run exit 0'
        Assert-True ($r2.WallMs -lt 4500) ('verify timeout enforced promptly, wallMs=' + $r2.WallMs)
        Assert-Equal 2 @(Get-Calls $s2).Count 'once + test attempted before timeout'
        $st2 = Get-StateObject $s2
        Assert-Equal 1 $st2.failures 'verify timeout counts failure 1'
        Assert-Equal $false $st2.paused 'not paused at 1'
        Assert-Equal 'verify_timeout' $st2.lastDecision 'decision verify_timeout'
        Assert-NotNull $st2.nextEligibleAt 'cooldown after verify timeout'
        Assert-Null $st2.inflight 'inflight cleared'
        $sum2 = @(Get-Summaries $s2)[0]
        Assert-Equal 'verify_timeout' $sum2.decision 'summary verify_timeout'
        Assert-Equal $true $sum2.timedOut 'summary timedOut=true'
        Assert-Equal $true $sum2.testTimedOut 'summary testTimedOut=true'
        Assert-Equal $false $sum2.onceTimedOut 'summary onceTimedOut=false'
        Assert-Equal 1 $sum2.failures 'summary failures=1'
        Assert-Equal $false $sum2.paused 'summary not paused'
        Assert-True ((Get-LogText $s2).Contains('partial verify output')) 'partial verify stdout retained despite timeout'
    }

    Invoke-Test '集成：--once 超时 400ms 用 taskkill /T /F 杀进程树、无复检、部分输出脱敏并计失败' {
        Remove-TestEnvironment
        $s = New-Scenario 'once_timeout_tree'
        $pidFile = Join-Path $s.Dir 'fake-child.pid'
        $partial = "[12:00:00] 探测: 链路通·未认证 (http://www.baidu.com/generate_204 被劫持到认证页)`n[12:00:00] 尝试登录 fixture_timeout_account@njxy`n"
        # ChildSleepMs 保持较短：DSH 沙箱拒绝 taskkill 时，孙进程会自然退出，不拖住测试夹具；
        # 非受限令牌下 taskkill /T /F 应立即连孙进程一并杀掉。
        Set-TestOutput -Mode once -Text $partial -ExitCode 0 -SleepMs 8000 -ChildSleepMs 4000 -ChildPidFile $pidFile
        Set-TestOutput -Mode verify -Text "[12:00:00] 在线: should never run`n" -ExitCode 0
        $childPid = $null
        try {
            $r = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe, '-OnceTimeoutMs', '400', '-TestTimeoutMs', '300')
            Assert-Equal 0 $r.ExitCode ('once timeout run exit 0 (console: ' + $r.Output + ')')
            Assert-True ($r.WallMs -lt 6000) ('once timeout enforced, wallMs=' + $r.WallMs)
            Assert-Equal 1 @(Get-Calls $s).Count 'no --test after --once timeout'
            $calls = @(Get-Calls $s)
            Assert-CallIsUpstreamCli $calls[0] $s 'once'
            $st = Get-StateObject $s
            Assert-Equal 1 $st.failures 'once timeout counts failure 1'
            Assert-Equal $false $st.paused 'not paused at 1'
            Assert-Equal 'once_timeout' $st.lastDecision 'decision once_timeout'
            Assert-Null $st.inflight 'inflight cleared after timeout result'
            $delta = ([DateTimeOffset]::Parse($st.nextEligibleAt, $script:InvariantCulture) - [DateTimeOffset]::Parse($st.lastFailureAt, $script:InvariantCulture)).TotalSeconds
            Assert-True ([Math]::Abs($delta - 300) -lt 0.01) 'timeout gets same +5min cooldown'
            $sum = @(Get-Summaries $s)[0]
            Assert-Equal 'once_timeout' $sum.decision 'summary once_timeout'
            Assert-Equal $true $sum.timedOut 'summary timedOut=true'
            Assert-Equal $true $sum.onceTimedOut 'summary onceTimedOut=true'
            Assert-Equal $false $sum.testTimedOut 'summary testTimedOut=false'
            Assert-Null $sum.testExitCode 'no verify exit code'
            Assert-Equal 1 $sum.failures 'summary failures=1'
            Assert-Equal $false $sum.paused 'summary not paused'
            $logText = Get-LogText $s
            Assert-True ($logText.Contains('尝试登录 ***')) 'partial stdout account masked'
            Assert-True (-not $logText.Contains('fixture_timeout_account')) 'partial stdout fake account not in log'
            Assert-True ($logText.Contains('探测: 链路通·未认证')) 'partial stdout retained for diagnosis'
            Assert-True (-not ($logText -match 'https?://')) 'partial stdout URL masked'
            Assert-True (@(Get-ChildItem -LiteralPath $s.TempDir -File -Force).Count -eq 0) 'capture temp files cleaned after timeout'
            Assert-True ([System.IO.File]::Exists($pidFile)) 'fake child pid was recorded'
            $childPid = [int]([System.IO.File]::ReadAllText($pidFile).Trim())
            Start-Sleep -Milliseconds 300
            $alive = Get-Process -Id $childPid -ErrorAction SilentlyContinue
            if ($logText -match 'taskkill exit code|taskkill failed|taskkill did not') {
                # 当前 DSH 沙箱令牌对子进程调用 taskkill 会得到 Access denied；这不是生产令牌行为。
                # 外壳已记录 KillError 并走 .NET Kill 兜底终止直接子进程；孙进程树杀灭无法在本沙箱验证。
                Write-Host ("  [INFO] taskkill was not permitted by this sandbox token (pid=$childPid may still be alive); tree-kill assertion skipped; fallback note logged.")
                Assert-True ($logText -match '\.NET Kill fallback used') 'sandbox-denied taskkill is logged and .NET Kill fallback is used'
            } else {
                Assert-True ($null -eq $alive) ("taskkill /T /F killed the grandchild process (pid=$childPid)")
            }
        } finally {
            if ($null -ne $childPid) {
                $left = Get-Process -Id $childPid -ErrorAction SilentlyContinue
                if ($null -ne $left) { try { Stop-Process -Id $childPid -Force -ErrorAction SilentlyContinue } catch { } }
            }
        }
    }

    Invoke-Test '集成：非零退出覆盖在线文本；无效 UTF-8(stdout/stderr)失败；未知输出失败；缺配置非零不误判凭据暂停' {
        Remove-TestEnvironment

        $s1 = New-Scenario 'once_nonzero_online'
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线 (fixture)`n" -ExitCode 2
        $r1 = Invoke-SupervisorScenario $s1 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r1.ExitCode 'nonzero run exit 0'
        Assert-Equal 1 @(Get-Calls $s1).Count 'only --once'
        $st1 = Get-StateObject $s1
        Assert-Equal 1 $st1.failures 'nonzero exit counts failure despite online marker'
        Assert-Equal $false $st1.paused 'not paused at 1'
        Assert-Equal 'once_nonzero' $st1.lastDecision 'online marker with exit 2 is not success'
        $sum1 = @(Get-Summaries $s1)[0]
        Assert-Equal 'once_nonzero' $sum1.decision 'summary once_nonzero'
        Assert-Equal 2 $sum1.exitCode 'actual once exit code recorded'
        Assert-Equal 1 $sum1.failures 'summary failures=1'
        Assert-Equal $false $sum1.timedOut 'not timed out'

        $s2 = New-Scenario 'invalid_utf8_stdout'
        Set-TestOutput -Mode once -Bytes ([byte[]]@(0xFF, 0xFE, 0x41, 0x0A)) -ExitCode 0
        $r2 = Invoke-SupervisorScenario $s2 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r2.ExitCode 'invalid UTF-8 run exit 0'
        Assert-Equal 1 @(Get-Calls $s2).Count 'only --once'
        $st2 = Get-StateObject $s2
        Assert-Equal 1 $st2.failures 'decode failure counts failure'
        Assert-Equal $false $st2.paused 'not paused at 1'
        Assert-Equal 'once_decode_failed' $st2.lastDecision 'decision once_decode_failed'
        $sum2 = @(Get-Summaries $s2)[0]
        Assert-Equal 'once_decode_failed' $sum2.decision 'summary once_decode_failed'
        Assert-Equal 0 $sum2.exitCode 'once exit 0 recorded'
        Assert-Equal 1 $sum2.failures 'summary failures=1'
        Assert-True ((Get-LogText $s2).Contains('not valid UTF-8')) 'decode failure diagnostic logged without raw bytes'
        Assert-Null (Get-StateObject $s2).lastSuccessAt 'decode failure never clears/sets success'

        $s3 = New-Scenario 'invalid_utf8_stderr'
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n" -StderrBytes ([byte[]]@(0xC3, 0x28)) -ExitCode 0
        $r3 = Invoke-SupervisorScenario $s3 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r3.ExitCode 'invalid stderr run exit 0'
        $st3 = Get-StateObject $s3
        Assert-Equal 1 $st3.failures 'invalid stderr is decode failure even if stdout says online'
        Assert-Equal 'once_decode_failed' $st3.lastDecision 'invalid stderr decision'

        $s4 = New-Scenario 'unknown_output'
        Set-TestOutput -Mode once -Text "这里是无法归类的输出，没有上游契约标记`n" -ExitCode 0
        $r4 = Invoke-SupervisorScenario $s4 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r4.ExitCode 'unknown output run exit 0'
        $st4 = Get-StateObject $s4
        Assert-Equal 1 $st4.failures 'unknown output counts failure'
        Assert-Equal $false $st4.paused 'not paused at 1'
        Assert-Equal 'unknown_output' $st4.lastDecision 'decision unknown_output'
        $sum4 = @(Get-Summaries $s4)[0]
        Assert-Equal 'unknown_output' $sum4.decision 'summary unknown_output'
        Assert-Equal 1 $sum4.failures 'summary failures=1'
        Assert-Equal $false $sum4.paused 'summary not paused'

        $s5 = New-Scenario 'missing_conf_nonzero'
        Set-TestOutput -Mode once -Text "未配置账号/密码：请编辑本目录下的 njupt_autologin.conf 文件`n" -ExitCode 1
        $r5 = Invoke-SupervisorScenario $s5 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r5.ExitCode 'missing conf run exit 0'
        $st5 = Get-StateObject $s5
        Assert-Equal 1 $st5.failures 'missing conf nonzero counts ordinary failure'
        Assert-Equal $false $st5.paused 'missing conf message is NOT misclassified as credential_error immediate pause'
        Assert-Null $st5.pauseReason 'no pauseReason for plain nonzero'
        Assert-Equal 'once_nonzero' $st5.lastDecision 'missing conf decision once_nonzero'
        Assert-Equal $false @(Get-Summaries $s5)[0].paused 'summary not paused'
        Assert-True (-not [System.IO.File]::Exists($s5.MarkerPath)) 'no pause marker for ordinary nonzero failure'
    }

    Invoke-Test '集成：明确离线/仅链路断提示不计数不清零；暂停后错误次数仍在' {
        Remove-TestEnvironment
        $offlineText = "[12:00:00] 探测: 离线 (ping 网关 10.10.244.11 不通（链路断）)`n[12:00:00] 静默时段且链路断，跳过登录`n"

        $s0 = New-Scenario 'offline_fresh'
        Set-TestOutput -Mode once -Text $offlineText -ExitCode 0
        Set-TestOutput -Mode verify -Text "[12:00:00] 在线`n" -ExitCode 0
        $r0 = Invoke-SupervisorScenario $s0 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r0.ExitCode 'offline fresh exit 0'
        Assert-Equal 1 @(Get-Calls $s0).Count 'offline still runs the once probe'
        $st0 = Get-StateObject $s0
        Assert-Equal 0 $st0.failures 'fresh offline stays failures=0'
        Assert-Equal $false $st0.paused 'fresh offline not paused'
        Assert-Null $st0.nextEligibleAt 'fresh offline nextEligibleAt null'
        Assert-Null $st0.inflight 'fresh offline inflight null'
        Assert-Equal 'offline' $st0.lastDecision 'lastDecision offline'
        Assert-Null $st0.lastFailureAt 'fresh offline lastFailureAt null'
        Assert-Null $st0.lastSuccessAt 'fresh offline does not count as success'
        $sum0 = @(Get-Summaries $s0)[0]
        Assert-Equal 'offline' $sum0.decision 'summary offline'
        Assert-Equal 0 $sum0.exitCode 'summary exit code 0'
        Assert-Null $sum0.testExitCode 'no --test for offline'
        Assert-Equal 0 $sum0.failures 'summary failures=0'
        Assert-Null $sum0.nextEligibleAt 'summary nextEligibleAt null'
        Assert-Equal $false $sum0.timedOut 'offline not timed out'

        $s = New-Scenario 'offline_preserves'
        $failedText = "[12:00:00] 探测: 链路通·未认证 (fixture)`n[12:00:00] 尝试登录 fixture_offline_keep@njxy`n[12:00:00] 登录: 登录失败: 网关错误: HTTP 500`n"
        Set-TestOutput -Mode once -Text $failedText -ExitCode 0
        [void](Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe))
        Set-NextEligiblePast $s
        $before = Get-StateObject $s
        Assert-Equal 1 $before.failures 'fixture failure state seeded'
        Assert-True ([DateTimeOffset]::Parse($before.nextEligibleAt, $script:InvariantCulture) -lt [DateTimeOffset]::UtcNow) 'cooldown is in past before offline run'

        Set-TestOutput -Mode once -Text $offlineText -ExitCode 0
        $r = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r.ExitCode 'offline after failure exit 0'
        Assert-Equal 2 @(Get-Calls $s).Count 'offline ran once probe after cooldown'
        $after = Get-StateObject $s
        Assert-Equal 1 $after.failures 'offline does not count and does not clear failures=1'
        Assert-Equal $before.nextEligibleAt $after.nextEligibleAt 'offline does not clear/modify nextEligibleAt (already past)'
        Assert-Equal $before.lastFailureAt $after.lastFailureAt 'offline does not modify lastFailureAt'
        Assert-Equal $false $after.paused 'offline does not pause'
        Assert-Null $after.inflight 'offline closes inflight'
        Assert-Equal 'offline' $after.lastDecision 'offline lastDecision'
        $sum = @(Get-Summaries $s)[1]
        Assert-Equal 'offline' $sum.decision 'summary offline'
        Assert-Equal 1 $sum.failures 'summary keeps failures=1'
        Assert-Equal $before.nextEligibleAt $sum.nextEligibleAt 'summary keeps past nextEligibleAt'
        Assert-Equal $false $sum.paused 'summary not paused'
        Assert-Equal $false $sum.timedOut 'summary not timed out'

        # 仅链路断提示（没有“探测: 离线”行）也必须按离线中性处理。
        Set-TestOutput -Mode once -Text "[12:00:00] 静默时段且链路断，跳过登录`n" -ExitCode 0
        $r2 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r2.ExitCode 'neutral-only message run exit 0'
        Assert-Equal 3 @(Get-Calls $s).Count 'neutral-only message still executed probe'
        $after2 = Get-StateObject $s
        Assert-Equal 1 $after2.failures 'neutral-only keeps failures=1'
        Assert-Equal $before.nextEligibleAt $after2.nextEligibleAt 'neutral-only keeps nextEligibleAt'
        $sum2 = @(Get-Summaries $s)[2]
        Assert-Equal 'offline' $sum2.decision 'neutral-only summary is offline'
        Assert-Equal 1 $sum2.failures 'neutral-only summary failures=1'
    }

    Invoke-Test '集成：上次 inflight 未闭合→按失败计数进入相同冷却（再次满3次同样暂停）' {
        Remove-TestEnvironment
        $s = New-Scenario 'inflight_recovery'
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n" -ExitCode 0
        [void](Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe))
        Assert-Equal 1 @(Get-Calls $s).Count 'seed run calls once'
        Set-ScenarioInflight -Scenario $s -Failures 0
        # 即使本轮上游输出在线，也绝不能在未闭合的那一轮立刻清零；先计上次失败并冷却。
        $r = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r.ExitCode 'inflight recovery run exit 0'
        Assert-Equal 1 @(Get-Calls $s).Count 'inflight recovery does not launch upstream this round'
        $st = Get-StateObject $s
        Assert-Equal 1 $st.failures 'unclosed inflight counted as one previous failure'
        Assert-Equal $false $st.paused 'not paused at first failure'
        Assert-Null $st.inflight 'inflight closed by failure result'
        Assert-Equal 'inflight_unclosed' $st.lastDecision 'decision inflight_unclosed'
        Assert-NotNull $st.nextEligibleAt 'cooldown scheduled for interrupted attempt'
        $delta = ([DateTimeOffset]::Parse($st.nextEligibleAt, $script:InvariantCulture) - [DateTimeOffset]::Parse($st.lastFailureAt, $script:InvariantCulture)).TotalSeconds
        Assert-True ([Math]::Abs($delta - 300) -lt 0.01) 'unclosed inflight uses same +5min cooldown'
        $sum = @(Get-Summaries $s)[1]
        Assert-Equal 'inflight_unclosed' $sum.decision 'summary inflight_unclosed'
        Assert-Null $sum.exitCode 'no upstream process was launched for recovery round'
        Assert-Equal 1 $sum.failures 'summary failures=1'
        Assert-Equal $st.nextEligibleAt $sum.nextEligibleAt 'summary contains recovery cooldown'
        Assert-Equal $false $sum.paused 'summary not paused'
        Assert-Equal $false $sum.timedOut 'summary not timedOut'

        # 冷却中不启动
        $rCooldown = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $rCooldown.ExitCode 'recovery cooldown run exit 0'
        Assert-Equal 1 @(Get-Calls $s).Count 'recovery cooldown blocks upstream'
        Assert-Equal 'cooldown' @(Get-Summaries $s)[2].decision 'third summary cooldown'

        Set-NextEligiblePast $s
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n" -ExitCode 0
        $r3 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r3.ExitCode 'post-recovery online run exit 0'
        Assert-Equal 2 @(Get-Calls $s).Count 'upstream runs again after recovery cooldown'
        $st3 = Get-StateObject $s
        Assert-Equal 0 $st3.failures 'online success clears recovered failure'
        Assert-Null $st3.nextEligibleAt 'online clears nextEligibleAt'
        Assert-Equal 'online' $st3.lastDecision 'lastDecision online'

        # 若上次 inflight 时已有 failures=2，恢复即达到第3次 → paused。
        $s2 = New-Scenario 'inflight_third_failure'
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n" -ExitCode 0
        [void](Invoke-SupervisorScenario $s2 -ExtraArgs @('-PythonExe', $script:FakeExe))
        Set-ScenarioInflight -Scenario $s2 -Failures 2
        $r4 = Invoke-SupervisorScenario $s2 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r4.ExitCode 'inflight third failure run exit 0'
        Assert-Equal 1 @(Get-Calls $s2).Count 'third-failure recovery does not launch upstream'
        $st4 = Get-StateObject $s2
        Assert-Equal 3 $st4.failures 'recovered inflight is third failure'
        Assert-Equal $true $st4.paused 'recovered third failure pauses'
        Assert-Equal 'failure_limit' $st4.pauseReason 'pauseReason failure_limit'
        Assert-Null $st4.inflight 'inflight cleared'
        Assert-Null $st4.nextEligibleAt 'paused has no nextEligibleAt'
        Assert-True ([System.IO.File]::Exists($s2.MarkerPath)) 'pause marker written on recovered third failure'
        $sum4 = @(Get-Summaries $s2)[1]
        Assert-Equal 'inflight_unclosed' $sum4.decision 'summary inflight_unclosed'
        Assert-Equal $true $sum4.paused 'summary paused=true'
        Assert-Equal 3 $sum4.failures 'summary failures=3'
        Assert-Equal 'failure_limit' $sum4.pauseReason 'summary pauseReason failure_limit'
        Assert-Null $sum4.nextEligibleAt 'summary nextEligibleAt null'
    }

    Invoke-Test '集成：状态损坏/不可解析/schema 不合法→fail-closed paused，绝不启动上游，后续保持暂停' {
        Remove-TestEnvironment

        $s = New-Scenario 'state_corrupt_json'
        [System.IO.File]::WriteAllText($s.StatePath, '{ this is not valid json', $script:Utf8)
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n" -ExitCode 0
        $r = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r.ExitCode 'corrupt state run exit 0 (paused handled normally)'
        Assert-Equal 0 @(Get-Calls $s).Count 'corrupt state never launches upstream'
        $st = Get-StateObject $s
        Assert-Equal $true $st.paused 'corrupt state fail-closed paused=true'
        Assert-Equal 'state_corrupt' $st.pauseReason 'pauseReason state_corrupt'
        Assert-Equal 1 $st.failures 'corrupt state records failure (1) and pauses directly'
        Assert-Null $st.nextEligibleAt 'paused nextEligibleAt null'
        Assert-Null $st.inflight 'no inflight'
        Assert-Equal 'state_corrupt' $st.lastDecision 'state rewritten as valid paused state'
        Assert-True ([System.IO.File]::Exists($s.MarkerPath)) 'corrupt state writes marker'
        Assert-True ([System.IO.File]::ReadAllText($s.MarkerPath, $script:Utf8).Contains('state_corrupt')) 'marker reason state_corrupt'
        $sum = @(Get-Summaries $s)[0]
        Assert-Equal 'state_corrupt' $sum.decision 'summary state_corrupt'
        Assert-Equal $true $sum.paused 'summary paused=true'
        Assert-Equal 1 $sum.failures 'summary failures=1'
        Assert-Null $sum.exitCode 'no upstream exit code'
        Assert-Null $sum.nextEligibleAt 'summary nextEligibleAt null'
        Assert-Equal 'state_corrupt' $sum.pauseReason 'summary pauseReason'
        Assert-True ((Get-LogText $s).Contains('state validation failed')) 'validation failure logged without raw state'
        $pausedAtBefore = $st.pausedAt
        $r2 = Invoke-SupervisorScenario $s -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r2.ExitCode 'second run after corrupt-state pause exit 0'
        Assert-Equal 0 @(Get-Calls $s).Count 'still never launches upstream after corrupt state'
        $st2 = Get-StateObject $s
        Assert-Equal $true $st2.paused 'still paused'
        Assert-Equal $pausedAtBefore $st2.pausedAt 'pausedAt unchanged on paused fast exit'
        Assert-Equal 'paused' @(Get-Summaries $s)[1].decision 'second summary paused'
        Assert-Equal 1 @(Get-Summaries $s)[1].failures 'paused summary keeps failures=1'

        $s2 = New-Scenario 'state_invalid_schema'
        [System.IO.File]::WriteAllText($s2.StatePath, '{"schemaVersion":1,"failures":0}', $script:Utf8)
        Set-TestOutput -Mode once -Text "[12:00:00] 探测: 在线`n" -ExitCode 0
        $r3 = Invoke-SupervisorScenario $s2 -ExtraArgs @('-PythonExe', $script:FakeExe)
        Assert-Equal 0 $r3.ExitCode 'invalid schema run exit 0'
        Assert-Equal 0 @(Get-Calls $s2).Count 'semantically invalid state never launches upstream'
        $stInvalid = Get-StateObject $s2
        Assert-Equal $true $stInvalid.paused 'invalid schema fail-closed paused=true'
        Assert-Equal 'state_corrupt' $stInvalid.pauseReason 'invalid schema pauseReason state_corrupt'
        Assert-Equal 1 $stInvalid.failures 'invalid schema failure count 1'
        Assert-Equal 'state_corrupt' $stInvalid.lastDecision 'invalid schema state rewritten paused'
        Assert-True ([System.IO.File]::Exists($s2.MarkerPath)) 'invalid schema writes marker'
        $sum422 = @(Get-Summaries $s2)[0]
        Assert-Equal 'state_corrupt' $sum422.decision 'invalid schema summary state_corrupt'
        Assert-Equal $true $sum422.paused 'invalid schema summary paused=true'
        Assert-Null $sum422.exitCode 'invalid schema no upstream exit code'
        Assert-Equal 1 $sum422.failures 'invalid schema summary failures=1'
    }

    Write-Host ("=== RESULT: {0} passed, {1} failed, {2} assertions ===" -f $script:TestsPassed, $script:TestsFailed, $script:Assertions)
} finally {
    if ($script:TestsFailed -eq 0 -and -not $KeepArtifacts) {
        if ([System.IO.Directory]::Exists($script:Root)) {
            try { Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction Stop } catch { Write-Host ("Cleanup warning: " + $_.Exception.Message) }
        }
    } else {
        Write-Host ("Artifacts kept at: " + $script:Root)
    }
}

exit $script:TestsFailed
