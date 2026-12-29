# T2a 硬闸门结果：**FAIL**

- 时间：2026-12-29 19:45:07
- 测试对象：`1656140175/njupt-wired-auto-login` 原版 `njupt_autologin.py --once`（未修改、官方 Python 3.12.10）
- 旧会话：`online_time = 2026-12-29 16:09:45`，result=1，外网 204
- 门户注销：HTTP 200，`Logout succeed.`
- 注销后：online_list `result=0, total=0`（会话确实消失）；外网返回 200（被劫持）不是 204
- 原版 `--once`：退出码 0，耗时约 0.2s
  - 正确识别：`探测: 链路通·未认证 (http://www.baidu.com/generate_204 被劫持到认证页)`
  - 尝试登录（账号已脱敏）
  - 门户返回：`登录失败: 认证出现异常！`
- 登录后复查：online_list result=0，total=0；外网仍非 204
- **T2a_PASS = false**
- 按已批准 Plan：立即停止，不注册任务、不修改上游/不自写补协议、不宣称可用。
- 恢复：**用户自行手动重新登录恢复**（online_time = 2026-12-29 19:45:54，外网 204）。Lead 的临时应急请求返回 result=0/ret_code=2/AC999，不能归功于该请求；应急脚本已删除，未进入交付目录。

结论：选定的 GitHub 项目当前版本的 Windows `--once` 极简 payload 对现在的门户无效；Plan 的 T2a 硬闸门按设计拦截，不能上线。下一步必须由用户决定：等待/提交上游修复，或用另一个现成项目；若改为在 GitHub 项目上打补丁，必须重新出 Plan 并再走独立审核+QA。
