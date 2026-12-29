# 独立 QA 报告 — Plan v4.1 静态审计、离线测试与只读实机冒烟（2026-12-29）

- **QA 结论：`V4_STATIC_QA_PASS`**（0 个 P0，0 个 P1，2 个非阻断 P2/文档建议）
- **独立性声明**：本 QA 未参与 Plan v4.1 与代码编写；全部哈希、diff、AST、ACL、单测与只读冒烟均在本地磁盘与命令输出上独立复算验证。
- **安全边界遵守**：未读取/未打印 `njupt_autologin.conf` 中 `pass=`；未执行 `login()`、`--once`、注销或断网；未注册或启动任何 Windows 计划任务；全程设置 `PYTHONDONTWRITEBYTECODE=1`，仓库内零 `__pycache__`。

---

## 1. T0 — 来源、哈希、Diff、边界与安全核验

### 1.1 文件 SHA-256 独立复算（与 `provenance/SHA256SUMS.txt` 及 `ops/SOURCE.md` 全部一致）

| 文件 | 独立复算 SHA-256 | 大小 | 一致性 |
|---|---|---|---|
| `provenance/njupt-wired-auto-login.zip` | `565d269bfed832dabedfc94a9bb899bf1a114bf845f50ea5a9cb90ec7d4d9e55` | 118,610 B | MATCH |
| `provenance/njupt_autologin.py.orig` | `d6b41ef2c3b1256a389190fa7cb02615135f3c27ad5241070256888b2a8f39cd` | 19,170 B | MATCH（且与 zip 内原文件一致） |
| `njupt-wired-auto-login/njupt_autologin.py` | `ea95ed8214d09f02953c61d7d5adb822fd269f32b26bec15af91e045eb71fa37` | 28,144 B | MATCH |
| `provenance/0001-upari-login-plain-full-and-tun-bind.patch` | `3df30a6676a1acb65dcb46f5505afb7820eafb4769f869d216702eade974bdf9` | 11,585 B | MATCH |
| `njupt-wired-auto-login/ops/NjuptAutoLoginSupervisor.ps1` | `6473073d2209f1ac9c1482be56c7f24301c6a7f9b6eff8ba9c416f03c12b91bc` | 55,020 B | 未修改（mtime `2026/12/29 17:34:23`，早于 v4.1） |

### 1.2 Diff、AST 改动范围与 47 个上游文件核验

- **Unified Diff 一致性**：`difflib.unified_diff(njupt_autologin.py.orig, njupt_autologin.py)` 与 `provenance/0001-upari-login-plain-full-and-tun-bind.patch` **逐字节完全一致**（raw match `True`，line-by-line match `True`）。
- **AST 顶层范围核验**：
  - 新增标准库导入：`base64`, `ctypes`, `http.client`, `random`, `struct`（与 Plan §11.1 完全一致）。
  - 新增局部私有常量/函数/类（均紧邻 `login()`）：`_PORTAL_USER_AGENT`, `_rand_num`, `_normalize_mac`, `_win_ipv4_addrs`, `_resolve_campus_ip`, `_BoundHTTPHandler`, `_BoundHTTPSHandler`, `_bound_no_proxy_opener`, `_sanitize_config_val`, `_load_portal_config`。
  - 修改的既有顶层函数：**仅 `login`**。
  - 删除的顶层节点：**0**；未改动顶层节点：**30 个全部一致**（含 `decode`, `strip_jsonp`, `load_conf`, `_no_proxy_opener`, `_gateway_hostport`, `_socket_reachable`, `_ping`, `_link_up`, `_is_captive`, `probe_network`, `gateway_reachable`, `_safe_err`, `_api_url`, `_local_ip`, `in_quiet`, `main`）。
- **其余 47 个上游文件**：对 `provenance/njupt-wired-auto-login.zip` 共 48 个文件逐一复算 SHA-256，除 `njupt_autologin.py` 外其余 **47/47 完全一致，0 差异、0 缺失**。
- **MIT 许可与归属**：`njupt-wired-auto-login/LICENSE`（1656140175，1,067 B）与 `provenance/upari-74ae25c36187/LICENSE`（Upari，1,062 B）均完整存在；`ops/SOURCE.md` 与 `provenance/SHA256SUMS.txt` 已记录 Upari commit `74ae25c361875c45ca6969644eb7318e6bbaa1ef` 及 MIT 归属。
- **Supervisor 边界**：静态正则核验 `ops/NjuptAutoLoginSupervisor.ps1` 零网络 API/socket/HTTP 客户端调用，零凭据/配置读取（唯一匹配 `njupt_autologin.conf` 位于 L8 注释“不读取 njupt_autologin.conf”）。
- **配置 ACL 与 MAC**：
  - `Get-Acl` / `icacls` 实测 `njupt_autologin.conf`：`AreAccessRulesProtected=True`（继承已禁用），仅包含 3 条显式 Allow 规则：`NT AUTHORITY\SYSTEM (FullControl)`、`BUILTIN\Administrators (FullControl)`、`<CURRENT_USER> (Read, Write, Synchronize)`。
  - 只匹配 `mac=` 行核实为 `mac=345A60CC90E2`（全程未读取或打印 `pass=`）。
- **敏感信息排查**：对 `docs/PLAN-njupt-autologin-v4.md`、`docs/V4-PATCH-MAPPING.md`、`provenance/0001-upari-login-plain-full-and-tun-bind.patch`、`ops/tests/test_login_patch.py`、`ops/SOURCE.md` 检索密码与 9–12 位数字串，**零真实密码、零完整真实学号**（仅脱敏样例 `1225****@njxy`、占位单测账号 `2025000001@njxy`、单测假密码 `TestSecret_Pw!987654`、上游仓库名 `1656140175` 及全 0 MAC `000000000000`）。
- **计划任务状态**：`Get-ScheduledTask -TaskName "NJUPT*"` 返回 **0 个任务**。

---

## 2. 逐行补丁代码审计（对照 Reviewer P1/P2 护栏）

| 护栏项 | 审计结果 | 代码证据 |
|---|---|---|
| **P1-1**：`loadConfig` 异常值脱敏、禁用 `账号/密码/运营商`、防换行注入 | **PASS** | `_sanitize_config_val()`（L359–371）仅放行 `None/bool/int`、`repr(float)[:24]`、`[0-9A-Za-z_.:-]{1,24}`，其余折叠为 `<empty>`/`<str>`/`<type>`；`_load_portal_config` 异常分支（L408–410）额外过滤含 `账号/密码/运营商` 的 `_safe_err` 并退化为类名；全部新增失败文案均无该三词且无换行注入 |
| **P1-2**：`GetIpAddrTable` 原型、有界重试、越界检查、`wType` 偏移与标志过滤、`0.0.0.0` 跳过、强制 `10.x` TCP 连通探测 | **PASS** | `_win_ipv4_addrs()`（L255–303）设置 `argtypes`/`restype`，首查 `rc==122`，最多重试 2 次，校验 `4 + count * 24 <= len(raw)`，`MIB_IPADDRROW`（24B）偏移 `+22` 读 `wType` 过滤 `0x0008`（DISCONNECTED）与 `0x0040`（DELETED），跳过 `0.0.0.0` 并去重；`_resolve_campus_ip()`（L306–322）对 `10.` 候选强制 `socket.create_connection((host, int(port)), timeout=min(timeout, 3), source_address=(cand, 0))`，全不通则返回空串触发 fail-closed |
| **P1-3**：`urlsplit` 同源 URL / `Referer` / 默认端口 | **PASS** | `login()`（L451–460）用 `urllib.parse.urlsplit(url)` 校验 `http/https` 与 `netloc`、捕获非法端口 `ValueError`、推导 `origin = scheme://netloc` 与默认端口 `443/80`，`loadConfig` 与 `login` 共用同源 `origin + "/"` 作为 `Referer` |
| **P2-1**：严格整数判定拒绝 `bool` 与 `float` | **PASS** | L419 `(type(code) is int and code == 1) or code == "1"`；L434 `(type(val) is int and val == 0) or val == "0"`，同时排除 `True`/`False`/`0.0`/`1.0` |
| **P2-3**：`_BoundHTTPHandler` / `_BoundHTTPSHandler` 传递 `source_address` 与 TLS `context` | **PASS** | L325–356 分别透传 `source_address=self._source_address` 及 `context=self._context`，且 `_bound_no_proxy_opener()` 同时挂载 `ProxyHandler({})` 禁用系统代理 |
| **协议映射 & 零旧字段 & 零凭据日志** | **PASS** | 与 Upari `njupt-portal` L31/L286/L353–376 及 `docs/V4-PATCH-MAPPING.md` 逐项一致（24 参数有序元组列表含双 `lang=zh-cn`/`lang=zh`，`User-Agent` 头与 `user_agent` 共用 `_PORTAL_USER_AGENT`）；零 `DDDDD`/`upass`/`R1..R6`/`0MKKey`；无新增 `print()`；`_safe_err()` 未修改 |

---

## 3. T0b — 离线测试套件执行结果

1. **补丁专用离线单测（官方 Python 3.12.10，`PYTHONDONTWRITEBYTECODE=1`）**：
   - 命令：`python.exe -m unittest discover -s ops\tests -p test_login_patch.py -v`
   - 结果：**`Ran 26 tests in 0.077s — OK`（exit 0）**。
2. **Supervisor 原有离线夹具（Windows PowerShell 5.1）**：
   - 命令：`powershell.exe -NoProfile -ExecutionPolicy Bypass -File ops\tests\Run-SupervisorTests.ps1`
   - 结果：**`17 passed, 0 failed, 497 assertions`（exit 0，19s）**。

---

## 4. T1 & 只读实机辅助函数冒烟（零登录 / 零注销 / 零断网）

1. **T1 (`--test`)**：
   - 命令：`python.exe njupt_autologin.py --test`（`PYTHONDONTWRITEBYTECODE=1`）
   - 输出：`在线: http://www.baidu.com/generate_204 -> 404`，**`exit 0`**。
2. **只读辅助函数实机冒烟（仅调用 `_local_ip` / `_win_ipv4_addrs` / `_resolve_campus_ip` / `_bound_no_proxy_opener` / `_load_portal_config`，未传入密码、未调用 `login()`）**：
   - `_local_ip('10.10.244.11', 801)` → `'28.0.0.1'`（实证本机 FlClash TUN 当前活跃并劫持默认路由）
   - `_win_ipv4_addrs()` → `['10.130.229.8', '26.235.75.55', '127.0.0.1', '169.254.83.107', '28.0.0.1']`
   - `_resolve_campus_ip('10.10.244.11', 801, 5)` → `'10.130.229.8'`（成功绕过 TUN 并验证 TCP 801 可达）
   - `_load_portal_config(opener, 'http://10.10.244.11:801', '10.130.229.8', 5)` → `cfg={'program_index': 'PYeag41738164983', 'page_index': 'm0Q8D51738165129', 'rcn': ''}, err=''`（**`LIVE_HELPER_SMOKE=PASS`**）
3. **清理确认**：扫描 `njupt-wired-auto-login\` 全目录，**0 个 `__pycache__` 目录、0 个 `.pyc` 文件**。

---

## 5. 发现项汇总（P0 / P1 / P2）

- **P0（阻断）**：无。
- **P1（高风险）**：无。
- **P2（非阻断建议）**：
  1. `njupt_autologin.py` L262：`GetIpAddrTable` 第 3 参数 `bOrder` 为 Win32 `BOOL`（4 字节 `ctypes.c_int`/`wintypes.BOOL`），当前声明为 `ctypes.c_bool`（1 字节）。在 Windows x64 下 `False` 零扩展传参且 `bOrder` 仅控制返回表是否排序，实机运行完全正常、无安全风险，后续迭代可顺手改为 `ctypes.c_int`。
  2. `ops/SOURCE.md` L32（沿用自 v3 部署记录）：`ops\runtime.json` 存在历史回车符拼写瑕疵（`ops<CR>untime.json`），纯文档观感问题。

---

## 6. 未执行闸门（待用户明确授权后按序执行）

以下真实端到端与运行态验收项在本阶段**严格未执行**，不得视为已通过：
- **T2a**：受控注销后直接运行补丁版 `njupt_autologin.py --once` 验证真实离线重登（新 `online_time` + 独立外网 204）；
- **T2b**：安装注册 `NJUPT-Wired-AutoLogin` 计划任务后，再次注销由 Task Scheduler 自动触发 supervisor 恢复；
- **T3–T7**：在线幂等（T3）、真实计划任务配置核对（T4）、真实运行日志脱敏检查（T5）、真实调度故障/恢复验证（T6）、重启/休眠/48h 自然到期观察（T7a–T7c）。
