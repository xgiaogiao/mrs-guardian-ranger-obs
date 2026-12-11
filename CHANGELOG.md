# 更新日志

记录 skill 的版本变化。版本号写在 `SKILL.md` 的 `version` 字段，并在 GitHub 仓库上打同名的 tag（`v主版本.次版本.修订号`）、创建对应的 Release。

## 版本差异一览

| Tag | 日期 | 一句话说明 | Manager / Ranger / HSConsole 的操作方式 | 验证情况 |
|-----|------|------------|------------------------------------------|----------|
| v1.0.0 | 2026-12-11 | 首个正式版本：把官方 11 篇存算分离文档变成可执行、可验证的流程 | 用 agent-browser 打开页面点：改配置、同步、重启、建用户、建策略 | L1～L10 全部通过（页面方式配置） |
| v1.1.0 | 2026-12-11 | **不再点页面**：全部操作改为脚本直接调 REST 接口，每步一条命令、几秒返回 | 脚本调接口；`ab.ps1` 等页面脚本降为兜底 | 在重建的集群上用接口方式从头重跑，L1～L10 全部通过 |

两版共有的东西不变：流程顺序、硬约束（先 Guardian 后组件、一次改完四个参数、HetuEngine 前先让用户选）、分层验证方法、节点上的命令。
v1.0.0 → v1.1.0 是操作通道的替换，不是流程的改变；按 v1.0.0 的流程理解步骤，按 v1.1.0 的脚本执行。

## v1.1.0 - 2026-12-11

Manager 与 Ranger 的操作从"用 agent-browser 点页面"改为"脚本直接调 REST 接口"，在重建的集群 <CLUSTER> 上从零重跑验证。

- 新增：`mgr-api.ps1`（CAS 登录、token 与 Cookie 双提交、`operation-auth` 密码编码、会话缓存、命令轮询、网关单点会话）。
- 新增：`mgr-service-config.ps1`（读 / 改服务参数与"自定义"行）、`mgr-cluster.ps1`（同步配置、重启配置过期实例 / 服务 / 角色 / 实例、状态、告警、命令进度）、
  `mgr-user.ps1`（用户组、用户、首登改密、重置密码、导出凭据）、`mgr-tenant.ps1`、`mgr-client.ps1`、`ranger-policy.ps1`（经网关调 Ranger REST 建 / 改 / 删策略）、
  `node-client.ps1`（节点上跑客户端命令，密码经 SSH 标准输入喂给 kinit）、
  `hsconsole.ps1`（HetuEngine 计算实例：查询、创建、启停、删除；创建 / 启停 / 删除必须带 `-Confirmed`，把"先让用户选"落实成机制）。
- 新增参考页 `manager-api.md`：接口路由、请求体、密码编码格式、经网关访问 Ranger 与 HSConsole 的令牌 / User-Agent / Content-Type 规则、rangeradmin 内部账号与 kadmin 恢复办法。
- 移除页面自动化脚本 `add-custom-param.ps1`、`add-user-groups.ps1`；`ab.ps1` / `ab-login.ps1` 与 `manager-ui-recipes.md` 保留为兜底。
- Ranger 策略改走接口：上次"经 Knox 的 REST 写请求被拒"的原因已查明并解决（浏览器型 User-Agent、Content-Type 带 charset）。
- HetuEngine 整条链路（同步配置 / 重启、租户、用户权限、Ranger 策略、完整客户端、计算实例）全部脚本化，L1～L10 在重建的集群上验证通过。
  到达这一步时仍必须先让用户选择（每次都要问），由 `hsconsole.ps1` 的 `-Confirmed` 强制。

## v1.0.0 - 2026-12-11

首个正式版本，已在 MRS-3.7.0-LTS（安全模式）集群上实跑验证。

- 预检：节点探测、云服务委托类型判定、用 SDK 实测普通账号委托名、OBS 文件系统核对、重启前作业检查。
- Guardian 启用 Ranger OBS 路径鉴权（AccessLabel）：四个参数、同步配置、重启配置过期的实例、刷新内置客户端。
- Ranger 级联授权，用户组与用户，Ranger 的 OBS / Hive / HetuEngine 策略。
- 组件对接：Hive、Spark、MapReduce、Yarn、Flink、Hudi、Impala、HetuEngine、HDFS 客户端。
- 分层验证方法（L1～L10）与按报错关键词分层的排障表。
- 脚本：`mrs-ssh.ps1`、`mrs-scp.ps1`、`ab.ps1`、`ab-login.ps1`、`add-custom-param.ps1`、`add-user-groups.ps1`、`iam-assume-check/`。
- 模板：IAM 策略两份、环境参数样例、验证报告模板。
