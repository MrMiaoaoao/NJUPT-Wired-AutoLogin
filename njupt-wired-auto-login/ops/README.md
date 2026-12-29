# NJUPT 有线自动登录 · ops 运维手册

本目录是“南邮台式机有线校园网自动重认证”的**非认证调度外壳**与运维脚本。上游认证程序保持原版、一行未改；本目录的代码只负责进程调度、固定文本分类、状态/日志和 Windows 计划任务配置。

> 安全提醒：真实学号/密码只由用户本人在本机 `njupt_autologin.conf` 中填写，**不要**写进本 README、Issue、聊天、任务定义或命令行。下文 `<学号>`、`***` 均为占位符。

## 1. 组件与边界

| 组件 | 作用 | 边界 |
|---|---|---|
| 上游 `njupt_autologin.py`（项目根目录，原版 MIT） | 真正的三态探测、登录、`--test` 在线复检 | 未修改；只由外壳以 `-X utf8 -u ... --once` / `--test` 调用；不使用 `--watch` 或上游自启动 bat |
| `ops/NjuptAutoLoginSupervisor.ps1` | 非认证调度外壳：冷却/暂停/状态、日志脱敏轮转、超时杀进程、分类上游输出 | 不读 `.conf`/凭据，不含网络客户端/socket/HTTP/URL/门户字段；唯一子进程是官方 Python 运行原版上游 CLI 和系统自带 `taskkill.exe`（仅超时清理） |
| `ops/Install-NjuptAutoLoginTask.ps1` | 校验 `-PythonExe`、写 `ops/runtime.json`、注册/更新计划任务 | 只配置，不启动任务、不执行 Python、不读 `.conf`/密码 |
| `ops/Uninstall-NjuptAutoLoginTask.ps1` | 注销同名计划任务（幂等） | 默认保留 runtime/日志/状态/`.conf`；不删上游文件 |
| `ops/Reset-NjuptAutoLoginPause.ps1` | 人工复位：只删 `ops/supervisor-state.json` 与 `ops/AUTO_LOGIN_PAUSED.txt` | 不删日志/runtime/`.conf`；不会自动修好暂停原因 |
| `ops/tests/` | 离线夹具（伪 `python.exe`），只操作 `%TEMP%` 隔离副本 | 不联网、不运行真实上游、不注册/查询任务、不读真实 `.conf` |

旧的 `njupt-net-keepalive` 手写实验、DPAPI 迁移、旧 `NJUPT-NetKeepAlive` 任务均已废弃，不属于本交付，不要恢复或混用。

## 2. 依赖与固定来源

- 系统：Windows 10/11（Windows Task Scheduler），**Windows PowerShell 5.1**（脚本文件 UTF-8 带 BOM，只使用 .NET Framework 4.x BCL）。安装/卸载脚本只用系统自带 `ScheduledTasks` 模块；不需要第三方 PowerShell 模块。
- Python：官方 python.org 的 **Windows 64-bit CPython 3.12.x**，每用户安装或安装到固定目录均可；必须由安装者通过 `-PythonExe` 指定**绝对路径**，例如：
  `%LOCALAPPDATA%\Programs\Python\Python312\python.exe`
- 上游按 Plan §4.3 只用 Python 标准库，不需要 pip 依赖；**不要**使用 DSH 运行时自带的 `.dsh\...\dependencies\python...`。安装脚本会拒绝 `.dsh` 路径。
- 来源固定值（Plan §3.1，GitHub API `commits/main`）：
  - 仓库：`1656140175/njupt-wired-auto-login`（MIT）
  - commit：`d260db1e98e6fb1946b54f44cb6e62f147c2be00`（2026-11-26）
  - zipball SHA-256：`565d269bfed832dabedfc94a9bb899bf1a114bf845f50ea5a9cb90ec7d4d9e55`
  - `njupt_autologin.py` SHA-256：`D6B41EF2C3B1256A389190FA7CB02615135F3C27AD5241070256888B2A8F39CD`
- 可在项目根目录只读核对：

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath .\njupt_autologin.py
```

## 3. 用户本人配置上游（不放到计划任务里）

由**用户本人**编辑项目根的 `njupt_autologin.conf`；任何自动化脚本都不代填密码、不读取该文件。若文件不存在，先从上游模板复制，再编辑：

```powershell
Copy-Item -LiteralPath .\njupt_autologin.conf.example -Destination .\njupt_autologin.conf -ErrorAction Stop
notepad .\njupt_autologin.conf
```

需要本地填写的关键项（`***` 表示由用户本人换成真实密码，不要保存到别处）：

```ini
user=<学号>
pass=***
suffix=@njxy
gateway=http://10.10.244.11:801/eportal/portal/login
prefix=,0,
mac=000000000000
attempts=1
interval=900
attempt_delay=6
quiet_start=00:00
quiet_end=06:00
```

- `user` 为不带运营商后缀的学号；`pass` 按上游模板说明原样填写，不要加引号、不要转义 `@ . # =` 等字符。
- 上述 `suffix=@njxy`、网关、`attempts=1` 等按 Plan §4.2 设置；`attempts=1` 避免上游内部重试与每分钟调度叠加成风暴（重试统一由外壳做有界退避）。
- `.conf` 是**本地明文**存储。若要做权限缓解（不防管理员/SYSTEM/同用户恶意程序），可由本人核对 ACL 后执行类似命令（项目根目录、当前用户终端）：

```powershell
icacls .\njupt_autologin.conf /inheritance:r /grant:r "$($env:USERDOMAIN)\$($env:USERNAME):(F)" "*S-1-5-18:(F)" "*S-1-5-32-544:(F)"
icacls .\njupt_autologin.conf
```

安装脚本不修改 `.conf` 的 ACL；上面的命令只针对该配置文件。执行前可先查看现有 `icacls` 输出，避免误删你需要的显式授权。

## 4. 注册/更新计划任务

前提：官方 Python 已安装、`njupt_autologin.conf` 已由本人填好、合格的上游原版文件在项目根。以下命令在**项目根目录**、以将来要运行任务的**当前用户**的 PowerShell 中执行（路径按实际调整）：

```powershell
$ops = Join-Path (Get-Location).Path 'ops'   # 先在项目根目录打开 PowerShell
$py  = "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe"   # 示例：替换为实际官方 python.exe 绝对路径
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$ops\Install-NjuptAutoLoginTask.ps1" -PythonExe $py
```

- **权限**：用与登录用户相同的账户执行；若当前令牌被策略拒绝（受限令牌下 `ScheduledTasks` 的构造/注册 cmdlet 可能直接报“拒绝访问”），请在该用户自己的普通或提升 PowerShell 中重试（不要改成另一个管理员账户，否则任务主体会变成别人）。计划任务注册成功不代表已登录过门户。
- 安装脚本会校验 `-PythonExe`：路径必须是绝对路径、文件名必须是 `python.exe`、文件必须存在、不能位于 `.dsh` 目录；不执行 Python。校验通过后以 **UTF-8 无 BOM** 原子写入 `ops\runtime.json`（只有 `pythonExe` 字段），再注册任务。
- **幂等**：同名任务 `NJUPT-Wired-AutoLogin` 会由 `-Force` 重注册/更新；不会重置 `supervisor-state.json`、日志或暂停标记；改 Python 路径时重跑并传新的 `-PythonExe` 即可。
- 安装脚本**不调用** `Start-ScheduledTask`、不运行上游、不读 `.conf`/密码。注册后由任务计划程序触发：当前用户下次登录触发一次（AtLogOn），另外从注册后约 1 分钟起每分钟触发（若用户已登录，系统随后就会按分钟调度）；这不是安装脚本启动的。
- 若任务注册失败，脚本会报错；此时 `runtime.json` 可能已更新，按错误修正权限/环境后重新运行安装脚本即可。

脚本实际配置：

- 任务名：`NJUPT-Wired-AutoLogin`
- 触发：当前用户 `AtLogOn`；以及从注册后约 1 分钟开始的**每 1 分钟无限期重复**（`Once` trigger + `RepetitionInterval=PT1M`，不设结束时长）
- 设置：`MultipleInstances=IgnoreNew`；`ExecutionTimeLimit=PT3M`；`AllowStartIfOnBatteries`；`DontStopIfGoingOnBatteries`；`StartWhenAvailable`
- 主体：当前用户，`LogonType=Interactive`，`RunLevel=Limited`（不提权）
- 动作：`%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe`，参数
  `-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "<...>\ops\NjuptAutoLoginSupervisor.ps1"`
- 工作目录：`<...>\ops`
- 任务定义/命令行不含密码或 `pythonExe`（Python 路径在 `ops\runtime.json` 中）。

可用以下只读命令核对（不要把任务 XML/日志上传到公开处）：

```powershell
Get-ScheduledTask -TaskName 'NJUPT-Wired-AutoLogin' | Format-List TaskName,State,Description
Get-ScheduledTaskInfo -TaskName 'NJUPT-Wired-AutoLogin' | Format-List LastRunTime,LastTaskResult,NextRunTime
Export-ScheduledTask -TaskName 'NJUPT-Wired-AutoLogin'
```

`LastTaskResult=0` 只表示外壳进程正常结束，**不代表登录成功**（上游 `--once` 失败也可能退出 0）；必须看 `supervisor.log` 的摘要、状态和门户实际 `online_time`/外网结果。

## 5. 查看日志、状态与告警

所有运行文件都在 `ops\`：

| 文件 | 说明 |
|---|---|
| `ops\runtime.json` | 安装脚本写入的 Python 绝对路径（UTF-8 无 BOM，无账号/密码） |
| `ops\supervisor.log` | 运行日志：诊断行加上每轮一行 JSON 摘要（`"kind":"summary"`）；UTF-8 无 BOM |
| `ops\supervisor.log.1`、`.log.2` | 轮转备份；当前文件超过 2 MB 时轮转，最多保留当前 + 两份旧日志 |
| `ops\supervisor-state.json` | 外壳自己的状态：`failures`（0–3）、`paused`、`pauseReason`、`pausedAt`、`nextEligibleAt`、`lastFailureAt`、`lastSuccessAt`、`lastCompletedAt`、`lastDecision`、`inflight`（均为 UTC 时间或 null） |
| `ops\AUTO_LOGIN_PAUSED.txt` | **告警 marker**：出现即表示自动调度已暂停，不再启动上游；内含原因代码、时间、人工恢复提示 |
| `ops\temp\` | 临时目录（正常情况下没有残留文件） |

常用查看命令（项目根目录）：

```powershell
Get-Content -LiteralPath .\ops\supervisor.log -Tail 30 -Encoding UTF8
Get-Content -LiteralPath .\ops\supervisor-state.json -Raw -Encoding UTF8 | ConvertFrom-Json | Format-List
if (Test-Path -LiteralPath .\ops\AUTO_LOGIN_PAUSED.txt) { Get-Content -LiteralPath .\ops\AUTO_LOGIN_PAUSED.txt -Encoding UTF8 }
```

摘要 `decision` 的要点：

- 成功：`online`（探测明确在线）或 `login_verified`（上游报登录成功/终端 IP 已在线后，原版 `--test` 退出 0 且两路输出 UTF-8 可解码）。成功清零 `failures`/`nextEligibleAt`。
- 不计数也不清零：`offline`（明确的链路断/离线，例如静默时段且链路断）。
- 普通失败计一次并冷却：`login_failed`、`once_nonzero`、`once_timeout`、`once_decode_failed`、`once_launch_failed`、`unknown_output`、`verify_nonzero`、`verify_timeout`、`verify_decode_failed`、`verify_launch_failed`、`runtime_missing`/`runtime_invalid`、`upstream_missing`、`inflight_unclosed` 等。
- 冷却/暂停的轮次：`cooldown`、`paused`、`state_corrupt`（快速退出，不启动上游）。

失败策略：连续第 1 次失败 → 冷却 5 分钟；第 2 次 → 30 分钟；第 3 次 → `paused=true`（`failure_limit`）并写 marker。上游明确的账号/密码/运营商类错误 → **立即** `paused`（`credential_error`）；状态文件损坏/不可解析 → fail-closed 立即 `paused`（`state_corrupt`），都绝不静默当作首次运行。倒计时在 UTC 的 `nextEligibleAt`，到点后计划任务才可能再次调用上游。每次启动前先持久化 `inflight`，若上次未闭合（被强杀/中断）下次按一次失败计数。`--once` 默认超时 75 秒、`--test` 默认 30 秒；超时用 `taskkill /PID <pid> /T /F` 杀进程树，并有 `.NET Kill` 兜底直接子进程。

日志与隐私：

- 诊断会遮罩 `尝试登录 <账号>` 为 `尝试登录 ***`；URL 和残余查询串会被隐去，不写原始无效字节（无效 UTF-8 只记诊断文本，原始字节丢弃）。
- 日志仍可能含诊断信息，**不要公开上传** `supervisor.log*`、`supervisor-state.json` 或整个 `ops` 目录；不要把密码写入任何日志/工单。
- 当前计划任务在**用户登录后**才能以 Interactive 主体运行；注销/睡眠/未登录期间不保证执行。

## 6. 告警后人工复位（先修原因，再复位）

看到 `ops\AUTO_LOGIN_PAUSED.txt` 或 `paused=true` 时：

1. 读 marker 与日志/状态，查清原因：
   - `credential_error`：由用户本人核对 `.conf` 的学号/密码/运营商后缀（不要把密码发到聊天/工单）。
   - `failure_limit`：查 `supervisor.log` 最后几轮 `decision`（网络、上游配置、超时、Python 路径、门户状态等）。
   - `state_corrupt`：检查状态文件为何损坏（磁盘/ACL/并发编辑等），必要时保留副本供诊断。
2. 由用户本人修好原因。复位脚本**不是修复工具**；原因还在时下一次会再次失败/暂停。
3. 最好等当前没有正在运行的一轮（任务 `State=Running` 时最多等约 3 分钟），再执行复位：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\ops\Reset-NjuptAutoLoginPause.ps1
# 也可先 -WhatIf 预览：... -File .\ops\Reset-NjuptAutoLoginPause.ps1 -WhatIf
```

脚本只删除 `ops\supervisor-state.json` 和 `ops\AUTO_LOGIN_PAUSED.txt`（不存在则跳过）。也可手动删除这两项（**只删 ops 下这两个状态文件**，不要删错目录）：

```powershell
Remove-Item -LiteralPath .\ops\supervisor-state.json -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath .\ops\AUTO_LOGIN_PAUSED.txt -Force -ErrorAction SilentlyContinue
```

复位后下一次计划任务触发（登录状态下约每分钟）会以“首次运行”重新尝试并写新状态；日志保留。若仍持续失败会重新进入 5 分钟/30 分钟/暂停。需要立即人工上网时，直接用浏览器打开 `p.njupt.edu.cn` 按门户提示登录；本工具不修改网络配置。

## 7. 卸载 / 回滚

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\ops\Uninstall-NjuptAutoLoginTask.ps1
# 如同时要删除 Python 路径配置：加 -RemoveRuntimeConfig
```

- 只注销任务 `NJUPT-Wired-AutoLogin`（不存在也返回成功），保留 `runtime.json`、日志、state、marker、`.conf` 与上游文件；不杀正在跑的一轮（可能自然结束，最长约 3 分钟），但不再产生新触发。
- 不修改网络、hosts、PATH、网卡、注册表网络设置；不恢复/启用旧实验任务或上游自启动 bat。
- 完整回滚：先注销任务；如不再需要日志可删除 `ops\supervisor.log*`、`ops\supervisor-state.json`、`ops\AUTO_LOGIN_PAUSED.txt`、`ops\temp\`、`ops\runtime.json`；如需彻底移除交付，删除整个项目目录（其中 `.conf` 含明文密码，删除前确认不再需要）。之后用浏览器手动登录门户 `p.njupt.edu.cn` 即可恢复正常人工使用。
- 如果 PowerShell 模块不可用，可用系统自带 `schtasks.exe /Delete /TN "NJUPT-Wired-AutoLogin" /F` 作为手动注销后备；仍应检查 `schtasks /Query /TN "NJUPT-Wired-AutoLogin"` 确认。

## 8. 安全边界与已知降级（必须知情）

- **密码明文**：上游设计是本地明文保存在 `njupt_autologin.conf`；本交付没有 DPAPI/加密迁移。ACL 只缓解，不防管理员/SYSTEM/同一用户下的恶意程序。
- **内网 HTTP 明文传输**：上游 `login()` 按协议把密码放进内网 `http://10.10.244.11:801/...` 的查询串，密码必然进入 Python 进程内存和该请求；这是上游已知设计，本交付不改上游协议，也不能声称“内存/请求中不含密码”。
- 我们只承诺：计划任务命令行/XML、`ops` 日志、`ops` 状态、脚本与文档/交付物不含密码；日志对账号/URL/查询串做遮罩，并限制为当前用户/SYSTEM/Administrators 可读写（外壳能设置 ACL 时；受限令牌下设置失败会记入日志，另行人工 `icacls` 检查）。`njupt_autologin.conf` 的 ACL 需由用户本人按 §3 处理。
- 上游仓库很新、星数少；其自带 selftest 未覆盖 Windows。离线夹具只证明外壳的文本分类、成败判定、冷却/暂停、UTF-8/超时/日志等行为，**不等于真实门户登录/长稳验收**。上线前必须按 Plan §6 由独立 QA 完成真实硬闸门（T2a 原版可用性、T2b 整交付端到端、T3、T4、T5、T6 等）及记录 T7 的未实测风险；本 README 不代替 QA 记录。
- 日志轮转按大小（2 MB，保留当前 + `.1` + `.2`），**没有按天自动删除**；需要清理时先停用/注销任务并确认没有轮次运行，再人工处理。`ops\temp\` 每轮正常留空，残留的过期 `supervisor-*.tmp` 在下一轮启动时清理（超过约 10 分钟的）。
- 时间以 UTC 记录在状态/日志摘要中，查看时注意本机时区换算；冷却由本机时钟判断，时钟大幅漂移会影响退避/触发观感。

## 9. 离线夹具自测（仅隔离环境）

```powershell
C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\ops\tests\Run-SupervisorTests.ps1
```

夹具只操作 `%TEMP%\njupt-supervisor-tests-*`，用 `FakePython.cs` 编译的伪 `python.exe` 模拟输出/退出码/休眠/孙进程，不联网、不读真实 `.conf`、不注册/查询任务。收尾时本机结果为 **17 passed, 0 failed**（497 assertions）。

已知验证限制：在当前受限 DSH 沙箱令牌下，夹具的超时用例可能提示 `[INFO] taskkill was not permitted by this sandbox token ... tree-kill assertion skipped`；这是沙箱权限限制，不是测试失败。外壳此时会记录 `KillError` 并用 `.NET Kill` 终止直接子进程兜底。`taskkill /T /F` 的真实整棵进程树杀灭（包括 ping 孙进程）仍应在目标非受限用户/管理员环境按 Plan 的 T6/超时场景实测确认；本 README 不把沙箱内的跳过当作树杀已验证。
