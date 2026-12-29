# Plan：南邮台式机有线校园网自动重认证（反手搓）— v3

- 日期：2026-12-29
- 状态：**v3 已获无上下文独立审核 APPROVE（仅批准进入实现与验证；T2a/T2b 仍为硬闸门，不等同于生产已验证）**
- 静态/离线 QA：**STATIC_QA_PASS**（独立 QA，2026-12-29；仅静态/离线，联网与端到端待用户归来后执行）
- 范围：仅这台**纯有线台式机**的“48 小时会话到期后需要重新登录”
- 修订记录：v1 → 独立审核 CHANGES_REQUESTED → v2 → 独立复审 CHANGES_REQUESTED → v3（见 §10）

## 1. 背景与已证实事实

- 台式机：Realtek PCIe 5GbE 有线网卡，MAC `34-5A-60-CC-90-E2`，IP `10.130.229.8`，无 WLAN 接口；无线专用无感认证不适用。
- 门户：Dr.COM 新版 ePortal，`p.njupt.edu.cn` / `10.10.244.11`，方案“宿舍有线”，`login_method=1`，`en_md5=0`，`captcha_enable=0`，`program_index=PYeag41738164983`，`page_index=m0Q8D51738165129`，当前 `user_account` 形如 `1225****@njxy`（学号在本 Plan 中脱敏，真实值仅存于本地上游配置）。
- 掉线原因：门户单次有线会话约 48 小时到期。实测本机 `12-27 12:15:59 → 12-29 12:15:00`（`47h59m01s`）；12 月 22 条会话集中在 `47.98h` 结束。Windows 事件日志无网卡掉线/DHCP 重租/休眠，是认证层到期。
- 之前探索阶段手写的 `njupt-net-keepalive` 实验脚本违反反手搓规则：**任务与进程已经停止/注销，不作为交付，也不会恢复**。v2 起不再使用任何它的代码或 DPAPI 凭据；相关目录/文件在交付前删除。

## 2. 目标与可测试的验收标准

**目标**：登录 Windows 后自动使用成熟开源项目；有线链路正常但门户会话到期时，在约定时延内自动重新认证，无需人工点登录页。

**非目标**：不改学校网络配置；不处理无线/无感认证；不共享/多拨/代理；不读取密码管理器；不重写 Dr.COM 协议。

验收标准：
1. **反手搓**：认证/探测 100% 来自 GitHub 现成 MIT 项目原版，自写代码仅限明确声明的“非认证调度外壳”（§4.1，只做进程调度、重试策略、日志、调用上游自带 `--test` 验收），**不得含 socket/HTTP/URL/协议参数/账号密码处理**。
2. **可用性**：在**仍是原版**的上游 `--once` 上，受控注销后能识别未认证并成功重登；以门户新 `online_time` + 独立外网请求成功为准。
3. **在线不乱登录**：在线期间每个周期实际运行，但不改变 `online_time`。
4. **无人值守**：AtLogOn 后自动；Limited 当前用户；每 1 分钟触发；单实例；会话到期后自动恢复。
5. **安全**：密码不出现在任务命令行/XML、日志、交付物、聊天/Plan 中；配置文件仅当前用户可读（ACL 只是缓解，管理员/SYSTEM/同用户恶意程序不保证隔离）。
6. **可维护/可回滚**：固定来源（完整 SHA+哈希）、配置、任务定义、QA 记录、卸载/恢复步骤。

## 3. GitHub 候选评估

| 仓库 | 许可/热度/更新 | 适配性 |
|---|---|---|
| [`1656140175/njupt-wired-auto-login`](https://github.com/1656140175/njupt-wired-auto-login) | MIT，2026-11-26，专为南邮宿舍**有线** + Windows 本地 / 树莓派 | **唯一明确同时覆盖 Windows 与有线**的近期项目。但 0 star、较新、非“成熟依赖”；其 selftest 只测树莓派/`portal.py` mock，**没有测 Windows `njupt_autologin.py`** → 只能作为“唯一值得实测的候选”，不能当已验证质量 |
| [`Leisure066/NJUPT-Net-KeepAlive`](https://github.com/Leisure066/NJUPT-Net-KeepAlive) | MIT，9 stars，2026-12-23，PowerShell 质量较高 | README 1.4.3 明说 **只按无线网卡工作，没有有线认证分支** → 不适用 |
| [`s235784/NJUPT_AutoLogin`](https://github.com/s235784/NJUPT_AutoLogin) | Apache-2.0，71 stars，2026-11-10 | bash/curl（OpenWrt/macOS/Linux/RouterOS）；本机无 WSL/Git Bash → 不直接适用 |
| [`Glucy-2/NJUPT-AutoLogin`](https://github.com/Glucy-2/NJUPT-AutoLogin) | GPL-3.0，3 stars，2026-11-15 | README 已标弃用，源码仍走旧 `ACSetting` 接口（2026-11 后失效）→ 不适用 |
| [`Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-`](https://github.com/Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-) | OpenWrt sh，依赖 `uci` | 其 `plaintext_full` 字段曾在实机刷新门户会话成功，可作协议参考；本机不能直接运行 → 不作交付 |

**GitHub 搜索范围内没有更合适且可直接在 Windows 有线运行的现成项目。** 若后续审核/QA 认为该上游不达标，则停止并汇报，不手写替代。

### 3.1 固定来源（来自 GitHub API `commits/main`）

- 仓库：`1656140175/njupt-wired-auto-login`
- commit：`d260db1e98e6fb1946b54f44cb6e62f147c2be00`（2026-11-26T13:40:32Z，“完善有线认证、离线 DHCP 与部署恢复工具”）
- 本次 zipball SHA-256：`565d269bfed832dabedfc94a9bb899bf1a114bf845f50ea5a9cb90ec7d4d9e55`
- `njupt_autologin.py` SHA-256：`D6B41EF2C3B1256A389190FA7CB02615135F3C27AD5241070256888B2A8F39CD`
- 保留 `LICENSE`/README/commit 记录；交付不打包实际 `.conf`、缓存、`.pyc`、树莓派脚本。

## 4. 技术方案

### 4.1 两个组件（边界清晰）

**A. 上游认证程序（原版，不改一行）**
- `njupt_autologin.py` 的公开 CLI `--once`（README 已文档化）负责三态探测 + 需要时登录。
- 不改 `probe_network()`/`login()`/任何字段；不用上游 `--watch`（原因：在线后只 ping 网关，不探测外网，发现不了 48h 会话到期）。
- 不用上游 `selftest.py` 作为 Windows 质量证据。

**B. 非认证调度外壳（本次唯一自写代码，明确声明，按生产代码逐行审阅+夹具测试，不称成熟调度库）**
- 文件名 `ops/NjuptAutoLoginSupervisor.ps1`（PowerShell 5.1，只用 .NET BCL/系统进程），**验证后**才由计划任务调用。
- **硬边界**：不读取 `.conf` 或任何凭据；不含 `Invoke-WebRequest`/`Invoke-RestMethod`/socket/HTTP 客户端；不构造 URL、不引入门户字段、不解析门户 JSON、不发网络请求。唯一子进程是官方 Python 运行**上游原版**脚本（`--once` 与后续复检 `--test`）。代码若出现任何认证/网络逻辑 → 立刻超出本组件边界，停并回 Plan 重审。
- 行为：
  1. 只读自己的 `supervisor-state.json`（无密码）判断 cooldown/暂停。状态文件缺失=首次；存在但损坏/不可解析 → **fail-closed**：立即设 `paused=true`、写日志、等待人工处理（不得当作首次静默清零/无限重试）。
  2. **启动前**先原子持久化 `inflight` 标记与时间戳；完成后再原子写结果。若下次启动发现上次 `inflight` 未闭合（进程被杀/被 Task Scheduler 结束/状态写入中断），**把上一次按失败计数**进入同样冷却，绝不丢计数。
  3. 用官方 `python.exe -X utf8 -u` 跑上游原版 `--once`，子进程设 `PYTHONUTF8=1`、`PYTHONIOENCODING=utf-8`；`ProcessStartInfo` 的 stdout/stderr 解码与日志写入均固定 UTF-8（无 BOM），异步读取两路防管道阻塞。`--once` 超时 **75s**，超时杀进程树（含 ping 子进程），非零退出、启动失败、解码失败均按失败处理。
  4. **中文文本契约**只匹配已核对的上游真实输出（`njupt_autologin.py` L361–366、L387、L389–397）：`探测: 在线`、`探测: 链路通·未认证`、`探测: 离线`、`尝试登录 `、`登录: 登录成功`、`登录: 终端 IP 已在线`、`登录: 登录失败:`、`账号或运营商错误，停止重试；请检查 suffix 配置`（以及失败 `msg` 含 `账号`/`密码`/`运营商`）。Plan 的归类名不是字面量；若实际编码/字串不匹配 → 不得判成功，按“未知/无法解析”计入失败并冷却。QA 须用真实 T1/T2 输出做中文/遮罩/解析夹具测试。
  5. **成功只认两种**：(a) 上游输出明确 `探测: 在线`（清零计数/nextEligibleAt）或 (b) 上游输出 `登录: 登录成功` / `登录: 终端 IP 已在线` 后，立即调用上游自带 `--test`（`-X utf8 -u`，超时 **30s**，退出码 0=在线），复检通过才成功并清零。总最坏时长 75+30=105s + 日志落盘 ≤120s，Task Scheduler `ExecutionTimeLimit`=3 分钟，`MultipleInstances=IgnoreNew`。`--test` 超时/非 0/被 kill → 本轮按失败。
  6. **失败策略（有界且覆盖异常）**：只有明确的 `探测: 离线`（链路断）或静默提示不计数、也不清零；**登录失败、复检失败、超时、启动失败、非零退出、未知/无法解析输出、上次 inflight 未闭合、状态损坏** 全部计为失败（状态损坏直接 paused）。连续失败计数、`lastFailureAt`、`nextEligibleAt` 跨分钟持久化：第 1 次失败后冷却 **5 分钟**，第 2 次后 **30 分钟**，第 3 次后 `paused=true` 停止自动尝试（写 `AUTO_LOGIN_PAUSED.txt`）；任何成功清零。账号/密码/运营商类错误（上游真实字串）立即 `paused=true`。人工处理后删除 state 文件才恢复（删除是人工复位，不是自动修复）。
  7. 每轮写一行摘要到 `ops/supervisor.log`（时间、决定、退出码/耗时、是否超时、失败数、nextEligibleAt）；保留上游 stdout 用于诊断，正则把 `尝试登录 <账号>` 遮成 `尝试登录 ***`（上游自己已 `_safe_err` 脱敏 URL）；日志 >2MB 轮转保留 2 份并设当前用户 ACL。日志与 `.conf` 限权，保留期如上。
  8. 不写死任何账号/密码，不挑选上游输出中的 URL 去访问，不与门户直接交互。若需要任何网络/认证逻辑 → 停。
- 注：这个外壳是审核认可的“非认证编排必需的适配”，但仍是我们自己新增的代码；不因它是 PowerShell 就视为成熟库。审核/QA 必须像审生产代码一样审/测它。

### 4.2 配置（按上游 README 由用户本人填）

- **不再使用旧手写脚本的 DPAPI 凭据迁移**（审核 P1-1）：删除之前由旧 DPAPI 值生成的 `njupt_autologin.conf`，从 `njupt_autologin.conf.example` 复制一份新的。
- 由**用户本人直接**按上游 README 编辑 `njupt_autologin.conf`（可在记事本里填 `pass=`；非敏感字段 `user=`/`suffix=@njxy` 可按门户已知值预填）。上游设计是本地明文存储；已向用户说明这是从 DPAPI 到上游明文设计的降级，且上游 `login()` 经内网 **HTTP 801 明文 query string** 发送密码（README 已知）。若用户不接受此权衡则停止。
- 计划要求的上游配置值：`user=<学号>`、`suffix=@njxy`、`gateway=http://10.10.244.11:801/eportal/portal/login`、`prefix=,0,`、`mac=000000000000`、**`attempts=1`**（重试策略由外壳统一控制，避免上游内重试+每分钟触发造成风暴）、`interval=900`（`--once` 不用）、`attempt_delay=6`、`quiet_start=00:00`、`quiet_end=06:00`。
- 若审核/QA 认为必须沿用上游默认 `attempts=3`，则不要外壳，改用更保守调度；但本方案统一 `attempts=1`。

### 4.3 运行环境（去掉 DSH Python 依赖，审核 P1-2）

- 从官方 python.org 下载 Windows 64-bit CPython 3.12.x 安装器，做**每用户安装**到固定路径（如 `%LOCALAPPDATA%\Programs\Python\Python312`），记录安装器版本/哈希/路径。
- 计划任务/外壳/上游均显式使用该绝对路径的 `python.exe`；**不用** `C:\Users\...\.dsh\...\dependencies\python`。
- 上游仅用 Python 标准库（`argparse/json/os/re/socket/subprocess/sys/time/urllib`），无 pip 依赖。
- 若官方安装器下载/安装失败，停在上线门外并报告；不借用 DSH 运行时冒充生产依赖。

### 4.4 调度（Windows Task Scheduler，仅配置）

- 任务名：`NJUPT-Wired-AutoLogin`（与旧手写任务 `NJUPT-NetKeepAlive` 明确区分）。
- 触发：当前用户 AtLogOn；重复每 1 分钟（indefinite）；任务设置 `MultipleInstances=IgnoreNew`、`ExecutionTimeLimit` = **3 分钟**（覆盖 §4.1 的 `--once` 75s + `--test` 30s + 日志落盘 ≤180s）、`AllowStartIfOnBatteries`/`DontStopIfGoingOnBatteries`、`StartWhenAvailable`。
- 动作：`powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "...\ops\NjuptAutoLoginSupervisor.ps1"`；工作目录 `ops`。
- 主体：当前用户、`LogonType=Interactive`、`RunLevel=Limited`（不提权）；不注册上游 `njupt_autologin_autostart.bat`；不注册上游 `watch`。
- 调度参数与状态文件不包含密码。
- 恢复时延目标：到期后最晚 60s 触发 + 上游探测/登录时间（正常约 10–20s；`--once` 超时 75s、`--test` 超时 30s）→ **目标 ≤120s**（超时/异常不保证，受退避约束）；不承诺 48h 精确到秒。

## 5. 安全与隐私（修正表述）

- 密码只放在用户按上游 README 填写的 `njupt_autologin.conf`（本地明文，`.gitignore` 忽略），并设 `icacls` ACL 仅当前用户/SYSTEM/Administrators。**ACL 只是缓解，不防管理员/SYSTEM/同用户恶意程序**。
- 密码**必然会**进入 Python 进程内存和上游发出的内网 HTTP 查询串（上游协议设计）；因此 T5 的安全判据是「**任务命令行、任务 XML、日志、Plan、交付物、聊天中不含密码**」，不宣称内存/请求中不含密码。
- 上游会把登录账号打印到 stdout（`尝试登录 <账号>`）；外壳日志会遮成 `***`；日志 ACL 限权、轮转、保留期（≤2 份）。
- 旧手写 `njupt-net-keepalive` 目录、其 `credential.dpapi`、`njupt-net-keepalive-src` 临时参考文件及之前由 DPAPI 迁移写出的 `.conf` 全部删除（交付前逐项检查）。
- 不做账号共享/多拨/代理绕过；不改 hosts/网络。

## 6. 测试/质检计划（独立 QA AI 执行，必须实测）

- **T0 来源/反手搓**：核对 zip/commit/`njupt_autologin.py` SHA-256 与 §3.1 一致；`njupt_autologin.py` 与 pin 完全一致（diff 为空）；许可/LICENSE 在；**逐行审查外壳**：无 socket/http/url/密码/portal 参数/网络 API，只有子进程调度、文本分类、状态、日志、调用上游 `--test`；配置与模板差异只有 §4.2 列出的键。QA 对外壳做夹具单测，不因它是“胶水”就免测。
- **T1 原版在线探测**：官方 Python 跑 `njupt_autologin.py --test` → 输出 `在线`、退出 0；同时作为 UTF-8 解码夹具。
- **T2a 原版可用性硬闸门（在注册常驻任务之前）**：记录旧 online_time → 门户正常注销（经服务端 online_list 确认已无本机会话）→ 用官方 Python 跑**原版 `--once` 不经外壳**；必须观察到真实的 `探测: 链路通·未认证`/`尝试登录`/`登录成功`（或“终端 IP 已在线”再由 `--test` 退出 0），随后门户显示**新** online_time 且独立 `curl --noproxy "*" http://connect.rom.miui.com/generate_204` 得 204。记录恢复耗时。**若 T2a 原版 `--once` 失败：停止，不注册常驻任务、不向用户称可用、不自己补字段；仅汇报/找现成修复。**
- **T2b 整交付端到端硬闸门（T2a 通过后、交付前）**：先临时注册计划任务；**再次**正常注销并确认服务端会话消失；**不手动运行原版或外壳**，只等 Task Scheduler 触发 supervisor；验证 supervisor.log 捕获真实 `探测: 链路通·未认证`→`尝试登录`→`登录: 登录成功`（或终端已在线的真回复经 `--test` 退出 0）→状态 `failures=0/nextEligibleAt=null`；门户显示**新** online_time、独立外网 204；记录真实恢复耗时。**T2b 通过前不得交付/启用。**
- **T3 在线幂等（T2b 后）**：至少连续 3 个整分钟运行；`ops/supervisor.log` 有 3 条实际运行摘要且为 `online`；`online_time` 不变；无登录请求。
- **T4 计划任务**：`Get-ScheduledTask`/Export XML 核对触发器(每分钟)、AtLogOn、主体 Limited/Interactive、`IgnoreNew`、ExecutionTimeLimit/超时设置、动作指向官方 Python/外壳；手动 `Start-ScheduledTask` 后 supervisor.log 新增一条；**LastTaskResult=0 只证明进程结束，不证明登录成功**（上游 `--once` 失败也退出 0 已确认）。
- **T5 安全/日志**：grep 任务 XML、supervisor.log、交付物、本 Plan：无密码、无完整学号（遮罩生效）；检查 ACL；旧任务/进程/目录/DPAPI/旧 conf 已清除；日志轮转/无完整请求 URL；记录日志保留两份。
- **T6 失败策略/回滚（脱敏夹具/模拟，禁止用真实账号发错密码做线上测试）**：单测覆盖正常登录失败、复检失败/timeout、`--once` 超时、启动失败、非零退出、未知/无法解析输出、`--test` 超时/非0、**上次 inflight 未闭合**、**state 损坏→paused**、第1/2次冷却、第3次 paused、成功清零、`账号或密码错误`立即 paused；验证跨进程持久与未知结果永不判成功。删除任务+state 后手动浏览器可登录恢复；检查没有改网络配置。
- **T7 运行条件（用户同意后实测，结果如实记录）**：T7a **一次真实重启 → 登录 Windows → ≤2 分钟内 supervisor.log 出现自动运行**；T7b 睡眠跨过至少一个触发分钟再唤醒 → 验证 `StartWhenAvailable`/下一次调度实际运行；无法做（如用户不在场）则明确记未实测及风险，不能用“触发器存在”冒充通过。T7c 自然 48h 到期后的**无人启动**恢复是上线后现场观察项：观察到之前只能称“受控注销测试通过”，不能称 48h 已验收；须向用户明确列为未验收风险。
- **最终交付门槛**：T0/T1/T2a/T2b/T3/T4/T5/T6 必须通过；T7a/T7b 尽量实测，未实测须用户接受；T7c 作为上线后观察项明确标注。

## 7. 分工与流程

1. **Lead（我）**：调查、Plan 作者、最终集成/汇报；不私自补认证代码；不绕过审核。
2. **独立 Plan Reviewer（已完成 v1 审核，结果 CHANGES_REQUESTED）**：无上下文独立 AI；已指出 P0-1/2/3、P1-1/2、P2，本 v2 逐条回应，需复审。
3. **Developer（上下文隔离 AI，复审通过后）**：落地固定源/官方 Python 安装/配置指引/非认证外壳/计划任务；改动范围事先列明；不得改 `njupt_autologin.py`；如需改该文件 → 回退 Plan 重审。
4. **QA（与 Developer 独立的 AI）**：按 §6 实际测试并对上游哈希/ diff 负责；不能只采信 Dev 或 Lead 自述。
5. **Lead 终审**：QA 通过后才报告完成；不通过不启用不交付。

## 8. 回滚

- 停用/注销任务 `NJUPT-Wired-AutoLogin`；可保留日志，删除 state 恢复；手动登录门户 `p.njupt.edu.cn`。
- 删除整个交付目录（含 `.conf`/日志）后即完全回到之前；不改注册表网络/PATH/网卡。
- 旧手写实验方案永久废弃，不重新启用。

## 9. 用户已显式提出的规则（必须一直遵守）

1. 禁止从零手搓轮子，优先 GitHub/社区/成熟开源 MIT 可商用；
2. 先 Plan，交无上下文独立 AI 审核，手搓痕迹返工；
3. 代码写完再复检，确认全用成熟框架/库，无裸写；
4. 多 AI 分工：一开发，一专职 QA 互校；
5. 生产级可维护，拒绝仅临时跑通、后期 bug 多。

## 10. 审核与返工记录

**v1 审核：CHANGES_REQUESTED**（独立 `plan-reviewer`，无上下文）。已逐条纳入：

| 审核意见 | v2 处理 |
|---|---|
| P0-1 `--once` 失败也退出 0，不能拿 LastTaskResult 判成功 | §6 T2 用门户新 online_time + 独立外网；§6 T4 仅证明启动；§4.1.4 上游成功后用其 `--test` 复检，T3 需 supervisor.log 实际运行记录 |
| P0-2 T2 未标硬闸门 | §6 T2 标“硬闸门，先于注册任何常驻任务；失败即停不补字段”；§7 Lead/QA 均不得越线 |
| P0-3 缺少有界失败策略/重叠/假阳性风控 | §4.1.5 明确 attempts=1、IgnoreNew、三次失败上限、5/30min 冷却后暂停、账号错误立即暂停/人工恢复、离线不计数；§4.1 外壳边界声明；§6 T6 脱敏测试；§6 T2 是真实判定 |
| P1-1 旧 DPAPI 迁移是手搓辅助代码/安全表述不准 | §4.2 删除 DPAPI 迁移、由用户按上游 README 直接填 `.conf`；§5 承认明文+HTTP 查询串+内存含密码的降级，只承诺日志/任务/交付物不含密码；ACL 不绝对；日志遮账号/限权/轮转 |
| P1-2 依赖 DSH Python 不生产 | §4.3 官方 python.org CPython 每用户安装固定路径 + 哈希；不再借 DSH 运行时 |
| P2 来源 SHA 不完整/selftest 不能证明 | §3.1 完整 SHA+zip/文件哈希；§3/§4.1 明确 selftest 未测 Windows；§3 注明上限“唯一值得实测候选”非成熟依赖 |
| 审核指出 watch 缺陷/所选 `--once` 方案方向可行 | §4.1 明确原版 `--once` + 系统调度，不改 watch/login；继续 |
| 审核指出上游 `--test`/`login` 目前都只在线态测过 | §6 T2 离线硬闸门；§6 T7 自然到期现场验收，否则列为未验收风险 |

**v2 复审：CHANGES_REQUESTED**（同一独立 `plan-reviewer`，仍为无上下文审核；认可“不改上游认证代码 + 边界明确的非认证调度外壳”的方向）。v3 处理：

| v2 审核意见 | v3 处理 |
|---|---|
| C-1（P0）异常/超时/启动失败/未知输出/状态损坏未定义计数与冷却，可能无限重启；复检也要设超时；缓冲导致超时无日志；计数需持久且进程被杀不丢 | §4.1.3–6：`--once` 75s、`--test` 30s 各设超时并杀进程树；`-X utf8 -u` + `PYTHONUTF8/PYTHONIOENCODING` 异步读两路；只有“明确在线”或“登录成功 + `--test` 退出0”算成功；其余 unknown/timeout/launch fail/非零退出/解码失败/上次 inflight 未闭合全部算失败并同一冷却；state 损坏→paused；启动前原子写 inflight、完成后写结果跨分钟持久；`探测: 离线` 不计数也不清零；总最坏 105s+log<180s ExecutionTimeLimit、IgnoreNew |
| C-2（P0）T2 只测原版，没测将要上线 supervisor 的真实离线路径 | §6 拆 T2a（原版硬闸门）与 **T2b 整交付端到端硬闸门**：临时注册任务后再次注销、不手动跑任何程序、等调度触发 supervisor，验证其捕获真实输出/复检/状态/日志/新会话/独立204；T2b 前不交付 |
| C-3（P1）文本契约用了归类名不是真实输出；编码需明确；不匹配要 fail closed | §4.1.4 列真实上游 source 行 L361–366/L387/L389–397 的字串与稳定子串；中文/遮罩/解析均用真实 T1/T2 输出夹具；不匹配按未知失败冷却 |
| C-4（P1）Plan 化学号自相矛盾；T7 不足以证明无人值守 | 本 v3 把 §1 账号脱敏为 `1225****@njxy`（T5 grep 含 Plan 无完整学号）；§6 T7 分 T7a 真实重启→登录→自动运行、T7b 睡眠跨触发→唤醒运行、T7c 自然 48h 上线后观察；不能用“触发器存在”代替 |
| 审核认可的三次上限/5+30min 冷却/attempts=1/官方 Python/来源哈希 | 保持，并按 C-1 补齐异常分支；QA 的失败策略脱敏夹具测试同步扩充（§6 T6） |
