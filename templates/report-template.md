# MRS 存算分离配置记录：{{CLUSTER_NAME}}

| 项目 | 值 |
|------|----|
| 日期 | {{DATE}} |
| 集群 / 版本 / 区域 | {{CLUSTER_NAME}} / {{MRS_VERSION}} / {{REGION}} |
| 认证模式 | {{kerberos 或 普通模式}} |
| OBS 并行文件系统 | {{OBS_FS_NAME}} |
| 云服务委托（绑集群） | {{ECS_AGENCY}} |
| 普通账号委托（Guardian 用） | {{ACCOUNT_AGENCY}} |
| AccessLabel（OBS 侧） | {{已开通 / 未开通}} |

## 执行结果

| 步骤 | 内容 | 结果 | 备注 |
|------|------|------|------|
| 0 | 预检（IAM 代理实测、Yarn 作业检查） | {{}} | {{}} |
| 1 | Guardian 4 参数 + 同步配置 + 重启过期实例 | {{}} | {{受影响服务数}} |
| 1b | 主 OMS 节点刷新内置客户端 | {{}} | {{}} |
| 2 | Ranger 级联授权 + 重启 RangerAdmin | {{}} | {{}} |
| 3 | 首次 OBS 访问验证（hdfs dfs） | {{}} | {{}} |
| 4 | 用户组 / 用户 / Ranger OBS 策略 | {{}} | {{}} |
| 5 | Hive（仓库路径 → OBS） | {{}} | {{}} |
| 5 | Spark（spark.sql.warehouse.location.first） | {{}} | {{}} |
| 5 | MapReduce（mapreduce.jobhistory.always-scan-user-dir） | {{}} | {{}} |
| 5 | Flink 客户端（flink-conf.yaml） | {{}} | {{}} |
| 5 | Hudi 客户端（hdfs-site.xml） | {{}} | {{}} |
| 5 | Impala / HetuEngine | {{}} | {{}} |
| 6 | 端到端验证（HDFS / Hive / Spark / Yarn） | {{}} | {{}} |
| 7 | OBS 生命周期规则（控制台，人工） | {{待办}} | {{}} |

## 关键取值

| 参数 | 所在位置 | 值 |
|------|----------|----|
| fs.obs.guardian.enabled | Guardian > 全部配置 | true |
| fs.obs.guardian.accesslabel.enabled | Guardian > 全部配置 | true |
| fs.obs.delegation.token.providers | Guardian > 全部配置 | com.huawei.mrs.dt.MRSDelegationTokenProvider,com.huawei.mrs.dt.GuardianDTProvider |
| token.server.access.label.agency.name | Guardian > 全部配置 | {{ACCOUNT_AGENCY}} |
| ranger.ext.authorization.cascade.enable | Ranger > 配置 | true |
| hive.metastore.warehouse.dir | Hive > 配置 | {{hive_warehouse}} |
| spark.sql.warehouse.location.first | Spark > SparkResource / JDBCServer > 自定义 | true |
| mapreduce.jobhistory.always-scan-user-dir | Mapreduce > 自定义 (core-site.xml) | true |

## 遗留问题 / 人工待办

- {{}}

## 证据

- 快照与日志：{{路径}}
