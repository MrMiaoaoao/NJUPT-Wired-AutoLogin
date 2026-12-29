# V4 最小补丁逐字段映射与实机依据（V4-PATCH-MAPPING）

- 日期：2026-12-29
- 基线文件：`njupt-wired-auto-login/njupt_autologin.py`（`1656140175/njupt-wired-auto-login`，MIT，commit `d260db1e98e6fb1946b54f44cb6e62f147c2be00`，原版 SHA-256 `D6B41EF2C3B1256A389190FA7CB02615135F3C27AD5241070256888B2A8F39CD`）
- 参照源码：`provenance/upari-74ae25c36187/njupt-portal`（`Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-`，MIT，commit `74ae25c361875c45ca6969644eb7318e6bbaa1ef`）
- 实机只读核验：2026-12-29 通过绑定有线源 IP `10.130.229.8` 直接请求同源 `http://10.10.244.11:801/eportal/portal/page/loadConfig` 与 `online_list`（未注销、未登录、未断网）。

---

## 1. 实机发现的关键根因（补充旧 v4 草稿盲区）

### 1.1 FlClash TUN（`Meta Tunnel`）劫持默认路由
实机路由表核查结果：
- `0.0.0.0/0 -> 28.0.0.2`（`FlClash`，Metric `0`）优先级高于 `0.0.0.0/0 -> 10.130.255.254`（`以太网`，InterfaceMetric `25`）；
- `以太网` 仅持有 `10.130.192.0/18` 直连路由，**没有**覆盖 `10.10.244.11` 的路由；
- 因此：
  1. 原版 `_local_ip("10.10.244.11", 801)` 返回 **`28.0.0.1`**（FlClash TUN 地址），而非真实有线校园网 IP `10.130.229.8`；
  2. 原版 `_no_proxy_opener()` 仅禁用 HTTP 代理（`ProxyHandler({})`），**无法绕过 TUN 虚拟网卡**；未绑定源 IP 请求 `http://10.10.244.11:801/...` 被送入 FlClash TUN 后直接返回 `RemoteDisconnected('Remote end closed connection without response')`；
  3. 当显式绑定源 IP `source_address=("10.130.229.8", 0)` 后，即使 FlClash TUN 保持开启，Python `urllib` 请求 `http://10.10.244.11:801/eportal/portal/page/loadConfig` 立即返回 `HTTP 200` 与完整 JSONP 响应；
  4. Windows API `iphlpapi.GetIpAddrTable`（Python 标准库 `ctypes` 调用）可无子进程列出本机所有 IPv4 地址（实测返回 `['10.130.229.8', '26.235.75.55', '127.0.0.1', '169.254.83.107', '28.0.0.1']`），即便 `socket.getaddrinfo(socket.gethostname(), ...)` 在 TUN 开启时只返回 `['28.0.0.1']`。

结论：补丁中 `login()` 的局部辅助函数必须支持：
- 当网关为 `10.x.x.x` 内网地址且 `_local_ip(host, port)` 返回非 `10.x` IP（如 TUN `28.0.0.1`）时，仅从本机 IPv4 列表中筛选 `10.x.x.x` 候选地址（优先能用 `source_address=(candidate, 0)` TCP 连通 `(host, port)` 的地址）；找不到则 **fail-closed** 立即失败，不发送任何凭据；
- `loadConfig` 与 `login` 两次同源 HTTP(S) 请求均通过禁用代理且绑定 `source_address=(ip, 0)` 的 opener 发出（不开 TUN 时 `ip` 本就是有线 IP，同样正常；开 TUN 时直接走物理有线口，不改 Windows 路由表/hosts/FlClash 配置）。

### 1.2 实机 `loadConfig` 响应核验（2026-12-29 只读抓样）
请求地址：`http://10.10.244.11:801/eportal/portal/page/loadConfig`（`wlan_user_ip` 传 Base64 `MTAuMTMwLjIyOS44` 与明文 `10.130.229.8` 均返回相同成功响应）：
- JSONP 包装：`dr0001({...})`（服务端忽略请求中的 `callback=dr_cfg`，固定返回 `dr0001(...)`；现有 `strip_jsonp()` 已支持任意回调函数名）
- 关键顶层字段：`"code": 1`, `"msg": "加载页面设置信息成功!"`, `"data": { ... }`
- 关键 `data` 字段（均为实时动态获取，**禁止写死**）：
  - `"program_index": "PYeag41738164983"`（非空字符串）
  - `"page_index": "m0Q8D51738165129"`（非空字符串）
  - `"page_name": "宿舍有线"`
  - `"login_method": 1`
  - `"rcn": ""`（**实机确认为空字符串 `""`**：校验须要求键存在且类型为 `str`，允许 `""`，不得要求非空）
  - `"captcha_enable": 0`（整数 `0`）
  - `"en_md5": 0`（整数 `0`）
  - `"enable_r3": 0`（整数 `0`）

---

## 2. `loadConfig` 请求与 Fail-Closed 逐字段映射

| 项目 | 补丁取值/规则 | 来源 | 说明 |
|---|---|---|---|
| URL | 同源衍生：取 `_api_url(gateway)` 的 `scheme://host:port` + `/eportal/portal/page/loadConfig` | Upari `njupt-portal` L286 + 1656 `_api_url` | 与登录请求严格同源（本机为 `http://10.10.244.11:801/eportal/portal/page/loadConfig`）；不使用硬编码域名，避免走 FlClash Fake-IP |
| `program_index` | `""` | Upari L286 | 空串，由门户按终端 IP 返回匹配方案 |
| `wlan_vlan_id` | `"0"` | Upari L286 | 固定 `"0"` |
| `wlan_user_ip` | `base64(ip)`（ASCII，无换行） | Upari L286 `$(b64 "$ip")` | 与 Upari 源码一致，实机 HTTP 801 已验证返回 `code=1` |
| `wlan_user_ipv6` | `""` | Upari L286 | 空串 |
| `wlan_user_ssid` | `""` | Upari L286 | 有线为空串 |
| `wlan_user_areaid` | `""` | Upari L286 | 空串 |
| `wlan_ac_ip` | `""` | Upari L286 | 空串 |
| `wlan_ap_mac` | `"000000000000"` | Upari L286 | 与 Upari 一致 |
| `gw_id` | `"000000000000"` | Upari L286 | 与 Upari 一致 |
| `callback` | `"dr_cfg"` | Upari L286 | 与 Upari 一致；解析复用 1656 `strip_jsonp()` |
| `v` | `500..9999` 随机整数字符串 | Upari L81-83 `rand_num()` + L286 | Python 标准库 `random.randint(500, 9999)` |
| `lang` | `"zh"` | Upari L286 | 与 Upari 一致 |
| 请求头 | `User-Agent`: 同 `_PORTAL_USER_AGENT`；`Accept-Encoding: identity`；`Referer: <scheme>://<host>:<port>/` | Upari L31 + 1656 L253-257 | `User-Agent` 与登录参数 `user_agent` 严格同源同一常量 |
| 超时与通道 | `timeout`（默认 10s），禁用代理 + 绑定 `source_address=(ip, 0)` | 1656 L231 + 实机 TUN 诊断 | 失败不得退化到旧字段、不得继续发含密码请求 |

### `loadConfig` Fail-Closed 校验规则（任一失败均在发送含密码请求前中止）
1. 网络异常 / HTTP 非 200 / `strip_jsonp` 失败 / 顶层非 `dict` → 返回 `(False, "门户配置请求失败: ...")` 或 `"门户配置解析失败"`。
2. 顶层 `code`：排除 `bool`，仅接受 `1` 或 `"1"` → 否则返回 `(False, "门户配置异常: code=...")`。
3. 顶层 `data`：必须是 `dict` → 否则返回 `(False, "门户配置缺少 data 对象")`。
4. `data["program_index"]` 与 `data["page_index"]`：必须存在、类型为 `str`、且 `.strip()` 非空 → 否则 fail-closed。
5. `data["rcn"]`：必须存在且类型为 `str`（允许空字符串 `""`，符合实机响应 `"rcn":""`）→ 缺失或非 `str` 则 fail-closed。
6. `data["captcha_enable"]`、`data["en_md5"]`、`data["enable_r3"]`：
   - 三个键必须全部存在于 `data`；
   - 值不得为 `bool`（Python 中 `False == 0` 必须显式排除 `isinstance(val, bool)`）；
   - 值仅接受整数 `0` 或字符串 `"0"`；
   - 缺失、类型错误、或为非 0 值 → 立即 fail-closed 返回 `(False, "门户配置不支持当前明文模式: <field>=<val>")`，**绝不发送登录请求，绝不退化旧字段**。
7. **错误文案约束（防 supervisor 误判）**：所有 `loadConfig` / IP / MAC 失败文案中**严禁**出现 `账号`、`密码`、`运营商` 三个词（supervisor 规则把 `登录失败:` 后含这三词的输出直接判为 `credential_error` 立即永久暂停），也严禁包含完整 URL、查询串或凭据。

---

## 3. `login` 请求逐字段映射（Upari `login_plain_full`）

请求 URL：同 `_api_url(gateway)`（本机为 `http://10.10.244.11:801/eportal/portal/login`），使用与 `loadConfig` 相同的无代理且绑定 `source_address=(ip, 0)` 的 opener。查询参数用有序二元组列表传入 `urllib.parse.urlencode(params)`（以完整保留 Upari 的字段顺序及双 `lang` 参数）。

| 参数名 | 补丁取值 | 来源 | 说明 |
|---|---|---|---|
| `callback` | `"dr%d" % rand_num()` | Upari L353 + L81-83 | `500..9999` 随机回调名，1656 `strip_jsonp()` 兼容 |
| `login_method` | `"1"` | Upari L354 / 1656 L241 | 新版 ePortal 固定 `1` |
| `user_account` | `str(prefix or "") + username` | Upari L355 / 1656 L242 | 沿用现有 `,0,<学号><suffix>`，不写死 |
| `user_password` | `password` | Upari L356 / 1656 L243 | 来自 `.conf`，绝不打印/写日志 |
| `wlan_user_ip` | `ip`（已通过校园网 IP 检测） | Upari L357 / 1656 L244 | 真实有线 IP（如 `10.130.229.8`），不写死 |
| `wlan_user_ipv6` | `""` | Upari L358 / 1656 L245 | 空串 |
| `wlan_user_mac` | 归一化并校验后的 12 位小写 hex MAC | Upari L244-254, L359 + 1656 L246 | 由现有 `login(..., mac=...)` 传入，去 `:`/`-`/空白后小写，必须匹配 `^[0-9a-f]{12}$`，否则 fail-closed（`.conf` 中改为真实有线 MAC `345A60CC90E2`） |
| `wlan_vlan_id` | `"0"` | Upari L360 | 补齐 1656 缺失字段 |
| `wlan_ac_ip` | `""` | Upari L361 / 1656 L247 | 空串 |
| `wlan_ac_name` | `""` | Upari L362 / 1656 L248 | 空串 |
| `authex_enable` | `""` | Upari L363 | 补齐 1656 缺失字段 |
| `jsVersion` | `"4.5"` | Upari L364 | 从 1656 旧值 `4.1.3` 升级为 `4.5` |
| `terminal_type` | `"1"` | Upari L365 / 1656 L250 | PC 端固定 `1` |
| `lang`（第 1 处） | `"zh-cn"` | Upari L366 | 与 Upari `login_plain_full` 一致 |
| `user_agent` | `_PORTAL_USER_AGENT`（Upari L31 原串） | Upari L31, L367 | `"Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"`；与 HTTP 请求头 `User-Agent` 使用同一常量，不虚构 Chrome 143 |
| `enable_r3` | `"0"` | Upari L368 | 经 `loadConfig` 确认 `enable_r3==0` 后固定 `"0"` |
| `mac_type` | `"0"` | Upari L369 | 补齐 1656 缺失字段 |
| `rcn` | `loadConfig` 返回的 `data["rcn"]` | Upari L291, L370 | 动态读取（当前实机为 `""`），不写死 |
| `operate` | `"portal_login"` | Upari L371 | 补齐 1656 缺失字段 |
| `business_type` | `"1"` | Upari L372 | 补齐 1656 缺失字段 |
| `program_index` | `loadConfig` 返回的 `data["program_index"]` | Upari L289, L373 | 动态读取，不写死 |
| `page_index` | `loadConfig` 返回的 `data["page_index"]` | Upari L290, L374 | 动态读取，不写死 |
| `v` | `str(rand_num())` | Upari L81-83, L375 | `500..9999` 随机整数 |
| `lang`（第 2 处） | `"zh"` | Upari L376 | 保留 Upari `login_plain_full` 尾部 `lang=zh` |

### 明确不包含的旧字段
严禁发送任何旧版表单字段：`DDDDD`、`upass`、`R1`、`R2`、`R3`、`R6`、`para`、`0MKKey`、`buttonClicked`、`err_flag`、`err_msg`。

### 请求头与响应判定
- 请求头：`User-Agent: _PORTAL_USER_AGENT`（与 query 参数 `user_agent` 完全一致）、`Accept-Encoding: identity`、`Referer: <scheme>://<host>:<port>/`（沿用 1656 L253-257，保留实际 scheme 如 `http`/`https`）。
- 响应判定：完全沿用 1656 L267-283：
  - `obj.get("result") in (1, "1", "ok", True)` → `(True, "登录成功（新版 ePortal）")`
  - `str(ret) == "2" or "已经在线" in msg` → `(True, "终端 IP 已在线")`（在 supervisor 模式下仍须经过 `--test` 退出 0 复检才算成功）
  - 其余 → `(False, "登录失败: %s" % (msg or ("ret_code=%s" % ret)))`
- 异常脱敏：完全沿用 1656 `_safe_err(exc)`，不修改。

---

## 4. 改动边界声明

- 仅修改 `njupt-wired-auto-login/njupt_autologin.py` 中的 `login()`、其紧邻的局部私有辅助函数/常量及必要标准库导入（`base64`, `ctypes`, `http.client`, `random`, `struct`）。
- **不修改** `decode`、`strip_jsonp`、`load_conf`、`_no_proxy_opener`、`_gateway_hostport`、`_socket_reachable`、`_ping`、`_link_up`、`_is_captive`、`probe_network`、`gateway_reachable`、`_safe_err`、`_api_url`、`_local_ip`、`in_quiet`、`main` 的 CLI/输出格式/退出码。
- **不修改** `njupt-wired-auto-login` 中其余 47 个上游文件。
- **不修改** `ops/NjuptAutoLoginSupervisor.ps1` 及运维安装/卸载/复位脚本（原 17 项 supervisor 夹具必须继续全部通过）。
