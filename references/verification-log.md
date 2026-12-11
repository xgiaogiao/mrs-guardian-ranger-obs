# 实跑记录

## <CLUSTER>（2026-12-11，接口方式，v1.1.0）

集群是用户重建的：MRS-3.7.0-LTS，安全模式（Kerberos），北京四，3 台 master + 3 台 core。入口 `<EIP>` 即 master1。OBS 并行文件系统 `<OBS_FS>`；
云服务委托 `<ECS_AGENCY>`；普通账号委托 `<ACCOUNT_AGENCY>`（`iam-assume-check` 实测 HTTP 201）。
**全程没有打开浏览器**：Manager 与 Ranger 的每个动作都是一条脚本命令。

### 做了什么

| 步骤 | 用的脚本 | 结果 |
|------|----------|------|
| Guardian 四参数 | `mgr-service-config.ps1 -Service Guardian -Set … -Save` | 保存命令 8 成功，约 12 秒；10 个服务变为配置过期 |
| 同步配置 | `mgr-cluster.ps1 -Action Sync` | 命令 10 成功 |
| 重启配置过期的实例 | `mgr-cluster.ps1 -Action RestartStale` | 命令 12 成功，约 8 分钟 |
| 刷新内置客户端 | `mrs-ssh.ps1`（`refresh-client-config.sh`） | 成功，共两次 |
| rangeradmin 首登改密 | `mgr-user.ps1 -Action ChangePassword` | 见下文"暴露的问题"第 1 条 |
| Ranger 级联授权 | `mgr-service-config.ps1 -Service Ranger … -Save`、`mgr-cluster.ps1 -Action RestartRole -Service Ranger -Role RangerAdmin` | 保存命令 14、重启命令 16 成功 |
| 用户组 / 用户 | `mgr-user.ps1 -Action CreateGroup`、`Create`、`ChangePassword`、`Set -AddGroups 'hive,hadoop'` | 组 `<GROUP>`；用户 `<USER>` |
| Ranger OBS 策略 | `ranger-policy.ps1 -Action Create -Service obs` | 策略 22 `<GROUP>_user_policy`（`…/user/<USER>/`）、23 `hive_warehouse_<GROUP>`（`…/user/hive/warehouse/`） |
| Ranger Hive 策略 | `ranger-policy.ps1 -Action Create -Service Hive` | 策略 25 `<GROUP>_hive_policy`（库 `obsdb1`，表 / 列 `*`） |
| Hive / Spark / MapReduce / Impala 参数 | `mgr-service-config.ps1`（`-Set` 与 `-Custom`） | 保存命令 18 / 20 / 22 / 24 成功 |
| 组件重启 | `mgr-cluster.ps1 -Action RestartStale` | 命令 26 成功，8 个服务，约 7 分钟；重启窗口的"服务不可用"告警随后自动清除 |
| 凭据导出、客户端包 | `mgr-user.ps1 -Action ExportKeytab`、`mgr-client.ps1 -Action Create -ConfigOnly` | 均成功（keytab 落在 OMS 节点；配置包 5 秒生成） |
| HetuEngine 同步配置 / 重启 | `mgr-cluster.ps1 -Action Sync -Service HetuEngine`、`-Action Restart -Service HetuEngine` | 命令 28、30 成功 |
| 叶子租户 | `mgr-tenant.ps1 -Action Create -Name <TENANT> -Capacity 20` | 成功；队列 `root.<TENANT>`，Manager 生成同名角色 |
| 用户的 HetuEngine 权限 | `mgr-user.ps1 -Action Set -Name <USER> -AddGroups 'hetuadmin,hetuuser' -AddRoles <TENANT>` | 成功；HSConsole 几秒后就认出 `auth: admin` |
| Ranger HetuEngine 策略 | `ranger-policy.ps1 -Action Create -Service HetuEngine` | 策略 26 `<GROUP>_hetu_policy`（catalog `hive`，库 / 表 / 列 `*`） |
| 完整客户端 | `mgr-client.ps1 -Action Create -Services HetuEngine`，节点上解包后 `install.sh /opt/hadoopclient` | 25 秒生成（约 800 MB），安装约 20 秒 |
| 计算实例 | `hsconsole.ps1 -Action Create -Tenant <TENANT> -Confirmed` | `<INSTANCE_ID>`，1 分 36 秒变为 RUNNING（Coordinator 1/1，Worker 1/1，15360 MB） |

### 验证结果

全部以业务用户 `<USER>` 执行（admin 只用于 L2）。

| 层 | 验证内容 | 结果 |
|----|----------|------|
| L1 IAM 代理 | `iam-assume-check`：`<ACCOUNT_AGENCY>` → 201 | 通过 |
| L2 Guardian | admin 列 OBS 根目录成功（4 项），访问子目录 403 | 通过 |
| L3 Ranger OBS 鉴权 | 策略内 mkdir、put、cat、ls 成功；策略外 `/test_user` 403 | 通过 |
| L4 Hive | 建库 Location 为 `obs://…/user/hive/warehouse/obsdb1.db`；插入并查询返回 3 行 | 通过 |
| L5 Spark | spark-sql 建表 `obsdb1.s1_api` 插入查询返回 `10`；spark-beeline 建表 `obsdb1.b1_api` 返回 `40` | 通过 |
| L6 MapReduce / Yarn | `teragen 1000` 写 OBS（100000 字节）；`distcp` OBS → HDFS（`Bytes Copied=100000`）；`pi` 带暂存目录参数作业成功，日志有 `Got dt for obs://…` | 通过 |
| L7 Impala | 读 Hive 写在 OBS 上的 `obsdb1.t1`（3 行）；自建 `obsdb1.i1_api`、插入、查询返回 `50` | 通过 |
| L8 Flink | Application 模式 WordCount：Yarn 上 `FINISHED / SUCCEEDED`，输出 `flink 1 / guardian 1 / hello 2 / obs 1 / on 1` | 通过 |
| L9 Hudi | spark-shell 建 COW 表写 `obs://…/user/<USER>/cow_table_api/`，读回 `HUDI_COUNT=10` | 通过 |
| L10 HetuEngine | `hetu-cli --tenant <TENANT>`：`show schemas` 列出 `obsdb1`；读到 Hive 写的 `obsdb1.t1`（3 行）；显式 OBS 路径建表 `h1_api` 插入读回；不带路径建表 `h2_api` 插入读回，Hive 看其 Location 为 `obs://…/user/hive/warehouse/obsdb1.db/h2_api`（托管表） | 通过 |

一个值得记的现象：Hive 的 `obsdb1.t1` 里查出了上个集群写下的两行（`1|111`、`2|222`）。Metastore 是新的，表建在 OBS 上同一个位置，
旧数据直接可见——存算分离下计算集群重建不影响数据。副作用是同名托管表会因目录已存在而建不出来（见下文第 3 条）。

### 这一轮暴露并解决的问题

1. **rangeradmin 的密码丢过一次，已恢复**。第一次跑首登改密时脚本先做验证登录、后保存新密码，验证步骤因另一个缺陷报错，
   随机生成的新密码没落盘。rangeradmin 是系统内部账号，admin 无法重置它的密码（接口返回 500，服务端日志"无法操作系统内部账户"），
   也无法导出它的凭据。按华为官方文档《修改或重置 MRS 集群 admin 用户密码》的 kadmin 流程恢复：`kadmin -p kadmin/admin`
   首次登录强制换密码（新密码已保存到凭据目录的 `kadmin_pass.txt`，**丢了不可找回**），再 `cpw rangeradmin`。
   脚本已改成改密成功后立刻落盘；"要用 kadmin 恢复密码"列为需先征得用户同意的情形。
2. **Hive 策略只带 `database` 一级资源时表级请求被拒**。第一版脚本的策略 24 只有 `database=obsdb1`，Hive 的 beeline 没暴露问题，
   Impala 报 `AuthorizationException … does not have privileges to execute 'SELECT'`。删除重建为带 `table=*`、`column=*` 的策略 25 后通过；脚本已改默认值。
3. **Spark 建托管表报 `LOCATION_ALREADY_EXISTS`**：OBS 上留着上个集群的 `obsdb1.db/s1` 目录。换表名（`s1_api`、`b1_api`）后通过。
4. **并发的 Kerberos 票据互相清掉**：节点上的客户端命令都以 omm 运行、共用默认票据缓存，一处结尾的 `kdestroy` 清掉了后台作业正在用的票。
   `node-client.ps1` 已改为每次用私有的 `KRB5CCNAME`；后台脚本也要这样做。
5. 经网关调 Ranger 接口的三个条件（浏览器型 UA 建会话、非浏览器 UA 发请求、Content-Type 不带 charset）见 [manager-api.md](manager-api.md)。
6. **HSConsole 的令牌规则和 Manager、Ranger 都不同**：调过 `session/token` 之后，请求头必须带 HSConsole 自己的令牌，带 Manager 令牌一律 403。
   排查时还发现 `mgr-api.ps1` 的重试循环会把调用方显式传入的令牌头重置成 Manager 令牌，已修（调用方覆盖了令牌头就不再重置）。
7. **同一个 shell 里先后 source 两个客户端的 `bigdata_env` 会丢票据**：后者把 `KRB5CCNAME` 改回自己的默认缓存，随后 beeline / hdfs 报 `No credentials`。换客户端要另开一步重新 `kinit`。

### 留下的对象

- Manager：用户组 `<GROUP>`；用户 `<USER>`（组 <GROUP>、hive、hadoop、hetuadmin、hetuuser；角色 default、<TENANT>，即兼具 HetuEngine 管理员权限）。
- 租户：叶子租户 `<TENANT>`（Yarn 队列 `root.<TENANT>`，容量 20%，无存储资源），Manager 里有同名角色。
- Ranger：策略 22、23（OBS），25（Hive），26（HetuEngine）。
- Hive：库 `obsdb1`，表 `t1`（Hive）、`s1_api`（spark-sql）、`b1_api`（spark-beeline）、`i1_api`（Impala）、`h1_api`、`h2_api`（HetuEngine），均在 OBS 上。
- HetuEngine：计算实例 `<INSTANCE_ID>`（租户 <TENANT>，1 Coordinator + 1 Worker，15360 MB Yarn 内存）**按用户要求保留运行**；
  不用时 `hsconsole.ps1 -Action Stop -Id <INSTANCE_ID> -Confirmed` 或 `-Action Delete`。
- master1：完整客户端装在 `/opt/hadoopclient`（1.8 GB，只含 HetuEngine）；`/tmp/FusionInsight-Client/` 留有客户端包（约 800 MB）和 `install.log`。
  Hudi 客户端 `hdfs-site.xml` 的 `dfs.namenode.acls.enabled` 改为 false，原文件备份为 `.bak_obs_20261211`。
  节点上的 keytab、日志、私有 Flink 目录均已删除。
- OBS：`/user/<USER>/` 下 `sub_api/`、`t_api.txt`、`hadoop1/teragen_api/`、`tmp/flinkjob/output_api`、`cow_table_api/`。
- HDFS：`/tmp/teragen_api_from_obs`（distcp 的目标，100 KB）。
- 凭据目录新增：`rangeradmin_pass.txt`（接口改密后的值）、`kadmin_user.txt` / `kadmin_pass.txt`。

### 未做

- OBS 文件系统的生命周期规则（控制台，人工）。
- `hsconsole.ps1` 的 Stop / Restart / Delete 没有实跑（实例保留运行）；对应的接口是从 HSConsole 前端包里读出来的。

## 前一个集群（2026-12-10，页面方式，v1.0.0）

集群：MRS-3.7.0-LTS，安全模式（Kerberos），北京四。3 台 master + 3 台 core。
入口 `<EIP>` 即 master1，Manager 在 `https://<EIP>:9022/mrsmanager/`。
OBS 并行文件系统 `<OBS_FS>`；云服务委托 `<ECS_AGENCY>`；普通账号委托 `<ACCOUNT_AGENCY>`（实测得出）。

### 做了什么

| 步骤 | 结果 |
|------|------|
| 预检 | 节点元数据读到已绑委托；直接访问 OBS 403 → 仅代理型；SDK 实测 `<ACCOUNT_AGENCY>` 可被代理 |
| Guardian 四参数 | 第一轮只改了三个（providers 的两个选项误读为已选），保存并重启 10 个服务；第二轮补 providers，又重启一轮 |
| Ranger 级联授权 | `ranger.ext.authorization.cascade.enable=true`，重启 Ranger 实例（1 个服务） |
| 内置客户端刷新 | 三次，均成功 |
| 用户组 / 用户 | 组 `<GROUP>`（空角色）；用户 `<USER>`（主组 <GROUP>），首登改密，追加内置组 `hive`、`hadoop` |
| Ranger OBS 策略 | ID 22 `<GROUP>_user_policy`：`obs://<OBS_FS>/user/<USER>/`，<GROUP> 读写；ID 23 `hive_warehouse_<GROUP>`：`…/user/hive/warehouse/`，<GROUP> 读写 |
| Ranger Hive 策略 | ID 24 `<GROUP>_hive_policy`：库 `obsdb1`、表/列 `*`，<GROUP>：select/update/create/drop/alter/index/lock/all |
| Hive | `hive.metastore.warehouse.dir=obs://<OBS_FS>/user/hive/warehouse/` |
| Spark | SparkResource、JDBCServer 的 `custom` 各加 `spark.sql.warehouse.location.first=true` |
| MapReduce | `mapred.core-site.customized.configs` 加 `mapreduce.jobhistory.always-scan-user-dir=true` |
| Impala | `hive.hive-site.customized.configs` 加 `hive.metastore.warehouse.dir=<OBS 仓库路径>` |
| 组件重启 | 一轮，8 个服务（Spark、Ranger、Mapreduce、JobGateway、Impala、Hive、HetuEngine、HDFS），约 7 分钟 |
| 客户端 | 三台 master：Flink `flink-conf.yaml` 加 `security.kerberos.access.hadoopFileSystems`；Hudi `hdfs-site.xml` 的 `dfs.namenode.acls.enabled` 改 false；原文件有 `.bak_obs_20261210` 备份 |
| HetuEngine | 首轮只随集群重启；第二轮补做"更多 > 同步配置"和"重启服务"（21:47–21:48，约 1 分钟） |

### 验证结果

首轮（配置当天）与第二轮（同晚逐组件验证）合并如下，全部以业务用户 `<USER>` 执行。

| 组件 / 层 | 验证内容 | 结果 |
|-----------|----------|------|
| L1 IAM 代理 | `iam-assume-check`：`not-exist-agency` → 400；`<ACCOUNT_AGENCY>` → 201 | 通过 |
| L2 Guardian | admin 列根目录成功（3 项），访问 `/user` 403；TokenServer 日志有 `assume_role` 请求体 | 通过 |
| L3 Ranger OBS 鉴权 | 策略内 mkdir、put、ls、cat 成功；策略外 `/test_user` 403；收紧后兄弟目录、父目录 403，子目录可用 | 通过 |
| HDFS 客户端 | 同上（hdfs dfs 直接读写 `obs://`） | 通过 |
| Hive | 建库 Location 在 OBS；Tez 引擎插入 2 行并查询；MapReduce 引擎 `Launching Job 1 out of 1`、map 100% SUCCESS | 通过 |
| MapReduce / Yarn | `teragen 1000` 写 OBS 成功；`hadoop distcp` OBS → HDFS `Bytes Copied=100000`；日志有 `Got dt for obs://…` | 通过 |
| Yarn `pi -fs obs://` | 按官方原命令失败（暂存目录 `tmp/hadoop-yarn/staging/…` 403）；加 `-Dyarn.app.mapreduce.am.staging-dir=/user/<USER>/staging` 后 `Job completed successfully` | 通过（需加参数） |
| Spark | `spark-sql --master yarn` 建表 `obsdb1.s1`、插入并查询 2 行 | 通过 |
| Spark beeline | 建表 `obsdb1.b1`、插入并查询返回 `40` | 通过 |
| Impala | `impala-shell -k --ssl --ca_cert <bundle> -i <IP>:21050`：读 Hive 写的 `obsdb1.t1`（2 行）；自己建表 `obsdb1.i1`、插入、查询返回 `50` | 通过 |
| Flink | Application 模式 WordCount：输入输出均在 OBS，Yarn 上 `FINISHED / SUCCEEDED`，输出 `flink 1 / guardian 1 / hello 2` | 通过 |
| Hudi | spark-shell 建 COW 表写 `obs://…/user/<USER>/cow_table/`，读回 `HUDI_COUNT=10` | 通过 |
| HetuEngine | 第三轮补齐整条链路：新建叶子租户 `<TENANT>`、给 <USER> 加 `hetuadmin`/`hetuuser` 组并绑定租户角色、Ranger HetuEngine 策略 25、下载并安装客户端到 `/opt/hadoopclient`、创建并启动计算实例 `<INSTANCE_ID>`；`show schemas`、读 Hive 与 Impala 写在 OBS 上的表、显式 OBS 路径建表并插入读回、不带路径建表（MANAGED_TABLE，Location 在 OBS 仓库路径） | 通过 |

### 第二轮里踩到、已写进对应参考页的前提

- Impala：impalad 启用 TLS 且只下发叶子证书，`impala-shell` 要 `-k --ssl --ca_cert <根证书+中间证书的 bundle>` 并用 IP 连接。
- Flink：安全集群必须配 keytab + principal 并运行 `generate_keystore.sh`；官方 OBS 文档只写了 `kinit` 和 `-Dyarn.ship-files="ssl/"`，不够。
- Hudi：官方示例代码要按 Scala 2.13 / Hudi 0.15 改三处。
- Yarn `pi -fs obs://`：开启 Ranger OBS 鉴权后必须把暂存目录指到已授权路径。
- HetuEngine："同步配置"是独立步骤；运行验证需要租户资源和计算实例。

### 验证中遇到的、与 OBS 无关的前提

- 新用户首登必须改密（kpasswd 走 stdin）。
- Hive 业务用户必须属于内置组 `hive`，否则 `/tmp/hive-scratch` 无执行权限。
- 提交 Yarn 作业的业务用户必须属于内置组 `hadoop`，否则 `queue root.default ACL check failed`。
- 改组后 NameNode、ResourceManager 的组映射约 5 分钟后才刷新。
- Ranger 建策略要用 rangeradmin；其初始密码首登被强制修改。

### 留下的对象

- Manager：用户组 `<GROUP>`、用户 `<USER>`（组：<GROUP>、hive、hadoop、ficommon）。
- Ranger：策略 22、23（OBS），24（Hive），25（HetuEngine）。
- 租户：叶子租户 `<TENANT>`（Yarn 队列 `root.<TENANT>`，容量 20%，无存储资源），Manager 里自动生成同名角色。
- <USER> 现在属于 `hetuadmin`、`hetuuser`（即 HetuEngine 管理员 + SQL 执行权限），并绑定了 `default` 与 `<TENANT>` 角色。
- Hive：库 `obsdb1`，表 `t1`、`t2`（Hive）、`s1`（spark-sql）、`b1`（spark-beeline）、`i1`（Impala）、`hetu_loc`、`hetu_def`（HetuEngine），均在 OBS 上。
- HetuEngine：计算实例 `<INSTANCE_ID>`（租户 <TENANT>，1 Coordinator + 1 Worker，约 15 GB Yarn 内存）**仍在运行**；master1 上装了完整客户端 `/opt/hadoopclient`（只含 HetuEngine 组件）。
- OBS `/user/<USER>/` 下：`<USER>_test.txt`、`sub1/`、`cow_table/`（Hudi）、`hadoop1/teragen1/`（100 KB）、`tmp/flinkjob/`（输入输出）、`staging/`（pi 的暂存目录）。
- HDFS：`/user/<USER>/teragen1_from_obs`（distcp 的目标，100 KB）。
- 节点上的测试日志、脚本、keytab 包和私有 Flink 目录均已删除；三台 master 上客户端配置的备份文件 `.bak_obs_20261210` 保留。

### 告警

首轮结束时 Manager 当前告警 15 条：重启期间产生的 `Guardian/Flink/Ranger/HDFS/JobGateway/Spark 服务不可用`（服务实际均为"良好 / 已同步"，
行复选框被置灰、无法手动清除），以及开工前就存在的 `FlinkServer`、`DBService` 主备心跳中断。FlinkServer 只在 master3 上有进程。
第二轮重启 HetuEngine 后没有再核对告警列表。

### 未做（需在控制台或由用户决定）

- OBS 文件系统的生命周期规则：`user/.Trash` 前缀一条、全文件碎片清理一条。
- HetuEngine 的运行验证已完成，无遗留。计算实例仍在运行，用完后应在 HSConsole 里停止或删除。
