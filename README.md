# NJUPT-Wired-AutoLogin

南邮（NJUPT）Windows 台式机有线校园网自动重认证归档项目：面向 Dr.COM 新版 ePortal 约 48 小时会话自动过期场景，兼容 **FlClash / Clash TUN 虚拟网卡** 与 **Windows 11 无弹窗静默后台调度**。

## 开源归属与许可（MIT）

本项目严格遵循“反手搓、基于成熟 MIT 开源项目做最小补丁”的原则，完整保留上游许可：

- **上游主体**：[`1656140175/njupt-wired-auto-login`](https://github.com/1656140175/njupt-wired-auto-login)（MIT，commit `d260db1e98e6fb1946b54f44cb6e62f147c2be00`）
  - 其余 47 个上游文件保持原版未改；仅对 `njupt_autologin.py` 的 `login()` 及紧邻私有 helper 施加最小补丁（unified diff 留档于 `provenance/0001-upari-login-plain-full-and-tun-bind.patch`，原版备份于 `provenance/njupt_autologin.py.orig`）。
- **协议字段参考**：[`Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-`](https://github.com/Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-)（MIT，commit `74ae25c361875c45ca6969644eb7318e6bbaa1ef`，源码与 LICENSE 快照见 `provenance/upari-74ae25c36187/`）。

## 核心特性

1. **新版 ePortal 4.5 兼容**：登录前先同源调用 `page/loadConfig` 动态读取 `program_index` / `page_index` / `rcn` 并做严格 fail-closed 校验，再按 Upari `login_plain_full` 字段集发送认证请求。
2. **兼容 Clash / FlClash TUN 模式**：当 TUN 虚拟网卡接管 `0.0.0.0/0` 默认路由时，通过 Windows `iphlpapi.GetIpAddrTable` 自动找回 `10.x` 校园网有线源 IP，并以 `source_address=(ip, 0)` 直连门户，无需修改系统路由表、hosts 或代理配置。
3. **非认证调度外壳（`ops/`）**：PowerShell 5.1 调度器 `NjuptAutoLoginSupervisor.ps1` 只负责进程调度、固定中文输出分类、5min / 30min / 第 3 次暂停的有界退避、`inflight` 断电保护与日志脱敏轮转；通过 `pythonw.exe -B` + `ops/launch_supervisor_hidden.pyw`（`CREATE_NO_WINDOW`）实现 Windows 11 零黑框静默调度。
4. **安全边界**：真实账号密码仅存于本机 `.gitignore` 忽略的 `njupt_autologin.conf`（由用户本人填写并限制 NTFS ACL）；日志自动遮罩账号与 URL；计划任务 XML 与仓库不含任何凭据。

## 快速部署（Windows 10/11）

1. 安装官方 python.org 64 位 CPython 3.12+（仅使用标准库，零 pip 依赖）。
2. 复制配置模板并由本人填写学号、密码、运营商后缀与真实有线 MAC（12 位十六进制）：
   ```powershell
   cd njupt-wired-auto-login
   Copy-Item .\njupt_autologin.conf.example .\njupt_autologin.conf
   notepad .\njupt_autologin.conf
   ```
3. 限制 `.conf` 仅当前用户/SYSTEM/Administrators 可访问（参考 `njupt-wired-auto-login/ops/README.md`）。
4. 注册 Windows 计划任务（默认 `AtLogOn` + 每分钟无窗口静默巡检）：
   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\ops\Install-NjuptAutoLoginTask.ps1 -PythonExe "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe"
   ```
5. 卸载任务：`.\ops\Uninstall-NjuptAutoLoginTask.ps1`；告警暂停后人工复位：`.\ops\Reset-NjuptAutoLoginPause.ps1`。

## 验收与归档文档

- Plan v4.1 与逐字段映射：`docs/PLAN-njupt-autologin-v4.md`、`docs/V4-PATCH-MAPPING.md`
- 独立静态与端到端 QA 报告：`docs/QA-V4-STATIC-REPORT.md`、`docs/QA-V4-E2E-REPORT.md`
- T2a / T2b 实机脱敏证据：`docs/qa/T2a-v4-result.md`、`docs/qa/T2b-v4-result.md`
- 部署状态与溯源哈希：`docs/DEPLOYMENT-STATUS.md`、`provenance/SHA256SUMS.txt`、`njupt-wired-auto-login/ops/SOURCE.md`
- 离线测试套件：
  - 补丁单测（26 项）：`python -X utf8 -B -m unittest -v njupt-wired-auto-login/ops/tests/test_login_patch.py`
  - 调度外壳夹具（17 项 / 497 assertions）：`powershell.exe -NoProfile -ExecutionPolicy Bypass -File njupt-wired-auto-login/ops/tests/Run-SupervisorTests.ps1`
