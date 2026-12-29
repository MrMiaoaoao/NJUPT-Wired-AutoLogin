# Plan：南邮台式机有线校园网自动重认证 — v4.1（最小上游补丁 + TUN 源地址绑定）

- 日期：2026-12-29
- 状态：**v4.1 待无上下文独立审核（修订旧 v4 草稿：补齐 `docs/V4-PATCH-MAPPING.md`、清除 v3 残留矛盾、补齐实机发现的 FlClash TUN 源 IP 绑定与 `loadConfig` 严格 fail-closed 规格；审核通过后才允许修改上游文件）**
- 历史：v1→review→v2→review→v3 APPROVE→静态 QA PASS→用户填密码→T1 PASS→**T2a FAIL**→用户授权小补丁/其它路径→v4 草稿 CHANGES_REQUESTED→实机排查发现 FlClash TUN 根因与 `loadConfig` 实测字段→**v4.1**
- 范围：仅这台**纯有线台式机**的“48 小时会话到期后自动重新认证”
- 逐字段映射与实机依据：见配套文件 [`docs/V4-PATCH-MAPPING.md`](V4-PATCH-MAPPING.md)

## 0. T2a 失败证据、实机根因与 v4.1 变更摘要

1. **T1（19:44）**：官方 Python 3.12.10 + 原版 `njupt_autologin.py --test` 输出 `在线`、exit 0。
2. **T2a（19:45）FAIL**：门户注销成功（`online_list` `result=0, total=0`，外网被劫持非 204）→ 原版 `--once` 识别 `探测: 链路通·未认证` → 门户返回 `登录失败: 认证出现异常！`（exit 0，0.2s）→ 会话仍空、外网未恢复。随后用户自行手动重连恢复（`online_time=2026-12-29 19:45:54`）。证据：`docs/qa/T2a-result.md`、`docs/qa/T2a-lead-evidence.json`。
3. **两个根因（均已实机只读核实，未断网）**：
   - **协议字段不足**：上游 `1656140175/njupt-wired-auto-login`（MIT，commit `d260db1e...`）的 `login()` 发送旧精简 `jsVersion=4.1.3` 字段，缺少新版 ePortal 4.5 所需的 `loadConfig` 动态参数（`program_index`/`page_index`/`rcn`）及 `operate=portal_login`、`business_type=1`、`wlan_vlan_id=0`、`user_agent` 等；MIT 开源项目 `Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-`（commit `74ae25c361875c45ca6969644eb7318e6bbaa1ef`，快照已保存于 `provenance/upari-74ae25c36187/`）的 `portal_config` + `login_plain_full` 提供了对应完整字段集。
   - **FlClash TUN 虚拟网卡劫持路由（旧 v4 草稿遗漏的关键缺陷）**：本机日常开启 `FlClash`（`Meta Tunnel`，`28.0.0.1/30`，默认路由 Metric `0` 高于有线 `以太网` Metric `25`），且无 `10.10.244.11` 的有线路由。导致原版 `_local_ip("10.10.244.11", 801)` 返回 **`28.0.0.1`** 而非 `10.130.229.8`，原版 `_no_proxy_opener()` 的未绑定请求被送入 FlClash TUN 并返回 `RemoteDisconnected`。实测通过 `source_address=("10.130.229.8", 0)` 绑定有线源 IP 后，即使 FlClash TUN 开启，`http://10.10.244.11:801/eportal/portal/page/loadConfig` 与 `online_list` 均立即返回 HTTP 200 JSONP。
4. **本次 v4.1 方案**：经用户授权，在已固定的 `1656` 基线上对 `njupt_autologin.py` 仅做**最小补丁**（仅改 `login()` 及紧邻局部 helper/常量/必要标准库导入）：
   - 补齐校园网 IP 选择与 `source_address` 源绑定 opener（透明兼容 FlClash TUN 开/关，不改系统路由/hosts/FlClash 配置）；
   - 先同源调用 `page/loadConfig` 并执行严格 fail-closed 校验（允许 `rcn=""`，与实机一致；`captcha_enable/en_md5/enable_r3` 仅接受数字/字符串 `0`）；
   - 再按 Upari `login_plain_full` 逐字段映射发送登录请求；
   - 其余 47 个上游文件、`probe_network`/CLI/输出契约/`_safe_err` 与已通过静态 QA 的 `ops/NjuptAutoLoginSupervisor.ps1` 均不改动。

## 1. 背景与已证实事实

- 台式机：Realtek PCIe 5GbE 有线网卡，MAC `34-5A-60-CC-90-E2`，IP `10.130.229.8`；当前系统无可用 WLAN 接口（无线无感认证不适用）。本机日常存在虚拟网卡 `FlClash`（`28.0.0.1`）、`Radmin VPN`、`Tailscale`。
- 门户：Dr.COM 新版 ePortal，`p.njupt.edu.cn` / `10.10.244.11`（HTTP `801`），方案“宿舍有线”。2026-12-29 只读实测 `http://10.10.244.11:801/eportal/portal/page/loadConfig` 返回 `code=1`、`login_method=1`、`en_md5=0`、`captcha_enable=0`、`enable_r3=0`、`rcn=""`、`program_index`/`page_index` 非空（动态读取，不写死）。当前 `user_account` 形如 `1225****@njxy`（学号脱敏，真实值仅存于本地 `.conf`）。
- 掉线原因：有线会话约 48 小时认证层到期（实测 47.98h 集中断开）。
- 清理状态：旧手写 `njupt-net-keepalive`、旧任务、DPAPI 凭据、旧 conf 均已清除；当前无任何 `NJUPT*` 计划任务与常驻进程；网络在线。

## 2. 目标与可测试的验收标准

**目标**：登录 Windows 后通过任务计划调度已打最小补丁的开源项目；有线链路正常但门户会话到期（无论 FlClash TUN 是否开启）时，自动重新认证，无需人工点登录页。

**非目标**：不改学校或本机网络配置（不改路由/hosts/FlClash 配置）；不处理无线；不共享/多拨/代理；不读取密码管理器；不从零重写认证框架。

验收标准：
1. **反手搓与最小补丁**：认证主体来自 MIT 项目 `1656140175/njupt-wired-auto-login`；仅允许 §11 与 [`docs/V4-PATCH-MAPPING.md`](V4-PATCH-MAPPING.md) 定义的最小补丁（登录字段与 `loadConfig` 参数映射参照 MIT 项目 `Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-`），以及已通过静态 QA 的非认证调度外壳 `ops/NjuptAutoLoginSupervisor.ps1`。
2. **可用性（T2a/T2b 硬闸门）**：受控注销后，补丁版 `--once`（T2a）及计划任务触发的 supervisor（T2b）均能识别未认证并成功重登，以门户**新 `online_time`** + 独立外网 204 为准。
3. **在线不乱登录（T3）**：在线期间连续运行不改变 `online_time`。
4. **无人值守（T4/T7）**：AtLogOn + 每分钟触发、Interactive/Limited、IgnoreNew、ExecutionTimeLimit=3min、有界失败冷却与暂停。
5. **安全（T5）**：密码不出现在任务命令行/XML、日志、Plan、补丁、测试与交付物；`.conf` 仅当前用户/SYSTEM/Administrators 可读（ACL 仅缓解）。
6. **可溯源/可回滚（T0）**：原版备份、新 patched SHA-256、unified diff、Upari MIT 许可与来源说明全部留档 `provenance/` 与 `ops/SOURCE.md`。

## 3. 固定来源与归属

- **上游基线**：`1656140175/njupt-wired-auto-login`（MIT）
  - commit：`d260db1e98e6fb1946b54f44cb6e62f147c2be00`（2026-11-26T13:40:32Z）
  - zipball SHA-256：`565d269bfed832dabedfc94a9bb899bf1a114bf845f50ea5a9cb90ec7d4d9e55`
  - 原版 `njupt_autologin.py` SHA-256：`D6B41EF2C3B1256A389190FA7CB02615135F3C27AD5241070256888B2A8F39CD`
  - 保留原版只读备份于 `provenance/njupt_autologin.py.orig`；补丁 unified diff 存于 `provenance/0001-upari-login-plain-full-and-tun-bind.patch`；补丁后新 SHA-256 记入 `provenance/SHA256SUMS.txt` 与 `ops/SOURCE.md`。
- **补丁字段来源**：`Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-`（MIT）
  - commit：`74ae25c361875c45ca6969644eb7318e6bbaa1ef`（2026-10-16T08:22:32Z）
  - 本地源码快照：`provenance/upari-74ae25c36187/`（含 `njupt-portal`、`LICENSE`、`README.md`、`COMMIT.txt`）
  - 保留原 `1656` 与 `Upari` 两份 MIT `LICENSE`，并在 `ops/SOURCE.md` 注明补丁字段归属。

## 4. 技术方案

### 4.1 两个组件（边界清晰）

**A. 上游认证程序（v4.1：在 `1656` 基线上应用经审核的最小补丁）**
- 文件：`njupt-wired-auto-login/njupt_autologin.py`。
- 公开 CLI `--once` 与 `--test` 负责三态探测、登录与在线复检；不使用 `--watch` 或上游自启 bat。
- **改动边界**：仅修改 `login()`、其紧邻局部 helper/常量与必要标准库导入（详见 §11 与 `docs/V4-PATCH-MAPPING.md`）。`probe_network()`、`load_conf()`、`strip_jsonp()`、`_safe_err()`、`_api_url()`、`_no_proxy_opener()`、`_local_ip()`、`main()` 及全部中文输出契约保持原样，不改动其余 47 个上游文件。

**B. 非认证调度外壳（已完成并通过静态 QA，v4.1 不改代码）**
- 文件：`ops/NjuptAutoLoginSupervisor.ps1`（PowerShell 5.1，只用 .NET BCL/系统进程）及 `Install/Uninstall/Reset` 脚本。
- **硬边界不变**：不读 `.conf` 或凭据，不含网络/HTTP/socket/URL/门户逻辑；唯一子进程是官方 Python 3.12.10 运行本地 `njupt_autologin.py`（v4.1 已打补丁版，仅传 `--once` / `--test`）及超时清理 `taskkill /T /F`。
- **调度与失败策略不变**：`--once` 超时 75s、`--test` 超时 30s；`-X utf8 -u` 严格 UTF-8 原始字节读取；仅认 `探测: 在线` 或 `登录成功/终端 IP 已在线`+`--test` 退出 0 为成功；第 1/2 次失败分别冷却 5/30 分钟，第 3 次暂停写 `AUTO_LOGIN_PAUSED.txt`；凭据/运营商类错误或 `state` 损坏立即暂停；`inflight` 原子持久化防丢计数；日志脱敏账号/URL 并 2MB 轮转保留 2 份。
- 注：补丁在 `login()` 中产生的新失败文案（如 `loadConfig`、IP、MAC 校验失败）严禁含 `账号`/`密码`/`运营商`，避免被 supervisor 误判为 `credential_error` 立即永久暂停。

### 4.2 配置与运行环境

- **配置（`njupt_autologin.conf`）**：用户本人已填写明文 `pass=` 且已设仅当前用户/SYSTEM/Administrators ACL。v4.1 **仅**把非敏感项 `mac=000000000000` 更新为真实有线 MAC `mac=345A60CC90E2`（不读取、不打印、不改写 `pass`）。其余项保持：`suffix=@njxy`、`gateway=http://10.10.244.11:801/eportal/portal/login`、`prefix=,0,`、`attempts=1`。
- **Python 运行环境**：已每用户安装官方 python.org CPython 3.12.10（`%LOCALAPPDATA%\Programs\Python\Python312\python.exe`，Authenticode Valid），`ops/runtime.json` 已指向该路径，不使用 DSH Python。

### 4.3 调度（Windows Task Scheduler，T2a 通过且获准后注册）

- 使用已验收的 `ops/Install-NjuptAutoLoginTask.ps1 -PythonExe <官方python>` 注册 `NJUPT-Wired-AutoLogin`：AtLogOn + 每分钟重复、`IgnoreNew`、`ExecutionTimeLimit=PT3M`、Interactive/Limited、调用 `ops/NjuptAutoLoginSupervisor.ps1`。
- 未通过 T2a 且未经允许前，**不注册、不启动**任何任务。

## 5. 安全与隐私

- `.conf` 为上游明文设计（含内网 HTTP 801 查询串传输），已向用户明确权衡；ACL 仅缓解，不防管理员/SYSTEM/同用户恶意程序。
- T5 安全判据：任务命令行/XML、日志、Plan、补丁、离线测试与交付物中不含密码、不含完整学号、不含完整登录 URL。
- 补丁严禁 `print`/`log` 密码或带查询串的完整 URL；异常脱敏继续复用 `_safe_err()`；`loadConfig` 任一 fail-closed 触发时在构造/发送带密码请求前即中止。

## 6. 测试与质检计划（独立 QA 执行）

- **T0 来源/补丁边界/静态审计（v4.1）**：
  1. 核对 `provenance/njupt-wired-auto-login.zip`、原版 `provenance/njupt_autologin.py.orig`（SHA-256 `D6B41EF2...8A8F39CD`）、补丁后 `njupt_autologin.py` 新 SHA-256、以及 `provenance/0001-upari-login-plain-full-and-tun-bind.patch` 与实际 `diff` 逐行完全一致；
  2. 核对上游其余 47 个文件 SHA-256 与 zip 100% 一致；1656 与 Upari 两份 MIT 许可与归属完整；
  3. 逐行审阅补丁：仅改 `login()` 及局部 helper/常量/标准库导入；无旧字段（DDDDD/upass/R*）；无写死动态 token；无密码/完整 URL 打印；`loadConfig` fail-closed 完整；失败文案不含 `账号`/`密码`/`运营商`；TUN 源绑定逻辑安全；`probe_network`/CLI/`_safe_err` 未改；
  4. 核对 `ops/NjuptAutoLoginSupervisor.ps1` 未被篡改且仍无网络/凭据代码。
- **T0b 补丁专用离线夹具 + Supervisor 原 17 项夹具（v4.1 新增硬要求）**：
  - 新增 `ops/tests/test_login_patch.py`（纯离线，monkeypatch/本地 mock HTTP，不联网、不读真实 `.conf`），覆盖：
    1. 合法 `loadConfig`（含 `rcn=""` 与非空 `rcn`）→ 校验 `loadConfig` 与 `login` 的同源 URL、参数集合/顺序/双 `lang`、Base64 `wlan_user_ip`（loadConfig）、明文 `wlan_user_ip`（login）、`User-Agent` 头与 `user_agent` 参数一致、`Referer`、无旧表单字段；
    2. `loadConfig` 各 fail-closed 路径：HTTP 错误、网络异常、非法 JSONP、`code!=1`、`code=True`、`data` 缺失或非 dict、`program_index`/`page_index` 缺失或空白、`rcn` 缺失或非 str、`captcha_enable`/`en_md5`/`enable_r3` 缺失/为 `False`/`True`/为 `1`/`"1"`/未知类型 → **均断言未发送任何登录（含密码）请求**，且返回文案不含 `账号`/`密码`/`运营商`、不含密码与完整 URL；
    3. MAC 校验：合法 12 hex（含冒号/短横/大写）正确归一化为小写 12 hex；非法长度/非 hex/空值 → fail-closed 不发登录请求；
    4. FlClash TUN 源 IP 回退与 `source_address` 绑定：模拟 `_local_ip` 返回 `28.0.0.1`、本机地址表含 `10.130.229.8` → 正确选用 `10.130.229.8` 并传递给 opener 源地址绑定；无有效 `10.x` 地址时 fail-closed 不发登录请求；
    5. 登录响应分类：`result=1` / `"1"` / `"ok"` / `True` → 成功；`ret_code=2` / `"已经在线"` → 终端 IP 已在线；普通失败 → `登录失败: <msg>`；凭据错误 msg → 透传供 supervisor 识别；网络异常经 `_safe_err` 脱敏不含密码；
    6. 日志/输出脱敏断言：所有失败/成功返回与 stdout 均不包含测试密码或完整登录查询串；
    7. 原版 `probe_network`、`main` CLI 参数、`_safe_err` 未被破坏；
  - 重跑 `ops/tests/Run-SupervisorTests.ps1`，原有 17 项 / 497 assertions 必须全部通过。
- **T1 探测（在线，不断网）**：官方 Python 跑补丁后 `njupt_autologin.py --test` → 输出 `在线`、exit 0。
- **T2a 补丁可用性硬闸门（注册任务之前，需用户确认后执行）**：记录旧 `online_time` → 门户注销并确认 `online_list` `total=0` 且外网非 204 → 官方 Python 跑一次补丁后 `--once`（不经外壳）→ 验证识别未认证、登录成功、门户出现**新 `online_time`** 与独立外网 204。若失败：立即恢复 `provenance/njupt_autologin.py.orig` 并停止，绝不注册任务、绝不继续叠字段。
- **T2b 整交付端到端硬闸门（T2a 通过后）**：用安装脚本注册 `NJUPT-Wired-AutoLogin` → 再次注销确认离线 → 不手动跑脚本，等待 Task Scheduler 触发 supervisor 自动恢复 → 验证 `supervisor.log`、state 清零、新 `online_time`、独立外网 204。
- **T3 在线幂等 / T4 任务核对 / T5 安全与日志 / T6 失败策略 / T7a-c 运行条件**：沿用 v3 标准；T7c 自然 48h 到期为上线后现场观察项，未观察前明确标注。

## 7. 分工与流程（严格角色分离）

1. **Lead（当前对话）**：根因排查、编写 Plan v4.1 与 `docs/V4-PATCH-MAPPING.md`、协调分工、最终集成汇报；不兼任审核与 QA。
2. **独立 Plan Reviewer（无上下文独立只读 subagent）**：审阅 Plan v4.1 与 `docs/V4-PATCH-MAPPING.md`；未获 **APPROVE** 不进入开发。
3. **Developer（独立开发 subagent，审核通过后）**：备份原版、按规格实施 `njupt_autologin.py` 最小补丁、生成 patch 文件与哈希、更新 `.conf` 的 `mac`、编写 `ops/tests/test_login_patch.py` 并自测。
4. **独立 QA（独立质检 subagent，不参与开发）**：执行 T0、T0b（补丁夹具 + supervisor 17 项夹具）、T1，出具 `docs/QA-V4-STATIC-REPORT.md`。
5. **真实端到端（T2a/T2b 等）**：待静检与 T1 全过并获用户确认后执行。

## 8. 回滚

- 若 T2a 失败或任何时候需回滚补丁：用 `provenance/njupt_autologin.py.orig` 覆盖恢复 `njupt-wired-auto-login/njupt_autologin.py`（核对 SHA-256 回到 `D6B41EF2...8A8F39CD`），`.conf` 改回 `mac=000000000000`。
- 若已注册任务：运行 `ops/Uninstall-NjuptAutoLoginTask.ps1`。不涉及任何系统路由、hosts、FlClash 或网卡改动。

## 9. 用户硬性规则（持续遵守）

1. 反手搓，优先 GitHub MIT 开源项目；
2. 先 Plan → 无上下文独立 AI 审核 → 实现 → 独立 QA → 真实端到端；
3. 审核、开发、QA 严格分角色；
4. 不经允许不注册/不启动任务、不擅自断网；
5. 不打印/不泄露 `.conf` 中的 `pass`。

## 10. 审核返工追踪（v4 草稿 CHANGES_REQUESTED → v4.1 逐项闭合）

| v4 审核意见 | v4.1 闭合方式 |
|---|---|
| 缺少 `docs/V4-PATCH-MAPPING.md` 逐行来源映射，且虚构 Chrome 143 UA | 已创建 `docs/V4-PATCH-MAPPING.md`，按 Upari `njupt-portal` 精确行号（L31/L81-83/L244-254/L281-293/L347-380）逐字段映射；`User-Agent` 与 `user_agent` 统一使用 Upari L31 原串 |
| `loadConfig` fail-closed 规格不够死 | §11 与 `V4-PATCH-MAPPING.md` §2 写死同源地址/参数/头/超时、`code` 排除 bool 仅认 `1/"1"`、`data` 为 dict、`program_index`/`page_index` 非空、`rcn` 键存在且为 `str`（实机为 `""`）、`captcha_enable`/`en_md5`/`enable_r3` 排除 bool 仅认 `0/"0"`；任一不符在发密码前中止，失败文案不含 `账号`/`密码`/`运营商` |
| 缺少补丁专用离线夹具 | §6 T0b 新增 `ops/tests/test_login_patch.py`，覆盖合法路径、全量 `loadConfig`/MAC/TUN 失败路径不发密码、响应分类、脱敏、原版功能回归，并要求 supervisor 原 17 项仍过 |
| v4 草稿残留 v3 矛盾文字（不改 login、原版、T0 diff 为空） | 全文重写清除全部矛盾，明确原版备份 `provenance/njupt_autologin.py.orig`、patch 文件与新 SHA-256 记录 |
| （新增实机根因）未处理本机 FlClash TUN 劫持 `_local_ip` 与 `10.10.244.11:801` | 新增 §0/§11 与映射表 §1.1：校园网 IP 识别（`iphlpapi.GetIpAddrTable` 回退）+ `source_address=(ip, 0)` 源绑定 opener，兼容 TUN 开/关且不改系统网络配置 |

## 11. v4.1 上游最小补丁实现规格

1. **允许改动范围**：仅 `njupt-wired-auto-login/njupt_autologin.py` 顶部新增必要标准库导入（`base64`, `ctypes`, `http.client`, `random`, `struct`）及 `login()` 函数与其紧邻局部私有 helper/常量（`_PORTAL_USER_AGENT`、`_rand_num`、`_normalize_mac`、`_win_ipv4_addrs`、`_resolve_campus_ip`、`_bound_no_proxy_opener`、`_load_portal_config`）。其余函数、CLI、文本输出与 47 个上游文件均不得改动。
2. **源 IP 解析与绑定**：
   - 先调用现有 `_local_ip(host, port)`；
   - 若 `host` 为 `10.` 开头且返回的 `ip` 非 `10.` 开头（如 FlClash TUN 返回 `28.0.0.1`），在 Windows 上通过 `iphlpapi.GetIpAddrTable` 枚举本机 `10.x.x.x` IPv4，优先挑选能用 `socket.create_connection((host, port), timeout=min(timeout, 3), source_address=(cand, 0))` 连通的地址；若无法找到有效 `10.` 源 IP 则 fail-closed 返回 `(False, "无法确定本机校园网 IP（当前默认路由可能指向虚拟网卡）")`；
   - 构造无代理且绑定 `source_address=(ip, 0)` 的 `urllib.request.OpenerDirector`（自定义 `HTTPHandler`/`HTTPSHandler` 传入 `source_address`），供 `loadConfig` 与 `login` 共同使用。
3. **MAC 校验**：由现有 `login(..., mac=...)` 参数传入，去除 `:`、`-` 及空白后转小写，必须匹配 `^[0-9a-f]{12}$`；不合法则 fail-closed 返回 `(False, "终端 MAC 配置无效")`（不发送任何请求）。
4. **同源 `page/loadConfig` 与 fail-closed**：按 [`docs/V4-PATCH-MAPPING.md`](V4-PATCH-MAPPING.md) §2 发起请求并校验 `code`/`data`/`program_index`/`page_index`/`rcn`/`captcha_enable`/`en_md5`/`enable_r3`；任一不通过立即返回 `(False, ...)`（不含 `账号`/`密码`/`运营商`、不含密码与完整 URL），绝不进入登录请求、绝不回退旧字段。
5. **`login_plain_full` 请求与响应**：按 [`docs/V4-PATCH-MAPPING.md`](V4-PATCH-MAPPING.md) §3 构造有序参数列表（`urllib.parse.urlencode`）与同常量 `User-Agent` / `Referer` 头发送请求；响应判定与 `_safe_err` 沿用 1656 原逻辑。
6. **配置与溯源**：`.conf` 仅将 `mac` 改为 `345A60CC90E2`；保存 `provenance/njupt_autologin.py.orig`、`provenance/0001-upari-login-plain-full-and-tun-bind.patch`；更新 `provenance/SHA256SUMS.txt` 与 `ops/SOURCE.md`。
