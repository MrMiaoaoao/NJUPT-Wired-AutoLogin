# 独立最终端到端 QA 报告 — Plan v4.1（2026-12-29）

- **最终 QA 结论：`V4_E2E_QA_PASS`**（0 个 P0，0 个 P1；已覆盖并独立验证 T0 / T0b / T1 / T2a / T2b / T3 / T4 / T5 / T6；T7a / T7b / T7c 明确列为交付后现场观察/未执行项）
- **独立性声明**：本 QA 未参与 Plan v4.1、补丁开发、任务安装或 T2a/T2b 断网操作；全部端到端证据、门户实时状态、计划任务 XML、日志、ACL 及安全扫描均由 QA 独立核验。
- **安全边界遵守**：全程未读取/未打印 `njupt_autologin.conf` 中的 `pass=`；未执行注销或断网；全程设置 `PYTHONDONTWRITEBYTECODE=1`，仓库内零 `__pycache__`。

---

## 1. 全量验收矩阵（T0 – T7）

| 闸门 | 验收内容 | 状态 | 独立核验证据摘要 |
|---|---|---|---|
| **T0** | 来源固定、SHA-256、Unified Diff、AST 改动边界、47 其余上游文件、MIT 许可 | **PASS** | 见 [`QA-V4-STATIC-REPORT.md`](QA-V4-STATIC-REPORT.md)：4 组核心文件 SHA-256 与 `SHA256SUMS.txt`/`SOURCE.md` 100% 匹配；补丁 diff 逐字节一致；AST 仅改 stdlib 导入 + `login()` 及紧邻私有 helper；47/47 其余上游文件零差异；1656 与 Upari 双 MIT 许可与归属完整 |
| **T0b** | 补丁离线单测 + Supervisor 离线夹具 | **PASS** | 官方 Python 3.12.10 运行 `ops/tests/test_login_patch.py`：**26/26 OK**（exit 0）；Windows PowerShell 5.1 运行 `ops/tests/Run-SupervisorTests.ps1`：**17 passed, 0 failed, 497 assertions**（exit 0） |
| **T1** | 在线只读探测 + 辅助函数实机冒烟 | **PASS** | `njupt_autologin.py --test` 输出 `在线: http://www.baidu.com/generate_204 -> 404`（exit 0）；FlClash TUN 活跃（`_local_ip=28.0.0.1`）下 `_resolve_campus_ip` 绕过 TUN 选定 `10.130.229.8`，`_load_portal_config` 实机成功解析 `program_index`/`page_index`/`rcn=""` |
| **T2a** | 补丁版 `--once` 真实离线重登硬闸门 | **PASS** | 审阅 [`T2a-v4-evidence.json`](qa/T2a-v4-evidence.json) 与 [`T2a-v4-result.md`](qa/T2a-v4-result.md)：FlClash TUN 开启（`28.0.0.1`）；旧会话 `19:45:54` → 注销 `Logout succeed.`（`online_list` `result=0, total=0`，外网超时）→ 补丁版 `--once` exit 0（15.42s）识别 `链路通·未认证` 并输出 `登录成功（新版 ePortal）` → 新会话 `online_time=2026-12-29 20:59:14`，`online_ip=10.130.229.8`，`online_mac=345a60cc90e2`，独立外网 `HTTP 204`，`--test` exit 0 |
| **T2b** | 计划任务 + Supervisor 整交付无人值守自动恢复 | **PASS** | 审阅 [`T2b-v4-evidence.json`](qa/T2b-v4-evidence.json) 与 [`T2b-v4-result.md`](qa/T2b-v4-result.md) 并交叉比对 `ops/supervisor.log` L1–L5：FlClash TUN 开启；旧会话 `20:59:14` → `21:00:20` 注销（`total=0`，外网 `RemoteDisconnected`）→ 未手动运行脚本，Task Scheduler 自动触发 supervisor，55.36s 完成恢复（执行耗时 16.875s）→ `supervisor.log` 记录 `尝试登录 ***`、`登录成功（新版 ePortal）`、`phase=test` `在线`、`decision="login_verified"`（`exitCode=0, testExitCode=0, failures=0, paused=false`）→ 门户新 `online_time=2026-12-29 21:01:12`，独立外网 `HTTP 204` |
| **T3** | 在线幂等（不乱登录、不改 `online_time`） | **PASS** | 独立绑定 `10.130.229.8` 查询门户 `online_list`：`result=1, total=1`，`online_time` 始终保持 **`2026-12-29 21:01:12`**（`time_long` 连续增长至 `1650s`→`1677s`），独立外网 `HTTP 204`；`ops/supervisor.log` 在 T2b `login_verified` 后累计 **29 次连续 `"decision":"online"`**（28 次每分钟计划触发 `21:02`–`21:29` + 1 次 T4 手动触发 `21:29:08`），期间 **0 次** `尝试登录`；`ops/supervisor-state.json` 保持 `failures=0, paused=false, inflight=null, lastDecision="online"` |
| **T4** | 计划任务属性/XML 与在线手动触发 | **PASS** | 独立执行 `Get-ScheduledTask` / `Get-ScheduledTaskInfo` / `Export-ScheduledTask` 核实全部配置项（详见 §2）；在线执行 `Start-ScheduledTask -TaskName 'NJUPT-Wired-AutoLogin'` 后 6s 复查：`supervisor.log` 新增 1 轮 `"decision":"online"`（`durationMs=1516, exitCode=0`），`LastTaskResult=0`，`NumberOfMissedRuns=0`，门户 `online_time` 仍为 `2026-12-29 21:01:12` |
| **T5** | 安全、脱敏、ACL 与环境清洁度 | **PASS** | 导出 XML、`supervisor.log`、`supervisor-state.json`、`T2a/T2b` 证据与文档、Plan、Mapping、Patch 全面正则扫描：**0 命中**真实学号（`1225\d{6}`）、11 位手机号、`user_password=`、`pass=` 赋值或未脱敏登录 URL；4 处关键路径 NTFS ACL 均继承保护且仅含 `SYSTEM`/`Administrators`/当前用户；零 `__pycache__`/`.pyc`；仅存在唯一的 `NJUPT-Wired-AutoLogin` 任务，无旧 `KeepAlive` 残留 |
| **T6** | 失败冷却、暂停、状态损坏与超时树杀策略 | **PASS（离线夹具）** | 已由 `ops/tests/Run-SupervisorTests.ps1`（17 项 / 497 断言，含真实 `taskkill /T /F` 树杀、5/30min 冷却、第 3 次暂停、凭据错误即时暂停、inflight 未闭合、损坏 state fail-closed）全部验证通过 |
| **T7a** | 真实系统重启后 `AtLogOn` 自动运行 | **未执行（交付后）** | 本次未重启宿主机；XML 已核实 `<LogonTrigger>` 启用，需下次真实重启登录后抽查 `supervisor.log` |
| **T7b** | 睡眠/休眠唤醒跨触发恢复 | **未执行（交付后）** | XML 已核实 `StartWhenAvailable=true`、`DisallowStartIfOnBatteries=false`、`StopIfGoingOnBatteries=false`，需真实休眠唤醒后观察 |
| **T7c** | 48 小时自然会话到期自动重认证 | **未执行（上线后现场观察）** | 已通过 T2b 模拟离线自动恢复验证整链路，真实 ~48h 自然到期需上线运行 48h 后查看 `supervisor.log` 中的 `login_verified` 记录确认 |

---

## 2. T4 计划任务核验明细（`NJUPT-Wired-AutoLogin`）

- **任务列表**：`Get-ScheduledTask -TaskName "*NJUPT*"` 仅返回 1 项 `\NJUPT-Wired-AutoLogin`（`State=Ready`）；`*KeepAlive*` 返回 0 项。
- **Principal**：`LogonType=Interactive`（XML `<LogonType>InteractiveToken</LogonType>`）、`RunLevel=Limited`（XML 省略 `<RunLevel>` 默认 `LeastPrivilege`）。
- **Triggers**：
  1. `MSFT_TaskLogonTrigger`：`Enabled=True`，`UserId=<CURRENT_USER>`；
  2. `MSFT_TaskTimeTrigger`：`Enabled=True`，`StartBoundary=2026-12-29T21:00:59+08:00`，`Repetition.Interval=PT1M`（无 `Duration`，无限期每分钟重复）。
- **Settings**：`MultipleInstancesPolicy=IgnoreNew`、`ExecutionTimeLimit=PT3M`、`DisallowStartIfOnBatteries=false`、`StopIfGoingOnBatteries=false`、`StartWhenAvailable=true`。
- **Action**：
  - `Command`: `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`
  - `Arguments`: `-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "D:\workspace\NJUPT-Wired-AutoLogin\njupt-wired-auto-login\ops\NjuptAutoLoginSupervisor.ps1"`
  - `WorkingDirectory`: `D:\workspace\NJUPT-Wired-AutoLogin\njupt-wired-auto-login\ops`
- **在线手动触发验证**：`2026-12-29 21:29:06` 执行 `Start-ScheduledTask` → `21:29:08` `supervisor.log` 追加 `探测: 在线 ([URL已隐去] -> 404)` 与 `"decision":"online"`（`durationMs=1516, exitCode=0`）；`LastTaskResult=0`；门户 `online_time` 保持 `2026-12-29 21:01:12` 不变。

---

## 3. T5 安全、脱敏与 NTFS ACL 核验明细

- **敏感信息扫描（10 个目标，全部 0 命中）**：
  - `Export-ScheduledTask` XML、`ops/supervisor.log`、`ops/supervisor-state.json`、`docs/PLAN-njupt-autologin-v4.md`、`docs/V4-PATCH-MAPPING.md`、`docs/qa/T2a-v4-evidence.json`、`docs/qa/T2a-v4-result.md`、`docs/qa/T2b-v4-evidence.json`、`docs/qa/T2b-v4-result.md`、`provenance/0001-upari-login-plain-full-and-tun-bind.patch`。
  - 扫描规则：`1225\d{6}`（完整学号）、`(?<!\d)1[3-9]\d{9}(?!\d)`（11 位手机号）、`user_password=`、`pass=<值>`、`eportal/portal/login?`（未脱敏登录 URL）。
- **NTFS ACL（`Get-Acl` 全部 `AreAccessRulesProtected=True`，零继承，仅限 3 个主体）**：
  - `njupt-wired-auto-login/njupt_autologin.conf`：`SYSTEM (F)`、`Administrators (F)`、`<CURRENT_USER> (R,W,Sync)`
  - `njupt-wired-auto-login/ops`、`ops/supervisor.log`、`ops/supervisor-state.json`：`SYSTEM (F)`、`Administrators (F)`、`<CURRENT_USER> (F)`
- **环境清洁度**：`njupt-wired-auto-login\` 下 **0 个 `__pycache__` 目录、0 个 `.pyc` 文件**。

---

## 4. 残余非阻断项与交付后观察风险

- **非阻断 P2 观察项**（均不影响功能与安全）：
  1. 任务 XML `<Description>` 仍沿用 v3 文案 `original njupt_autologin.py`（因 v4.1 保持 `Install-NjuptAutoLoginTask.ps1` 未修改）。
  2. 静态 QA 报告已记录的 2 项细微 P2（`GetIpAddrTable` 第 3 参数 `c_bool` vs `c_int`；`ops/SOURCE.md` L32 历史回车符拼写）。
- **交付后待现场观察项（未执行）**：
  - **T7a（真实重启）**：下次开机登录后检查 `ops/supervisor.log` 确认 `AtLogOn` 触发正常；
  - **T7b（睡眠/休眠唤醒）**：唤醒后确认 `StartWhenAvailable` 与每分钟触发恢复正常；
  - **T7c（自然 48h 到期）**：约 48 小时后检查 `ops/supervisor.log` 是否出现新的 `decision="login_verified"` 且无人工介入即恢复外网。
