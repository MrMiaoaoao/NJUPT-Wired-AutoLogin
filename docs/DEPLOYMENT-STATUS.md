# 部署状态（2026-12-29，v4.1 端到端验收完成）

**当前状态：`V4_E2E_QA_PASS`（受控注销端到端验收全部通过）；计划任务 `NJUPT-Wired-AutoLogin` 已注册并正常运行；网络在线。**

## 1. 验收汇总（严格角色分离：Lead / 独立 Plan Reviewer / 独立 Patch Developer / 独立 QA）
- **Plan v4.1 独立审核**：`APPROVE`（0 个 P0 阻断；所有 P1/P2 护栏已落地）。
- **T0 来源/最小补丁边界**：`PASS` — 基线 `1656140175/njupt-wired-auto-login`（MIT，commit `d260db1e...`）仅打 `login()` 最小补丁（Upari MIT `login_plain_full` 字段映射 + FlClash TUN 源 IP `source_address` 绑定 + `loadConfig` 严格 fail-closed）；其余 47/47 上游文件哈希不变；原版备份、unified diff、SHA-256 与两份 MIT 许可完整留档 `provenance/` 与 `ops/SOURCE.md`。
- **T0b 离线测试套件**：`PASS` — 补丁专用单测 `ops/tests/test_login_patch.py` **26/26 PASS**；supervisor 夹具 `ops/tests/Run-SupervisorTests.ps1` **17/17 PASS（497 assertions）**。
- **T1 在线探测**：`PASS`（`--test` 返回在线，exit 0）。
- **T2a 补丁 `--once` 硬闸门**：`PASS`（FlClash TUN 开启态；注销后 15.42s 自动登录成功，新 `online_time = 2026-12-29 20:59:14`，独立外网 `HTTP 204`）。详见 `docs/qa/T2a-v4-result.md`。
- **T2b 计划任务整交付硬闸门**：`PASS`（FlClash TUN 开启态；注销后无人工干预，Windows 计划任务自动触发 supervisor，55.36s 完成离线识别→登录→`--test` 复检，新 `online_time = 2026-12-29 21:01:12`，独立外网 `HTTP 204`，`failures=0`）。详见 `docs/qa/T2b-v4-result.md`。
- **T3 在线幂等**：`PASS` — 连续 29 次调度运行均为 `decision="online"`，0 次多余登录，`online_time` 始终保持 `2026-12-29 21:01:12` 不变。
- **T4 计划任务**：`PASS` — `NJUPT-Wired-AutoLogin`（AtLogOn + 每分钟、Interactive/Limited、`IgnoreNew`、`PT3M`、`StartWhenAvailable`、无密码/学号），手动触发验证通过。
- **T5 安全/日志/ACL**：`PASS` — 任务 XML、日志、状态、Plan、补丁、证据文件零密码/零完整学号/零手机号/零原始登录 URL；`.conf`、`ops`、`supervisor.log`、`supervisor-state.json` 均启用继承保护且仅当前用户/SYSTEM/Administrators 可访问；无残留 `__pycache__` 或旧任务。
- **完整终验报告**：`docs/QA-V4-E2E-REPORT.md`。

## 2. 上线后待观察项（未实测，需知情）
- **T7a**：真实重启电脑登录 Windows 后 `AtLogOn` 自动运行（你重启进 BIOS 查 Wi-Fi 后可顺手看一眼 `ops\supervisor.log` 即可顺带验证）。
- **T7b**：电脑睡眠/休眠跨过分钟周期后唤醒自动恢复调度。
- **T7c**：自然 48 小时有线会话到期后的无人值守恢复（上线后现场观察；在此之前严谨表述为“受控注销端到端测试通过”）。

## 3. 常用维护与回滚
- 查看日志/状态：
  - `Get-Content -LiteralPath "D:\workspace\NJUPT-Wired-AutoLogin\njupt-wired-auto-login\ops\supervisor.log" -Tail 20 -Encoding UTF8`
  - `Get-Content -LiteralPath "D:\workspace\NJUPT-Wired-AutoLogin\njupt-wired-auto-login\ops\supervisor-state.json" -Raw -Encoding UTF8`
- 告警暂停后人工复位：`ops\Reset-NjuptAutoLoginPause.ps1`
- 停用/卸载任务：`ops\Uninstall-NjuptAutoLoginTask.ps1`
- 还原上游原版：用 `provenance\njupt_autologin.py.orig` 覆盖 `njupt-wired-auto-login\njupt_autologin.py`

## 4. 后续收尾核验与归档更新（2026-12-29 23:48）
- **T7a 真实重启开机自启**：**PASS**（`22:28:08` 重启后由 `AtLogOn` 自动触发并续跑每分钟巡检；`22:59:45` 关机冷启验证 `inflight_unclosed` 断电保护与 5 分钟冷却后恢复）。
- **Windows 11 无弹窗静默启动**：新增 `ops/launch_supervisor_hidden.pyw`（`pythonw.exe -B` + `CREATE_NO_WINDOW`），更新 `ops/Install-NjuptAutoLoginTask.ps1` 重注册；实机稳定运行 30+ 分钟零终端闪窗、`NumberOfMissedRuns=0`、`LastTaskResult=0`，并于 `23:17–23:23` 自动完成一次真实退避重登恢复（`verify_nonzero` → 5 分钟冷却 → `login_verified` → 连续 `online`）。
- **离线复跑与仓库归档脱敏**：重跑 `test_login_patch.py`（26/26 PASS）与 `Run-SupervisorTests.ps1`（17/17 PASS，497 assertions）；已建立根 `.gitignore`（排除 `.conf`、运行日志/状态、`runtime.json` 及大体积安装包）与根 `README.md`，并清除文档中本机用户名/主机名路径，准备就绪可上传 GitHub。
