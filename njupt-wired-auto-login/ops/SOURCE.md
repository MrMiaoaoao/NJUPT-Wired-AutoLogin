# ops 来源与收尾记录

## 上游固定来源（v3 基线，v4.1 仅对 `njupt_autologin.py` 施加最小补丁）

- 仓库：`1656140175/njupt-wired-auto-login`（MIT）
- commit：`d260db1e98e6fb1946b54f44cb6e62f147c2be00`（2026-11-26T13:40:32Z）
- zipball SHA-256：`565d269bfed832dabedfc94a9bb899bf1a114bf845f50ea5a9cb90ec7d4d9e55`
- `njupt_autologin.py` SHA-256：`D6B41EF2C3B1256A389190FA7CB02615135F3C27AD5241070256888B2A8F39CD`
- 收尾时本机只读复算 `Get-FileHash -Algorithm SHA256 njupt_autologin.py`，结果与上述 pin 一致。
- 未修改上游 `njupt_autologin.py`、`njupt_autologin.conf`、`njupt_autologin.conf.example`、README/LICENSE 等任何文件；本次只改/新增 `ops\` 内文件。

## 本次 ops 文件

- `NjuptAutoLoginSupervisor.ps1`：前一位 Developer 实现；收尾只改 `Invoke-UpstreamProcess` 的输出读取/解码。
- `Install-NjuptAutoLoginTask.ps1`、`Uninstall-NjuptAutoLoginTask.ps1`、`Reset-NjuptAutoLoginPause.ps1`、`README.md`：本次收尾新增。
- `tests\Run-SupervisorTests.ps1`、`tests\FakePython.cs`：沿用，未修改。

## 收尾修复：严格 UTF-8 原始字节读取

- 旧实现用 `ProcessStartInfo.StandardOutputEncoding=Utf8NoBom` + `StreamReader.ReadToEndAsync()`；`StreamReader` 默认检测 BOM，会把夹具的 `FF FE 41 0A` 当成 UTF-16LE BOM，未产生替换字符，错误归类为 `unknown_output`。
- 现在启动子进程后分别 `StandardOutput.BaseStream.CopyToAsync(MemoryStream)` 与 `StandardError.BaseStream.CopyToAsync(MemoryStream)` 异步读取两路原始字节（防管道写满死锁）；退出/超时清理后，用 `UTF8Encoding($false, $true)` 严格解码，无效字节序列抛异常即标记对应流未解码；同时保留对 U+FFFD 的检测、去除合法 UTF-8 BOM 的首字符、以原始字节数记录字节计数。无效字节从不写入日志；仅记录 `not valid UTF-8` 等诊断文本。超时仍先 `taskkill /PID ... /T /F`，失败才 `.NET Kill` 直接子进程兜底。

## 收尾验证（本机受限环境）

- Windows PowerShell 5.1 离线夹具：`17 passed, 0 failed, 497 assertions`（含 stdout `FF FE 41 0A` 与 stderr `C3 28` 均判 `once_decode_failed`）。
- 所有 `ops\*.ps1` 与夹具脚本通过 PowerShell 5.1 语法解析（`Parser::ParseFile`）。
- 安装脚本的 `-PythonExe` 负向校验（相对路径、文件不存在、文件名不是 python.exe、`.dsh` 路径）均在写 `runtime.json`/注册任务前拒绝，返回非零；未在真实环境注册任务。
- 受限 DSH 沙箱令牌下，`ScheduledTasks` 模块即使构造 `New-ScheduledTask*` 对象也返回“拒绝访问”，因此 Install/Uninstall 的任务定义只做了语法解析与静态核对，真实注册/查询/注销需在目标用户的普通或提升 PowerShell 中执行；夹具超时用例的 `taskkill /T /F` 树杀断言在沙箱中打 INFO 并跳过，真实整棵进程树杀灭仍须在非受限环境实测。


## 部署者补充（2026-12-29，独立 QA 后）
- 上游文件未改；交付额外包含从示例生成的 `njupt_autologin.conf`（pass 留空等用户本人填）和运行时 `opsuntime.json`，并非只有 ops 新增；原 `__pycache__` 已删除。
- 独立 QA 报告 STATIC_QA_PASS：官方夹具 17 passed/497 assertions；QA 临时补充验证了启动失败/decode/runtime/upstream 缺失等分支 PASS。真实任务注册/联网 T2a/T2b 等尚未执行（用户要求归来前不动）。
- 官方 CPython 3.12.10 已每用户安装在 `%LOCALAPPDATA%\Programs\Python\Python312\python.exe`，runtime.json 指向它。

## v4.1 最小补丁与归属记录（2026-12-29）

- **改动范围**：按经独立审核批准的 Plan v4.1（`docs/PLAN-njupt-autologin-v4.md`、`docs/V4-PATCH-MAPPING.md`），仅对 `njupt-wired-auto-login/njupt_autologin.py` 顶部标准库导入及 `login()` 与紧邻局部私有辅助函数施加最小补丁；其余 47 个上游文件、`probe_network()`/`_safe_err()`/`main()` CLI 输出契约及 `ops/NjuptAutoLoginSupervisor.ps1` 均未修改。
- **原版备份**：`provenance/njupt_autologin.py.orig`
  - SHA-256：`D6B41EF2C3B1256A389190FA7CB02615135F3C27AD5241070256888B2A8F39CD`
- **补丁后文件**：`njupt-wired-auto-login/njupt_autologin.py`
  - SHA-256：`EA95ED8214D09F02953C61D7D5ADB822FD269F32B26BEC15AF91E045EB71FA37`
- **Unified Diff**：`provenance/0001-upari-login-plain-full-and-tun-bind.patch`
  - SHA-256：`3DF30A6676A1ACB65DCB46F5505AFB7820EAFB4769F869D216702EADE974BDF9`
- **协议字段与 `loadConfig` 归属（MIT）**：
  - 来源仓库：`Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-`（MIT License，Copyright (c) 2026 Upari）
  - 固定 commit：`74ae25c361875c45ca6969644eb7318e6bbaa1ef`（2026-10-16T08:22:32Z）
  - 本地快照与完整 MIT 许可：`provenance/upari-74ae25c36187/`（含 `njupt-portal`、`LICENSE`、`README.md`、`COMMIT.txt`）；原上游 `1656140175/njupt-wired-auto-login` 的 `LICENSE` 亦完整保留。
- **配置变更**：仅对 `njupt-wired-auto-login/njupt_autologin.conf` 做原地字节更新（保留原有硬化 NTFS ACL），将 `mac=000000000000` 更新为真实有线网卡 MAC `mac=345A60CC90E2`。
- **补丁离线测试**：新增 `ops/tests/test_login_patch.py`（纯标准库 `unittest`，100% 离线，不读 `.conf`）。

## 无窗口静默启动收尾与实机复核（2026-12-29 晚）

- **问题**：Windows 11 交互会话计划任务直接调用 `powershell.exe -WindowStyle Hidden` 会每分钟闪现一次 Windows Terminal 黑框。
- **修复**：新增 `ops/launch_supervisor_hidden.pyw`（SHA-256 `85DF7452...54DB3CF2`，纯标准库无网络/凭据逻辑，通过官方 GUI 子系统 `pythonw.exe -B` + `CREATE_NO_WINDOW` 启动原有 `ops/NjuptAutoLoginSupervisor.ps1` 并透传退出码）；同步更新 `ops/Install-NjuptAutoLoginTask.ps1`（SHA-256 `2C302CB5...AF020002`）优先使用该无窗口启动器。`njupt_autologin.py` 与 `ops/NjuptAutoLoginSupervisor.ps1` 一行未改。
- **复核结果**：
  - 补丁单测 `ops/tests/test_login_patch.py`：**26/26 OK**；
  - Supervisor 离线夹具 `ops/tests/Run-SupervisorTests.ps1`：**17 passed, 0 failed, 497 assertions**；
  - 实机连续运行 30+ 分钟零弹窗、`NumberOfMissedRuns=0`、`LastTaskResult=0`，并在 `23:17–23:23` 真实网络波动中验证了 5 分钟退避冷却后自动恢复 `login_verified` 与计数清零；
  - 真实重启（`22:28`）与冷启动（`22:59`）均验证 `AtLogOn` 自动接管（T7a 通过）。
