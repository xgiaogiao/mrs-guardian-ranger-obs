# 实跑记录：<CLUSTER>（2026-12-10）

集群：MRS-3.7.0-LTS，安全模式（Kerberos），北京四。3 台 master + 3 台 core。
入口 `<EIP>` 即 master1，Manager 在 `https://<EIP>:9022/mrsmanager/`。
OBS 并行文件系统 `<OBS_FS>`；云服务委托 `<ECS_AGENCY>`；普通账号委托 `<ACCOUNT_AGENCY>`（实测得出）。

## 做了什么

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

## 验证结果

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

## 验证中遇到的、与 OBS 无关的前提

- 新用户首登必须改密（kpasswd 走 stdin）。
- Hive 业务用户必须属于内置组 `hive`，否则 `/tmp/hive-scratch` 无执行权限。
- 提交 Yarn 作业的业务用户必须属于内置组 `hadoop`，否则 `queue root.default ACL check failed`。
- 改组后 NameNode、ResourceManager 的组映射约 5 分钟后才刷新。
- Ranger 建策略要用 rangeradmin；其初始密码首登被强制修改。

## 留下的对象

- Manager：用户组 `<GROUP>`、用户 `<USER>`（组：<GROUP>、hive、hadoop、ficommon）。
- Ranger：策略 22、23（OBS），24（Hive），25（HetuEngine）。
- 租户：叶子租户 `<TENANT>`（Yarn 队列 `root.<TENANT>`，容量 20%，无存储资源），Manager 里自动生成同名角色。
- <USER> 现在属于 `hetuadmin`、`hetuuser`（即 HetuEngine 管理员 + SQL 执行权限），并绑定了 `default` 与 `<TENANT>` 角色。
- Hive：库 `obsdb1`，表 `t1`、`t2`（Hive）、`s1`（spark-sql）、`b1`（spark-beeline）、`i1`（Impala）、`hetu_loc`、`hetu_def`（HetuEngine），均在 OBS 上。
- HetuEngine：计算实例 `<INSTANCE_ID>`（租户 <TENANT>，1 Coordinator + 1 Worker，约 15 GB Yarn 内存）**仍在运行**；master1 上装了完整客户端 `/opt/hadoopclient`（只含 HetuEngine 组件）。
- OBS `/user/<USER>/` 下：`<USER>_test.txt`、`sub1/`、`cow_table/`（Hudi）、`hadoop1/teragen1/`（100 KB）、`tmp/flinkjob/`（输入输出）、`staging/`（pi 的暂存目录）。
- HDFS：`/user/<USER>/teragen1_from_obs`（distcp 的目标，100 KB）。
- 节点上的测试日志、脚本、keytab 包和私有 Flink 目录均已删除；三台 master 上客户端配置的备份文件 `.bak_obs_20261210` 保留。

## 告警

首轮结束时 Manager 当前告警 15 条：重启期间产生的 `Guardian/Flink/Ranger/HDFS/JobGateway/Spark 服务不可用`（服务实际均为"良好 / 已同步"，
行复选框被置灰、无法手动清除），以及开工前就存在的 `FlinkServer`、`DBService` 主备心跳中断。FlinkServer 只在 master3 上有进程。
第二轮重启 HetuEngine 后没有再核对告警列表。

## 未做（需在控制台或由用户决定）

- OBS 文件系统的生命周期规则：`user/.Trash` 前缀一条、全文件碎片清理一条。
- HetuEngine 的运行验证已完成，无遗留。计算实例仍在运行，用完后应在 HSConsole 里停止或删除。
