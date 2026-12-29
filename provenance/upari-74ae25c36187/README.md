# NJUPT 校园网自动认证（OpenWrt / LuCI）

南京邮电大学校园网门户（Dr.COM eportal）自动认证插件。装到路由器上以后，由路由器负责认证，
认证成功整个局域网都能上网；掉线自动重连，重启自动恢复，还带一个和 OpenWrt 服务页面风格一致的 LuCI 管理界面。

> 🤖 **想让 AI 帮你装？** 把 [AI_INSTALL.md](AI_INSTALL.md) 这份文档丢给你的 AI 助手（ChatGPT / Claude / Codex 等），
> 它会引导你提供学号密码，然后自动完成安装、配置、验证和排错。

> 适合宿舍有线 / 校园网 WiFi 场景。当前实现针对**南邮门户**，其他学校若也是 Dr.COM eportal，
> 改一下 `portal_host` 和认证方式顺序即可尝试使用。

## 功能

- **自动认证**：开机自启，掉线后自动重新登录，无需人工干预
- **LuCI 管理页面**：`服务 → 校园网自动认证`
  - 运行状态：服务状态、在线状态、当前账号、WAN 口 IP、门户记录的会话（账号 / MAC / 上线时间 / 已在线时长）
  - 配置账号、密码、运营商（中国移动 / 中国电信 / 校园网）
  - 一键「**保存并重新认证**」：自动注销旧会话并用新账号登录（换号、改密码时不会卡在"终端已在线"）
  - 立即认证 / 注销并暂停自动认证 / 恢复认证 / 重启服务 / 查看认证日志
- **多方式自适应**：按顺序尝试 4 种认证请求格式，任一条成功即停，门户升级后大概率仍可用
- **失败退避**：连续失败 3 次自动放慢到 5 分钟一次，避免密码填错把账号锁掉
- **代理友好**：与 OpenClash 等透明代理共存（门户属私网地址，直连；并用固定 IP 连接、不依赖 DNS）
- **夜间关闭**：可选在指定时段（默认 23:30–07:00）和星期（默认周日–周四）暂停认证，避免半夜反复请求

## 环境要求

- OpenWrt 21.02 及以上（含 Kwrt、ImmortalWrt 等衍生固件），LuCI 使用 JS 视图的新版界面
- 依赖：`curl`、`luci-base`（安装时 opkg 会自动拉取）
- 路由器 WAN 口接校园网（DHCP 获取 10.x 地址），由路由器认证、内网共享

## 安装

### 方式一：一行命令（推荐）

在路由器 SSH 里执行：

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-/main/install.sh)"
```

> 如果你是 fork 或改了仓库名：`REPO=你的用户名/你的仓库名 sh install.sh`

### 方式二：安装 .ipk

从本仓库 `dist/` 目录（或 Releases 页面）下载，然后：

```sh
opkg install luci-app-njupt-portal_1.0.1-1_all.ipk
```

### 方式三：从源码编译（OpenWrt SDK / 固件源码）

把 `luci-app-njupt-portal` 目录放到 `package/` 下，或作为 feed：

```sh
echo "src-git njuptportal https://github.com/Upari/NJUPT-Campus-Network-Auto-Login-Openwrt-.git" >> feeds.conf.default
./scripts/feeds update njuptportal && ./scripts/feeds install luci-app-njupt-portal
make menuconfig      # LuCI → Applications → luci-app-njupt-portal
make package/luci-app-njupt-portal/compile V=s
```

## 配置

装好后打开 **服务 → 校园网自动认证**：

| 字段 | 说明 |
| --- | --- |
| 账号 | 学号，例如 `B23000000` |
| 密码 | 校园网密码（含 `@` 等特殊字符没问题） |
| 运营商 | 中国移动 `@cmcc` / 中国电信 `@njxy` / 校园网（不带后缀） |
| 在线检测间隔 | 默认 30 秒，越小掉线恢复越快 |
| 失败退避时间 | 默认 300 秒 |

改完点「**保存并重新认证**」，它会自动注销旧会话并用新账号登录。
（表单底部的「保存并应用」只保存配置，认证交给守护进程在下次掉线时完成。）

### 夜间关闭

默认关闭，在 LuCI 页面的「**夜间关闭**」标签页里按需开启：

| 选项 | 默认 | 说明 |
| --- | --- | --- |
| 启用夜间关闭 | 关 | 总开关 |
| 开始 / 结束时间 | 23:30 / 07:00 | 支持跨午夜（例：01:00–06:00） |
| 生效的星期 | 周日–周四 | 勾选框可选任意组合 |
| 进入夜间时主动注销 | 关 | 开启后进入时段会注销会话、网络真正断开；关闭则只暂停认证，已连着的设备不受影响 |

跨午夜的判断按**窗口开始那天**的星期算：勾了周四，就是从周四 23:30 一直关到周五 07:00。

命令行随时可查当前状态：`/usr/sbin/njupt-portal night`

命令行等价操作：

```sh
vi /etc/config/njupt          # 也可以直接编辑配置
/usr/sbin/njupt-portal status    # 查看在线状态与门户记录的会话
/usr/sbin/njupt-portal relogin   # 注销后用当前配置重新认证
/usr/sbin/njupt-portal login     # 立刻认证一次（打印门户原始返回）
/usr/sbin/njupt-portal pause     # 注销并暂停本服务的自动认证
/usr/sbin/njupt-portal resume    # 恢复自动认证，已在线时不重复登录
logread | grep 'njupt-portal:'   # 查看运行日志
```

“注销”会先保存暂停状态，再尝试注销会话。暂停只约束本服务，其他终端仍可能自行认证。页面随后显示“恢复认证”，点击即可取消暂停。注销会影响共享同一出口的设备。

配置项说明（`/etc/config/njupt`）：

```
config portal 'main'
	option enabled '1'              # 总开关
	option username 'CHANGE_ME'     # 学号
	option password 'CHANGE_ME'     # 密码
	option carrier 'cmcc'           # cmcc / njxy / none
	option portal_host 'p.njupt.edu.cn'
	option portal_ip '10.10.244.11' # 固定门户 IP 直连, 不走 DNS; 失效时自动退回域名
	option check_interval '30'      # 在线检测间隔(秒)
	option fail_interval '300'      # 连续失败后的退避(秒)
	option methods 'plaintext_full,encrypted,plaintext_min,acsetting'
	option night_enable '0'         # 夜间是否暂停认证
	option night_start '23:30'      # 夜间开始(支持跨午夜)
	option night_end '07:00'        # 夜间结束
	list   night_days '0'           # 生效星期: 0=周日 … 6=周六(默认 0-4)
	option night_logout '0'         # 进入夜间时是否主动注销
```

## 工作原理

门户是 Dr.COM eportal，认证本质是一条 GET 请求，门户根据**请求来源 IP** 判断要认证哪台终端，
所以脚本在路由器上运行，认证的就是路由器 WAN 口地址，内网设备随之共享这条认证。

脚本会先请求 `page/loadConfig` 拿到 `program_index / page_index / rcn`，然后按以下顺序尝试：

| 顺序 | 方式 | 说明 |
| --- | --- | --- |
| 1 | `plaintext_full` | 明文全字段（`page_data_encrypt=0` 时门户走这条，南邮当前就是它） |
| 2 | `encrypted` | 参数按"WAN IP 逐字节异或"加密后再传（`encrypt=1`） |
| 3 | `plaintext_min` | 明文精简字段（早期版本客户端常用） |
| 4 | `acsetting` | 经典 Dr.COM 表单接口 `/eportal/?c=ACSetting&a=Login` |

门户接受认证后，登录命令或守护进程会复查网络。`njupt-portal selftest` 可以用公开抓包样本
校验异或加密实现是否正确。

## 与代理共存

开着 Clash / OpenClash（含 DNS 代理）也能正常认证：

1. 门户在 `10.0.0.0/8`，需确保代理配置将门户域名与该网段直连；
2. 设置 `portal_ip` 后，四种认证方式统一通过 `req()` 使用 `curl --resolve` 连接门户，首次请求不依赖 DNS；
3. 万一门户 IP 变更，脚本会自动退回按域名解析。

代理配置需在最终代理规则之前加入门户域名和校内网段的直连规则，并使用规则模式：

```yaml
rules:
  - DOMAIN,p.njupt.edu.cn,DIRECT
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  # 保留其余分流规则
```

仅有带 `no-resolve` 的私网规则集，可能在域名尚未解析时跳过匹配。也可在 Clash 的 `hosts` 中固定 `p.njupt.edu.cn: 10.10.244.11`，减少认证前对外部 DNS 的依赖；门户 IP 变化时需更新映射。

## 常见问题

| 现象 | 原因 / 处理 |
| --- | --- |
| `认证操作非本机终端！` | 可能是重复认证或终端身份不一致；核对请求是否直连、WAN IP 和强制 IP 设置。换账号请用「保存并重新认证」 |
| `AC999` | AC 侧拒绝，同样常见于"终端已在线"或门户短时限流 |
| `账号或密码错误` | 检查账号和 `carrier` 后缀是否正确 |
| 页面菜单里看不到 | 清一下 LuCI 缓存：`rm -f /tmp/luci-indexcache*; /etc/init.d/rpcd restart`，浏览器 Ctrl+F5 |
| 改了密码但没生效 | 点「保存并重新认证」，只保存配置不会立刻换号 |

## 目录结构

```
luci-app-njupt-portal/
├── Makefile                                  # OpenWrt 软件包定义
├── root/usr/sbin/njupt-portal                # 认证脚本（检测 + 认证 + 守护）
├── root/etc/init.d/njupt-portal              # procd 服务
├── root/etc/config/njupt                     # UCI 配置
├── root/etc/uci-defaults/…                   # 安装后启用服务、刷新菜单
├── root/usr/share/luci/menu.d/…              # LuCI 菜单
├── root/usr/share/rpcd/acl.d/…               # LuCI 权限
└── htdocs/luci-static/resources/view/…       # LuCI 页面
tools/build-ipk.py                            # 本地打包 .ipk
install.sh                                    # 一键安装脚本
AI_INSTALL.md                                 # 给 AI 助手看的自动安装说明
.github/workflows/build-ipk.yml               # 打 tag 自动打包发版
```

## 自动发版

仓库带了 GitHub Actions。发布新版本只需要：

```sh
python tools/build-ipk.py            # 本地重新打包并提交 dist/
git commit -am "release v1.0.1"
git tag v1.0.1 && git push origin main --tags
```

推送 tag 后 Actions 会自动构建 .ipk 并创建 Release，附件里就是可直接 `opkg install` 的安装包。
普通提交到 main 时也会构建并上传产物，同时检查 `dist/` 是否与源码同步、以及配置模板有没有被填入真实账号密码。

安装包一致性检查比较解压后的文件内容和元信息；不同平台压缩库造成的压缩字节差异不视为源码过期。

## 修改与验证

版本变更见 [CHANGELOG.md](CHANGELOG.md)。

本地维护时先完成修改与检查，把具体变更和检查结果交给用户确认，再创建 Git 提交并推送。保留现有 `/etc/config/njupt`，生产文件替换前先备份；账号、密码、密钥、令牌和未经脱敏的运行信息不得进入 Git 历史。

```sh
sh -n luci-app-njupt-portal/root/usr/sbin/njupt-portal
sh tools/test-portal-requests.sh
node tools/syntax-check.js luci-app-njupt-portal/htdocs/luci-static/resources/view/njupt-portal/portal.js
node tools/luci-render-test.js luci-app-njupt-portal/htdocs/luci-static/resources/view/njupt-portal/portal.js
python tools/build-ipk.py
```

请求测试使用虚构账号和模拟 curl，覆盖三种明文认证设置和不设置固定门户 IP 的六种路径，不发送登录请求。LuCI 测试检查暂停与恢复按钮状态。这些检查不代替真实校园网登录、夜间控制与断线重连测试。

## 免责声明

仅供个人在自己账号上使用，请遵守学校网络管理规定。脚本只做门户认证，不涉及任何破解或绕过行为。

## License

MIT
