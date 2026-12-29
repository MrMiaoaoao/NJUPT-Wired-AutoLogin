# T2a 补丁可用性硬闸门结果：**PASS**

- 时间：2026-12-29 20:58:53
- 测试对象：`1656140175/njupt-wired-auto-login` + v4.1 最小补丁（`njupt_autologin.py` SHA-256 `ea95ed82...71fa37`，官方 CPython 3.12.10），不经 supervisor 外壳单次 `--once`
- 运行态环境：**FlClash TUN 开启**（默认到 `10.10.244.11:801` 的源 IP 为 `28.0.0.1`）
- 旧会话：`online_time = 2026-12-29 19:45:54`，`result=1`，独立外网 `HTTP 204`
- 门户注销：`HTTP 200`，`Logout succeed.`（0.031s）
- 注销后核验：`online_list` 返回 `result=0, total=0`；独立外网 `connect.rom.miui.com/generate_204` 超时（确认真实离线）
- 补丁版 `--once`（退出码 `0`，总耗时 `15.42s`，其中探测约 15s、登录 <1s）：
  - `[20:59:16] 探测: 链路通·未认证 (网关 10.10.244.11 可达但外网不通（未认证）)`
  - `[20:59:16] 尝试登录 1225******@njxy`
  - `[20:59:17] 登录: 登录成功（新版 ePortal）`
- 登录后核验：
  - `online_list` 返回 `result=1, total=1`，**新 `online_time = 2026-12-29 20:59:14`**，`online_ip = 10.130.229.8`，`online_mac = 345a60cc90e2`，`time_long = 2`
  - 独立外网 `http://connect.rom.miui.com/generate_204` 返回 **`HTTP 204`**
  - `--test` 复检返回 `在线`、退出码 `0`
- 证据文件：[T2a-v4-evidence.json](T2a-v4-evidence.json)
- **结论：`T2a_PASS = true`**，在 FlClash TUN 开启的真实日常环境下一次通过硬闸门；允许进入计划任务注册与 T2b 整交付端到端验收。
