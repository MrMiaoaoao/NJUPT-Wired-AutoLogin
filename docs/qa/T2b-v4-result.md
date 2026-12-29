# T2b 整交付端到端硬闸门结果：**PASS**

- 时间：2026-12-29 21:00:20 – 21:01:18
- 计划任务：`NJUPT-Wired-AutoLogin`（通过 `ops/Install-NjuptAutoLoginTask.ps1` 注册，Interactive/Limited，AtLogOn + 每分钟重复，IgnoreNew，PT3M，调用 `ops/NjuptAutoLoginSupervisor.ps1`）
- 运行态环境：**FlClash TUN 开启**（默认到 `10.10.244.11:801` 的源 IP 为 `28.0.0.1`）
- 注销前会话：`online_time = 2026-12-29 20:59:14`，独立外网 `HTTP 204`
- 门户注销（21:00:20）：`HTTP 200`，`Logout succeed.`；复查 `online_list` 返回 `result=0, total=0`，独立外网中断（`RemoteDisconnected`）
- 无人值守自动恢复（**未手动运行任何脚本**，由 Windows Task Scheduler 在 `21:00:59` 自动触发 supervisor）：
  - 总恢复耗时（从注销到门户恢复新会话 + `--test` 复检完成）：**55.36 秒**（其中 supervisor 实际执行 16.88 秒）
  - `ops/supervisor.log` 捕获真实诊断与摘要（账号已自动遮为 `***`，URL 已自动遮为 `[URL已隐去]`）：
    - `[21:01:15] 探测: 链路通·未认证 (网关 10.10.244.11 可达但外网不通（未认证）)`
    - `[21:01:15] 尝试登录 ***`
    - `[21:01:15] 登录: 登录成功（新版 ePortal）`
    - `phase=test`: `在线: [URL已隐去] -> 404`（exit 0）
    - `summary`: `decision="login_verified"`, `exitCode=0`, `testExitCode=0`, `failures=0`, `paused=false`, `nextEligibleAt=null`
  - 恢复后门户 `online_list`：`result=1, total=1`，**新 `online_time = 2026-12-29 21:01:12`**，`online_ip = 10.130.229.8`，`online_mac = 345a60cc90e2`
  - 独立外网 `http://connect.rom.miui.com/generate_204` 返回 **`HTTP 204`**
- 证据文件：[T2b-v4-evidence.json](T2b-v4-evidence.json)
- **结论：`T2b_PASS = true`**，整交付端到端自动重认证在 FlClash TUN 开启的真实环境下验收通过。
