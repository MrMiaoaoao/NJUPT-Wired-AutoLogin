# 独立静态/离线 QA 报告摘要（2026-12-29）

**结论：STATIC_QA_PASS（仅静态/离线）。未发现 P0/P1；存在 4 个 P2 非阻断项。**

- 独立 QA 未参与开发；未联网、未改网络、未注册/启动任务、未运行真实上游 `--once/--test`、未读取真实密码；仅写 `%TEMP%`。
- **T0 来源**：provenance zip SHA-256 `565d269b...d4d9e55` 与 pin 一致；`njupt_autologin.py` SHA-256 `d6b41ef2...8a8f39cd` 与 pin 一致；对 provenance zip 逐文件对比：48 个上游文件全部 SHA-256 相同，0 差异；MIT LICENSE 在。
- **反手搓边界**：逐行审阅 supervisor/install/uninstall/reset/README；生产脚本无 Invoke-WebRequest/RestMethod、System.Net、WebClient/HttpClient、socket、端口探测、URL 构造、门户字段或密码读写；只调度官方 Python 运行上游原版 `--once/--test`，唯一其它子进程为超时后的系统 `taskkill.exe /PID ... /T /F`。
- **任务配置静态核对**：内存构造结果为 AtLogOn + 每分钟重复、IgnoreNew、ExecutionTimeLimit=PT3M、AllowStartIfOnBatteries、DontStopIfGoingOnBatteries、StartWhenAvailable、Interactive/Limited、指向系统 PowerShell 5.1 + supervisor。与 Plan §4.4 一致（未实际注册）。
- **T6 离线夹具**：独立运行 Windows PowerShell 5.1 官方夹具：`17 passed, 0 failed, 497 assertions`（18.3s），本次 taskkill 树杀断言实际执行并通过。覆盖中文字符串分类、日志遮罩/轮转、UTF-8 无 BOM、runtime 缺失、登录失败/非零退出/unknown、5+30 冷却、第三次 paused、凭据类即时 paused、登录成功必须 `--test` rc=0、`--test` 非零/超时、`--once` 超时树杀、无效 UTF-8 stdout/stderr、离线不计数不清零、inflight 未闭合、state 损坏 fail-closed。
- **QA 补充夹具（临时目录，已清理）**：另写补充覆盖 `once_launch_failed`、`verify_launch_failed`、`verify_decode_failed`、`runtime_invalid`、`upstream_missing`，4 场景 32 断言 + 单独 verify_launch_failed 均 PASS。
- **安全/残留**：真实 `.conf` 的 `pass` 为空；完整真实学号只命中 `njupt_autologin.conf` 本身（预期配置，未输出）；Plan/ops/README/脚本/测试/runtime.json 无完整学号、无密码材料。`ops` 尚无 supervisor.log/state/marker/temp（任务从未运行，故真实日志防泄漏仅静态+夹具验证）。ACL 实测：`.conf` 与 `ops` 均为继承保护，仅当前用户/SYSTEM/Administrators 显式权限。旧手写目录/DPAPI/旧 conf 全无；旧任务/进程无；`NJUPT-Wired-AutoLogin` 未注册（QA 查 202 个任务无 njupt/autologin/keepalive命中；schtasks /Query 也无命中）。工作区原目录已清空。runtime.json 合法且仅 pythonExe，官方 Python 3.12.10 Authenticode Valid、Python Software Foundation，无 `.dsh` 路径。
- **未验收（不得写成通过）**：T1 真实 --test（当前 pass 为空，上游会在账号/密码检查提前退出1）、T2a 原版真实离线重登、T2b supervisor 整交付端到端、T3 在线幂等、T4 真任务注册/触发、T5 真实日志运行观察、T7a 真实重启登录、T7b 睡眠跨触发、T7c 自然 48h；以及真实 Install/Uninstall/Reset 执行效果。用户已明确要求先不启动、不要断网，待其归来后按 T2a→T2b→... 执行。

## P2 非阻断项（QA 建议，未在用户回来前继续改产品代码）
1. 官方 17 项夹具未纳入 QA 的补充场景（启动失败/部分 decode/runtime/upstream 分支）；产品分支已由 QA 临时补充夹具验证 PASS。建议后续把补充场景并入交付夹具并修正 README 用语。
2. 交付目录曾有 `__pycache__/njupt_autologin.cpython-312.pyc`，已在本报告生成时删除；`SOURCE.md` 的“只改/新增 ops”措辞可后续修正。
3. Plan 状态已由“待复审批准”更新为“独立审核 APPROVE；静态 QA PASS”。
4. 极端超时静态上界约 124s（含 taskkill/回退 kill/两路流等待），仍在 ExecutionTimeLimit=180s 内；Plan 的 105s/≤120s 略乐观，后续文档如实记载。
