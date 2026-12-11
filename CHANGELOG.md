# 更新日志

记录 skill 的版本变化。版本号写在 `SKILL.md` 的 `version` 字段，并在 GitHub 仓库上打同名的 tag（`v主版本.次版本.修订号`）、创建对应的 Release。

## v1.0.0 - 2026-12-11

首个正式版本，已在 MRS-3.7.0-LTS（安全模式）集群上实跑验证。

- 预检：节点探测、云服务委托类型判定、用 SDK 实测普通账号委托名、OBS 文件系统核对、重启前作业检查。
- Guardian 启用 Ranger OBS 路径鉴权（AccessLabel）：四个参数、同步配置、重启配置过期的实例、刷新内置客户端。
- Ranger 级联授权，用户组与用户，Ranger 的 OBS / Hive / HetuEngine 策略。
- 组件对接：Hive、Spark、MapReduce、Yarn、Flink、Hudi、Impala、HetuEngine、HDFS 客户端。
- 分层验证方法（L1～L10）与按报错关键词分层的排障表。
- 脚本：`mrs-ssh.ps1`、`mrs-scp.ps1`、`ab.ps1`、`ab-login.ps1`、`add-custom-param.ps1`、`add-user-groups.ps1`、`iam-assume-check/`。
- 模板：IAM 策略两份、环境参数样例、验证报告模板。
