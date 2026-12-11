---
name: mrs-guardian-ranger-obs
description: "华为云 MRS 集群存算分离（数据存 OBS、集群只做计算）的配置技能，走 Guardian 对接 OBS 并启用 Ranger OBS 路径鉴权（AccessLabel）。Manager、Ranger 与 HSConsole 的全部操作用脚本直接调它们自己的 REST 接口（不开浏览器、不点页面），节点操作走 SSH。覆盖：预检（节点探测、云服务委托类型判定、用 SDK 实测普通账号委托名、OBS 文件系统核对、作业检查）→ Guardian 四参数一次改完 → 同步配置 / 重启配置过期实例 / 刷新内置客户端 → Ranger 级联授权 → 用户组、用户与 Ranger OBS 策略（含首个目录的引导建法）→ Hive / Spark / MapReduce / Flink / Hudi / Impala / HetuEngine 各组件对接 → 端到端验证 → OBS 生命周期规则。Triggers: \"存算分离\", \"MRS 存算分离\", \"MRS 对接 OBS\", \"Guardian 对接 OBS\", \"Guardian\", \"Ranger OBS 路径鉴权\", \"OBS 路径鉴权\", \"AccessLabel\", \"accesslabel\", \"OBS 并行文件系统\", \"obs:// 报 403\", \"Hive 仓库迁移到 OBS\", \"MRS Ranger 鉴权\", \"配置 MRS Ranger\", \"MRS 委托\", \"Manager 接口\", \"MRS Manager API\"."
allowed-tools: Bash(agent-browser:*), PowerShell(agent-browser:*)
tags: [huaweicloud, mrs, obs, guardian, ranger, compute-storage-separation, rest-api]
version: 1.1.0
---

# MRS 存算分离：Guardian + Ranger OBS 路径鉴权

把华为云官方 11 篇"配置 MRS 集群存算分离"文档（原文在 [references/official-docs](references/official-docs/)）变成可执行、可验证的操作流程。
**Manager 界面和 Ranger 界面上要做的事，全部由脚本调用它们的 REST 接口完成**，每一步一条命令、几秒返回，不开浏览器。
2026-12-10 在一套真实集群（MRS-3.7.0-LTS、安全模式）上实跑过主流程（当时走页面），2026-12-11 在重建的集群上用接口方式从头到尾重跑了一遍。

## 先读这五条

1. **必须用 OBS 并行文件系统**。普通对象桶性能差，且不能做 Ranger 路径鉴权。
2. **两个委托各司其职**。绑定到集群的云服务委托只负责"代理"；Guardian 的 `token.server.access.label.agency.name` 填的是**普通账号委托**的名字。
   用户常把前者当成答案，**用 [scripts/iam-assume-check](scripts/iam-assume-check/run.sh) 实测，不要猜**。
3. **OBS 侧要先开通 AccessLabel**（找华为 OBS 运维）。未开通时配置能保存，但读写 OBS 会失败。
4. **Guardian 的四个参数一次改完再保存**。它们是全服务范围的参数，每保存一轮就有约 10 个服务要重启一轮（每轮约 8 分钟）。
5. **顺序不能乱**：Guardian 生效并验证能访问 `obs://` 之后，才改 Hive 仓库路径等组件配置；否则 Hive 起不来或建不了库。

## 参数（Setup）

| 参数 | 必填 | 怎么得到 |
|------|------|----------|
| 集群入口 + SSH 账号 | 是 | 用户给的"ECS IP"可能就是 master 节点本身，先探测 |
| MRS Manager 地址与账号 | 是 | `https://<EIP>:9022/mrsmanager/`；脚本默认用入口 IP，不同时在凭据目录放 `mgr_url.txt` |
| OBS 并行文件系统名 | 是 | 只能问用户；可用桶域名 403/404 核对拼写 |
| 云服务委托名 | 否 | 节点元数据 `meta.agency_name` 直接读 |
| 普通账号委托名 | 是 | 预检脚本实测，见 [references/preflight.md](references/preflight.md) 第 3 节 |
| rangeradmin 初始密码 | 是 | 建策略必须用 rangeradmin；新集群上它是首登状态，第一步要改密 |
| 要对接的组件范围 | 否 | 以 Manager 服务列表为准，默认全部 |
| 可接受的重启窗口 | 是 | 动手前确认 Yarn 没有运行中的作业 |

连接信息与密码放 `%USERPROFILE%\.mrs\cred`（每文件一个值），不要写进 skill、报告或对话：

| 文件 | 内容 |
|------|------|
| `node_host.txt` `node_user.txt` `node_pass.txt` | 节点 SSH |
| `mgr_user.txt` `mgr_pass.txt` | Manager 管理员（admin） |
| `rangeradmin_user.txt` `rangeradmin_pass.txt` | Ranger 管理员；改密后脚本自动回写 |
| `testuser_user.txt` `testuser_pass.txt` | 业务验证用户 |
| `kadmin_user.txt` `kadmin_pass.txt` | 仅在用过 kadmin 重置之后才有（见 [references/manager-api.md](references/manager-api.md)） |

## 工作流

```
0 预检      读事实、判委托类型、实测委托名、查作业
1 Guardian  四参数 → 保存 → 同步配置 → 重启配置过期实例 → 刷新内置客户端
2 Ranger    rangeradmin 首登改密 → 级联授权参数 → 重启 RangerAdmin
3 首次验证  hdfs dfs -ls obs://<文件系统>/       （根目录可列、子目录 403 即为鉴权已生效）
4 权限      建组 / 建用户 / 首登改密 / 加内置组 → Ranger OBS 策略 → 用业务用户验证读写与越权拒绝
5 组件      Hive → Spark → MapReduce → Impala（一轮重启）→ 客户端 Flink/Hudi → HetuEngine（先问用户再动）
6 验证      hdfs dfs / Hive / Spark / Yarn / Impala / Flink / Hudi
7 收尾      OBS 生命周期规则（控制台，人工）、报告
```

下面的命令都假设 `$s` 指向本技能的 `scripts` 目录：

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"
$env:HTTPS_PROXY = $null; $env:HTTP_PROXY = $null      # 本机若有残留代理变量，先清掉
$OBS_FS = '<OBS_FS>'; $AGENCY = '<普通账号委托名>'
```

### 0 预检

按 [references/preflight.md](references/preflight.md) 走完并填好第 6 节的结论表。预检全是只读操作。
在结论表填完之前不要进入下一步。

### 1 Guardian

```powershell
& "$s\mgr-service-config.ps1" -Service Guardian -Set @{
    'fs.obs.guardian.enabled' = 'true'
    'fs.obs.guardian.accesslabel.enabled' = 'true'
    'fs.obs.delegation.token.providers' = 'com.huawei.mrs.dt.MRSDelegationTokenProvider,com.huawei.mrs.dt.GuardianDTProvider'
    'token.server.access.label.agency.name' = $AGENCY
} -Save                                   # 不带 -Save 只预演；保存后约 10 个服务变为"配置过期"
& "$s\mgr-cluster.ps1" -Action Sync       # 同步配置
& "$s\mgr-cluster.ps1" -Action RestartStale    # 重启配置过期的实例，约 8 分钟
& "$s\mrs-ssh.ps1" -Cmd 'su - omm -c "cd /tmp && sh /opt/executor/bin/refresh-client-config.sh"'   # 主 OMS 节点刷新内置客户端
& "$s\mgr-service-config.ps1" -Service Guardian -Get fs.obs.guardian.enabled,fs.obs.delegation.token.providers   # 回读
```

- `fs.obs.guardian.enabled` 是单选按钮，`fs.obs.delegation.token.providers` 是多选枚举——脚本里都按字符串给值。
  漏配 providers 时命令行能访问，但 Yarn 上的任务拿不到 OBS 委托令牌。
- 核对下发的值：Guardian 实例的 `token-server.xml`、各服务 `core-site.xml`、客户端 `core-site.xml`（位置见 [references/node-recipes.md](references/node-recipes.md)）。

### 2 Ranger 级联授权

新集群先给 rangeradmin 完成首登改密（生成的密码自动写回 `rangeradmin_pass.txt`）：

```powershell
& "$s\mgr-user.ps1" -Action ChangePassword -Name rangeradmin -UserFile rangeradmin_user.txt -PasswordFile rangeradmin_pass.txt -SavePassword
& "$s\mgr-service-config.ps1" -Service Ranger -Set @{ 'ranger.ext.authorization.cascade.enable' = 'true' } -Save
& "$s\mgr-cluster.ps1" -Action RestartRole -Service Ranger -Role RangerAdmin     # 约 2 分钟
```

### 3 首次验证

```powershell
& "$s\node-client.ps1" -User admin -PasswordFile mgr_pass.txt -Cmd 'hdfs dfs -ls obs://<OBS_FS>/'
```

根目录能列出、访问子目录 403，说明 IAM 代理、AccessLabel、Ranger 鉴权整条链路都通了。admin 的内置角色/组会被 Guardian 跳过，**不能**用它验证业务权限。

### 4 权限

```powershell
& "$s\mgr-user.ps1" -Action CreateGroup -Name <GROUP> -Description 'OBS access test group'
& "$s\mgr-user.ps1" -Action Create -Name <USER> -PrimaryGroup <GROUP> -Groups <GROUP> -Roles default -PasswordFile testuser_pass.txt
& "$s\mgr-user.ps1" -Action ChangePassword -Name <USER> -UserFile testuser_user.txt -PasswordFile testuser_pass.txt -SavePassword   # 新用户必须首登改密
& "$s\mgr-user.ps1" -Action Set -Name <USER> -AddGroups 'hive,hadoop'          # 跑 Hive / Spark / Yarn 作业的前提
& "$s\ranger-policy.ps1" -Action Create -Service obs -Name <GROUP>_user_policy -Groups <GROUP> -Paths "obs://$OBS_FS/user/<USER>/" -Permissions read,write
& "$s\ranger-policy.ps1" -Action Create -Service obs -Name hive_warehouse_<GROUP> -Groups <GROUP> -Paths "obs://$OBS_FS/user/hive/warehouse/" -Permissions read,write
& "$s\node-client.ps1" -User <USER> -PasswordFile testuser_pass.txt -Cmd "hdfs dfs -mkdir -p obs://$OBS_FS/user/<USER>/sub1; echo hello > /tmp/t.txt; hdfs dfs -put -f /tmp/t.txt obs://$OBS_FS/user/<USER>/; hdfs dfs -cat obs://$OBS_FS/user/<USER>/t.txt; hdfs dfs -ls obs://$OBS_FS/test_user/"
```

要点与判读见 [references/ranger-obs-permissions.md](references/ranger-obs-permissions.md)：

- Ranger 策略的对象只能是自定义用户组；路径必须已存在、以 `/` 结尾、不带 `*`。
- **首个目录的引导**：目标目录不存在时，先建一条覆盖上级目录（如 `/user/`）的策略 → 用业务用户 `hdfs dfs -mkdir` 建出目标目录 →
  `ranger-policy.ps1 -Action Update -Id <id> -Paths '<目标路径>/' -Replace` 把策略收紧。目录由谁创建就带谁的访问标签，所以别用 admin 建。
- 最后一条 `hdfs dfs -ls` 以 `ResponseCode[403],ErrorCode[AccessDenied]` 结尾才是对的（策略外被拒）。

### 5 组件

逐个组件的说明见 [references/components.md](references/components.md)。可以先把 Hive、Spark、MapReduce、Impala 的参数
全部改完再统一重启一轮，最后做纯客户端的 Flink、Hudi 配置。

```powershell
$W = "obs://$OBS_FS/user/hive/warehouse/"
& "$s\mgr-service-config.ps1" -Service Hive -Set @{ 'hive.metastore.warehouse.dir' = $W } -Save
& "$s\mgr-service-config.ps1" -Service Spark -Custom @{ Role='SparkResource'; Row='custom'; Name='spark.sql.warehouse.location.first'; Value='true' },
                                                        @{ Role='JDBCServer';    Row='custom'; Name='spark.sql.warehouse.location.first'; Value='true' } -Save
& "$s\mgr-service-config.ps1" -Service Mapreduce -Custom @{ Role=''; Row='mapred.core-site.customized.configs'; Name='mapreduce.jobhistory.always-scan-user-dir'; Value='true' } -Save
& "$s\mgr-service-config.ps1" -Service Impala -Custom @{ Role=''; Row='hive.hive-site.customized.configs'; Name='hive.metastore.warehouse.dir'; Value=$W } -Save
& "$s\mgr-cluster.ps1" -Action RestartStale      # 一轮，约 7 分钟
& "$s\mrs-ssh.ps1" -Cmd 'su - omm -c "cd /tmp && sh /opt/executor/bin/refresh-client-config.sh"'
```

三处容易漏：

- **HetuEngine 是例外，不能顺手往下做**：它要单独"同步配置"再重启，而且第一次使用要新建叶子租户、创建计算实例、下载完整客户端。
  动手前必须先把选项讲清楚并**让用户自己选**（尤其是计算实例落在哪里：若是需要 HSWorker 节点的部署形态，就由用户指定一个 HSWorker 节点），
  详见 [references/components.md](references/components.md) 的"要问用户的事"。整条链路都是脚本（`hsconsole.ps1` 创建计算实例），
  但创建、启停、删除不带 `-Confirmed` 就不会执行——**用户明确同意后才加 `-Confirmed`**。用户同意后的命令：

  ```powershell
  & "$s\mgr-cluster.ps1" -Action Sync -Service HetuEngine; & "$s\mgr-cluster.ps1" -Action Restart -Service HetuEngine
  & "$s\mgr-tenant.ps1" -Action Create -Name <租户名> -Capacity 20
  & "$s\mgr-user.ps1" -Action Set -Name <业务用户> -AddGroups 'hetuadmin,hetuuser' -AddRoles <租户名>
  & "$s\ranger-policy.ps1" -Action Create -Service HetuEngine -Name <策略名> -Groups <用户组> -Catalog hive -Schema '*' -Table '*' -Column '*' -Permissions select,insert,create,drop,delete,use,alter,show,update
  & "$s\mgr-client.ps1" -Action Create -Services HetuEngine          # 然后在节点上解包并 install.sh /opt/hadoopclient，见 components.md
  & "$s\hsconsole.ps1" -Action Create -Tenant <租户名> -Confirmed     # 默认 1 个 Coordinator（5 GB）+ 1 个 Worker（10 GB），等到 RUNNING
  ```

- Flink 在安全集群里还要配 keytab / principal 并生成 SSL 密钥库，这是官方 OBS 文档没写的客户端准备步骤。
- Impala 在这版里没有预置仓库路径参数，要用"自定义"加到 `hive.hive-site.customized.configs`。

### 6 验证

按 [references/verification.md](references/verification.md) 的 L1～L10 逐层做，每层用业务用户，命令统一用 `node-client.ps1`（自动 kinit）。
实测表明"配置下发成功"和"组件能跑"之间还隔着若干与 OBS 无关的客户端前提（Impala 的证书、Flink 的 keytab、Hudi 的 API 版本、Yarn 暂存目录授权、HetuEngine 的租户与权限缓存），
都要实际跑一遍才算验证。

## 操作通道

| 用途 | 脚本 |
|------|------|
| 所有接口脚本的公共库（登录、token、命令轮询） | `scripts/mgr-api.ps1`（被其他脚本自动加载，一般不用直接调） |
| 读 / 改服务参数，含"自定义"行 | `scripts/mgr-service-config.ps1` |
| 同步配置、重启（集群 / 服务 / 角色 / 实例）、状态、告警、命令进度 | `scripts/mgr-cluster.ps1` |
| 用户组、用户、改密、重置密码、凭据 | `scripts/mgr-user.ps1` |
| 租户 | `scripts/mgr-tenant.ps1` |
| 客户端下载到节点 | `scripts/mgr-client.ps1` |
| Ranger 策略 | `scripts/ranger-policy.ps1` |
| HetuEngine 计算实例（创建、启停、删除、状态；写操作要 `-Confirmed`） | `scripts/hsconsole.ps1` |
| 节点上跑客户端命令（自动 kinit，密码不进命令行） | `scripts/node-client.ps1` |
| 节点上执行任意命令 / 传取文件 | `scripts/mrs-ssh.ps1`、`scripts/mrs-scp.ps1` |
| 实测委托名 | 节点上 `bash scripts/iam-assume-check/run.sh` |
| 兜底：接口失效时操作网页 | `scripts/ab-login.ps1` + `scripts/ab.ps1`（agent-browser），见 [references/manager-ui-recipes.md](references/manager-ui-recipes.md) |

脚本都是纯 ASCII 的 PowerShell 5.1 脚本；逗号分隔的列表参数要加引号（`-AddGroups 'hive,hadoop'`）。接口细节与踩坑记录在 [references/manager-api.md](references/manager-api.md)。

## 停下来问用户的情形

- 预检发现集群没绑委托、普通账号委托不存在、AccessLabel 未开通：这些是控制台侧工作，列出让用户去办。
- Yarn 有运行中的作业，或"重启配置过期的实例"列表里有非"良好"的服务。
- 要授予的范围超出用户要求（例如给业务组开放 `/user/` 这类上级目录）。
- rangeradmin 的密码已不可知：恢复要走 kadmin（会改动 `kadmin/admin` 的密码），先向用户说明并征得同意，见 [references/manager-api.md](references/manager-api.md)。
- **要部署 HetuEngine 的存算分离时，先停下来向用户说明并让其选择**：计算实例放在哪（需要 HSWorker 节点的形态下，**由用户指定一个 HSWorker 节点**）、
  用哪个租户及资源占比、实例规格、用哪个用户（会获得 HetuEngine 管理员权限）、验证后实例是否保留运行。
  用户明确同意前不建租户、不建计算实例、不装客户端；同意后创建计算实例的命令才带 `-Confirmed`。
  **每次到达这一步都要问**，以前的集群上做过、做法沿用不变也不例外（用户的明确要求，2026-12-11）。

## References

| 参考 | 什么时候读 |
|------|------------|
| [references/preflight.md](references/preflight.md) | 开工时；确定 OBS 文件系统名、委托类型与委托名 |
| [references/manager-api.md](references/manager-api.md) | 想知道脚本背后调了什么、脚本报错、Manager 升级后接口失效时 |
| [references/node-recipes.md](references/node-recipes.md) | 每次在节点上执行命令之前 |
| [references/ranger-obs-permissions.md](references/ranger-obs-permissions.md) | 配权限、建策略之前 |
| [references/components.md](references/components.md) | 对接某个组件之前 |
| [references/verification.md](references/verification.md) | 验证阶段；判断某条报错属于哪一层 |
| [references/official-docs/](references/official-docs/) | 需要官方原文、截图、参数说明时 |
| [references/troubleshooting.md](references/troubleshooting.md) | 命令失败、接口报错、签名被拒时 |
| [references/manager-ui-recipes.md](references/manager-ui-recipes.md) | 仅在接口失效、必须退回页面操作时 |

## Templates

| 模板 | 用途 |
|------|------|
| [templates/iam-guardian-policy.json](templates/iam-guardian-policy.json) | 普通账号委托的策略（含 AccessLabel 三个 Action） |
| [templates/iam-guardian-assume-policy.json](templates/iam-guardian-assume-policy.json) | 云服务委托的代理策略 |
| [templates/mrs-env.example.json](templates/mrs-env.example.json) | 环境参数样例（不含密码） |
| [templates/report-template.md](templates/report-template.md) | 配置记录与验证报告 |
