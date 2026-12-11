# 各组件对接 OBS（Guardian 方式）

适用前提：Guardian 对接 OBS 已完成并验证通过（见 [guardian-ranger-obs.md](guardian-ranger-obs.md)）。
全文以 `{{OBS_FS}}` 代指 OBS 并行文件系统名（如 `<OBS_FS>`），`{{WAREHOUSE}}` 代指 Hive 仓库路径（如 `obs://{{OBS_FS}}/user/hive/warehouse/`）。
官方原文在华为云官网，链接见各节标题后的"官方文档"，全部链接汇总在 [README.md](README.md)。

通用约定：

- **客户端目录**：本文用 `/opt/hadoopclient` 代表客户端安装目录；集群自带内置客户端在 `/opt/Bigdata/client`。以实际为准。
- **认证**：安全模式（Kerberos）下每个组件操作前先 `kinit <组件操作用户>`，该用户必须已在 Ranger 中被授予对应 OBS 路径的 Read/Write（见 [ranger-obs-permissions.md](ranger-obs-permissions.md)）。普通模式无需 kinit，默认拥有 OBS 权限。
- **路径规则**：OBS 路径必须以 `/` 结尾；目录必须预先创建；Ranger 策略里不允许通配符 `*`。
- **改了服务端配置之后**：已安装的客户端要"更新客户端配置"或重新安装，否则客户端仍是旧值。

## 顺序建议

```
Hive（其余 SQL 引擎的 MetaStore 基础）
  ├─ Spark      （基于 Hive MetaStore 方式）
  ├─ Impala     （复用 Hive MetaStore）
  └─ HetuEngine （MetaStore 方式）
MapReduce（自定义参数，Hive on MR 依赖它）
Flink / Hudi（纯客户端配置）
HDFS 客户端 / Yarn（无需服务端配置，直接验证）
```

---

## Hive（基于 MetaStore） · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248989.html)

服务端：

1. Manager → 集群 > 服务 > Hive > 配置，搜索 `hive.metastore.warehouse.dir`，设为 `{{WAREHOUSE}}`（必须以 `/` 结尾）。
2. 保存，然后在 集群 > 服务 列表重启 Hive 服务。

客户端（Hive 客户端所在节点，root 或安装用户）：

```bash
vi  客户端安装目录/Hive/config/hivemetastore-site.xml          # hive.metastore.warehouse.dir → {{WAREHOUSE}}
vi  客户端安装目录/Hive/HCatalog/conf/hivemetastore-site.xml   # 同上
```

验证：

```bash
cd 客户端安装目录 && source bigdata_env
kinit Hive组件操作用户          # 普通模式跳过
beeline
create database testdb1;
show create database testdb1;   -- Location 应为 OBS 路径
```

自定义 Location 建库/表/分区时，除 OBS 策略外还要在 Ranger 的 HADOOP SQL > Hive 下加 URL 策略（如 `hive_url_policy`，授予 `obs://.../目录/` 的 Read/Write），然后：

```sql
create external table test(name string) location "obs://{{OBS_FS}}/某目录/数据库名/表名";
```

---

## Spark（基于 Hive MetaStore） · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248992.html)

前提：已完成"Hive（基于 MetaStore）"。

1. Manager → 集群 > 服务 > Spark > 配置 > 全部配置。
2. 左侧 **SparkResource > 自定义**：给参数 `custom` 添加 `spark.sql.warehouse.location.first` = `true`。
3. 左侧 **JDBCServer > 自定义**：同上再添加一次。
4. 保存 → 概览 > 更多 > 重启服务（需输入密码，确认两次）。

客户端：重启后重新下载并安装 Spark 客户端；不重装则手工改两处（例：客户端目录 `/opt/client`）：

```bash
cd /opt/client
vi Spark/spark/conf/hive-site.xml        # hive.metastore.warehouse.dir → {{WAREHOUSE}}
vi Spark/spark/conf/spark-defaults.conf  # 添加一行：spark.sql.warehouse.location.first = true
```

验证（spark-sql 与 spark-beeline 均实跑通过）：

```bash
source bigdata_env && kinit 业务用户
spark-sql --master yarn -e "create table if not exists <库>.s1(a int); insert into <库>.s1 values(10),(20); select * from <库>.s1;"
spark-beeline -e "create table if not exists <库>.b1(a int); insert into <库>.b1 select 40; select * from <库>.b1;"
```

用 `hdfs dfs -ls obs://<文件系统>/user/hive/warehouse/<库>.db/` 能看到这两张表的目录即 Location 落在 OBS 上。

仅"建表时指定 Location"的方式不需要上面的服务端配置，直接 `create external table ... location "obs://..."` 即可。

---

## MapReduce · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248998.html)

Guardian 方式下 MapReduce 必须额外加一个自定义参数：

1. MRS 管理控制台 → 集群 → 组件管理 > Mapreduce → 服务配置 > 全部配置（Manager 里是 集群 > 服务 > Mapreduce > 配置 > 全部配置）。
2. 左侧 **Mapreduce > 自定义**：参数文件选 `core-site.xml`，添加 `mapreduce.jobhistory.always-scan-user-dir` = `true`。
3. 保存 → 更多 > 重启服务，重启 Mapreduce。

验证（Hive 表建在 OBS 上并插入数据，即产生 MapReduce 作业）：

```bash
cd 客户端安装目录 && source bigdata_env && kinit 业务用户
beeline
create table test(name string) location "obs://{{OBS_FS}}/user/hive/warehouse/数据库名/表名";
desc formatted test;
insert into table test values("A");
select * from test;
```

再到 Manager → 集群 > 服务 > Yarn → ResourceManager WebUI → All Applications，该 Hive 作业的 Application Type 应为 `MAPREDUCE`。

---

## Yarn · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248997.html)

无需服务端配置，客户端直接验证：

```bash
cd 客户端安装目录 && source bigdata_env && kinit HDFS组件操作用户
hdfs dfs -ls obs://{{OBS_FS}}/路径
hdfs dfs -mkdir obs://{{OBS_FS}}/hadoop1

# 写数据到 OBS，再从 OBS 拷回 HDFS（实跑通过）
yarn jar 客户端安装目录/HDFS/hadoop/share/hadoop/mapreduce/hadoop-mapreduce-examples-*.jar teragen 1000 obs://{{OBS_FS}}/hadoop1/teragen1
hadoop distcp obs://{{OBS_FS}}/hadoop1/teragen1 /tmp

# 以 OBS 为提交文件系统跑 pi（NAMESERVICE 默认 hdfs://hacluster，多个用逗号分隔）
yarn jar 客户端安装目录/HDFS/hadoop/share/hadoop/mapreduce/hadoop-mapreduce-examples-*.jar pi \
  -Dmapreduce.job.hdfs-servers=hdfs://hacluster \
  -Dyarn.app.mapreduce.am.staging-dir=<OBS 上已授权的目录>/staging \
  -fs obs://{{OBS_FS}} 1 1
```

**开启 Ranger OBS 路径鉴权后，`pi` 必须加 `-Dyarn.app.mapreduce.am.staging-dir`。** `-fs obs://…` 会把作业暂存目录落到
`obs://<文件系统>/tmp/hadoop-yarn/staging/<用户>/`，业务用户对 `/tmp` 没有策略，提交时报
`createFolder on tmp/hadoop-yarn/staging/…: 403 AccessDenied`。暂存目录指到已授权路径（如 `/user/<用户>/staging`）即可。
日志里出现 `Got dt for obs://<文件系统>` 说明 OBS 委托令牌已取到。

---

## Flink · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248991.html)

前提：Yarn 对接 OBS 已正常；Flink 作业在 Yarn 上运行。

客户端配置（Guardian 方式必做）：

```bash
vi 客户端安装目录/Flink/flink/conf/flink-conf.yaml
# 添加（把要访问的 OBS 文件系统显式列出，多个用分号）：
# security.kerberos.access.hadoopFileSystems: hdfs://hacluster;obs://{{OBS_FS}}
```

**安全集群还有两项"从零开始使用Flink"的准备步骤**，与 OBS 无关，但缺任一项作业都起不来：

1. **keytab**：Application 模式的 JobManager 拿不到客户端的票据缓存，而这版客户端是 `security.kerberos.login.use-ticket-cache: false`，
   所以必须配置 `security.kerberos.login.keytab` 和 `security.kerberos.login.principal`。缺了它 AM 日志是
   `Kerberos security is disabled` → `DecryptException: decrypt content is null`，Yarn 上表现为 AM 容器 exitCode 1 重试 5 次。
2. **SSL**：客户端 `security.ssl.enabled: true` 时要运行 `generate_keystore.sh` 生成 `flink.keystore` / `flink.truststore`，
   并在提交时带 `-Dyarn.ship-files=ssl/`。客户端 `conf/` 下没有 `ssl/` 目录就说明这一步没做过。

不要把某个用户的 keytab 写进共享客户端。用私有配置目录（`FLINK_CONF_DIR`），验证完整个目录删掉：

```bash
# keytab 来自 Manager：系统 > 用户 > 更多 > 下载认证凭据（可选"服务器端"，直接落到节点路径）
W=/home/omm/v_flink; C=/opt/Bigdata/client; mkdir -p $W/conf && cp $C/Flink/flink/conf/* $W/conf/
tar -xf <凭据包>.tar -C $W/conf/ && chmod 600 $W/conf/user.keytab
sed -i "s#^security.kerberos.login.keytab:.*#security.kerberos.login.keytab: $W/conf/user.keytab#" $W/conf/flink-conf.yaml
sed -i "s#^security.kerberos.login.principal:.*#security.kerberos.login.principal: <用户名>#" $W/conf/flink-conf.yaml
sed -i "s#^security.ssl.encrypt.enabled:.*#security.ssl.encrypt.enabled: false#" $W/conf/flink-conf.yaml
cd $W/conf && echo '<密码>' | FLINK_HOME=$W bash $C/Flink/flink/bin/generate_keystore.sh
mkdir -p ssl && mv flink.keystore flink.truststore ssl/
sed -i "s#^security.ssl.keystore:.*#security.ssl.keystore: ssl/flink.keystore#; s#^security.ssl.truststore:.*#security.ssl.truststore: ssl/flink.truststore#" flink-conf.yaml
```

运行 WordCount（3.6.0-LTS 及之后的 Application 模式，实跑通过）：

```bash
cd $W/conf
FLINK_CONF_DIR=$W/conf flink run-application -t yarn-application -Dyarn.ship-files=ssl/ \
  /opt/Bigdata/client/Flink/flink/examples/batch/WordCount.jar \
  -input obs://{{OBS_FS}}/user/<用户>/tmp/flinkjob/test -output obs://{{OBS_FS}}/user/<用户>/tmp/flinkjob/output
```

客户端正常返回时日志只有 `Submitted application application_xxx`，作业结果用 `yarn application -list -appStates ALL` 和
`hdfs dfs -cat` 输出文件确认。输入输出放在业务用户已授权的 OBS 目录下（默认示例的 `/tmp/flinkjob` 没有策略）。
3.6.0-LTS 之前的版本用 `yarn-session.sh -nm "<名字>" -d` 起 session 后 `flink run`。

---

## Hudi · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248993.html)

纯客户端配置（Hudi 是随 Spark 的客户端库，没有独立服务）：

```bash
vi 客户端安装目录/Hudi/hudi/conf/hdfs-site.xml
# 把 dfs.namenode.acls.enabled 设为 false（关闭 HDFS ACL）
```

官方示例代码是按 Scala 2.12 写的。MRS 3.7.0-LTS 的 Spark 4.0 用 Scala 2.13，Hudi 0.15，REPL 里要改三处（`spark-shell -i 脚本.scala`）：

```scala
import org.apache.hudi.QuickstartUtils._
import scala.collection.JavaConverters._          // JavaConversions 在 2.13 已移除
import org.apache.spark.sql.SaveMode._
import org.apache.hudi.DataSourceReadOptions._
import org.apache.hudi.DataSourceWriteOptions._
import org.apache.hudi.config.HoodieWriteConfig._
val tableName = "hudi_cow_table"
val basePath = "obs://{{OBS_FS}}/user/<已授权用户>/cow_table/"
val dataGen = new DataGenerator
val inserts = convertToStringList(dataGen.generateInserts(10)).asScala.toSeq
val df = spark.read.json(spark.sparkContext.parallelize(inserts, 2))
df.write.format("org.apache.hudi").
  options(getQuickstartWriteConfigs).
  option(PRECOMBINE_FIELD_OPT_KEY, "ts").
  option(RECORDKEY_FIELD_OPT_KEY, "uuid").
  option(PARTITIONPATH_FIELD_OPT_KEY, "partitionpath").
  option(org.apache.hudi.config.HoodieWriteConfig.TABLE_NAME, tableName).   // 必须是 hoodie.table.name 这个键
  mode(Overwrite).
  save(basePath)
val roViewDF = spark.read.format("org.apache.hudi").load(basePath + "/*/*/*/*")
roViewDF.createOrReplaceTempView("hudi_ro_table")
println("HUDI_COUNT=" + spark.sql("select count(*) from hudi_ro_table").head().get(0))
```

运行方式与判读：

```bash
source 客户端安装目录/bigdata_env; source 客户端安装目录/Hudi/component_env; kinit <用户>
printf ':quit\n' | spark-shell --master yarn -i /tmp/hudi.scala      # 放后台，轮询日志里的 HUDI_COUNT
```

`spark-shell` 的退出码恒为 0，REPL 里的 `error:` 只出现在日志里，不能只看退出码。
`reference to TABLE_NAME is ambiguous` 是因为 `DataSourceWriteOptions` 和 `HoodieWriteConfig` 都有这个常量；
用 `DataSourceWriteOptions.TABLE_NAME` 会得到 `ConfigProperty` 对象或 `hoodie.datasource.write.table.name`，写表时都不对。

---

## Impala（基于 Hive MetaStore） · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_300642.html)

Impala 复用 Hive 的 Ranger 权限与 MetaStore。

1. Manager → 集群 > 服务 > impala > 配置。MRS 3.7.0-LTS 的 Impala 没有预置 `hive.metastore.warehouse.dir`（搜索无结果），
   要到 **Impala（服务）> 自定义** 的 `hive.hive-site.customized.configs`（hive-site.xml）里加这个键，值为 OBS 仓库路径。
   低版本按官方文档直接搜索并修改。
2. 保存，然后重启（随集群级"重启配置过期的实例"一并做即可）。
3. 客户端同 Hive：内置客户端刷新后 `Hive/config/hivemetastore-site.xml` 会自动更新。

验证（实跑通过）：

```bash
cd 客户端安装目录 && source bigdata_env && kinit <业务用户>
A="-i <impalad 所在节点IP>:21050 -k --ssl --ca_cert <CA bundle>"
impala-shell $A -q "invalidate metadata <库>.<表>;"     # Hive 建的表 Impala 要先刷新元数据
impala-shell $A -q "select * from <库>.<表>;"
impala-shell $A -c -f /tmp/impala.sql                    # create table / insert / select
```

连接参数的三个前提（缺一个都是连接失败，与 OBS 无关）：

- impalad 启用了 TLS，必须带 `--ssl`，否则 `TSocket read 0 bytes`。
- impalad 只下发叶子证书，签发链是"主机名证书 ← FusionInsight 中间证书 ← huawei 根证书"。客户端的 `ca.crt` 只有根证书，
  验证不过；要把根证书和中间证书合成一个 bundle 再传给 `--ca_cert`：
  `cat /opt/Bigdata/common/runtime/security/cert/ca.crt /opt/Bigdata/common/runtime/security/cert/sslservercert.crt > /tmp/impala_ca.pem && chmod 644 /tmp/impala_ca.pem`。
- 证书的 SAN 是 Impalad 各节点的 IP，所以用 **IP** 连接；用 FQDN 会报 `hostname … doesn't match either of '192.168…'`。
  bundle 文件要能被执行客户端的 OS 用户读到（root 建的文件记得 chmod 644），否则只会得到一句 `failed to initialize SSL`。

Impala 用的是 Hive 的 Ranger 策略：业务用户要有库上的 Hive 策略才能看到并操作（与 Hive 一致）。

Ranger：要么给 `hive` 用户组授予 OBS 仓库路径的 Read/Write（Impala 复用），要么按 Hive 的"自定义用户组"方式（如 `hiveobs1`）。

---

## HetuEngine · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248995.html)

方式一：建表时指定 Location

1. 若有运行中的计算实例需先重启：Manager → 集群 > 服务 > HetuEngine → 概览 > HSConsole WebUI → 计算实例 → 操作 > 重启。
2. 客户端：

```bash
source 客户端安装目录/bigdata_env
kinit HetuEngine组件操作用户                                        # 安全模式
hetu-cli --catalog hive --tenant <叶子租户名> --schema default       # 安全模式
hetu-cli --catalog hive --tenant <叶子租户名> --schema default --user HetuEngine组件操作用户   # 普通模式
create table test(name string) with (location = 'obs://{{OBS_FS}}/user/hive/warehouse/test');
```

官方示例里的 `--tenant default` 在这台集群上不可用：计算实例只能挂在叶子租户下，`--tenant` 要写自己建的那个。

方式二：基于 Hive MetaStore（建库建表不用写 Location，默认落在 OBS）

1. 先完成"Hive（基于 MetaStore）"。
2. Manager → 集群 > 服务 > HetuEngine > 更多 > **同步配置**，完成后 更多 > 重启服务（约 1 分钟）。
   只随集群重启而不做"同步配置"不算完成。
3. 有运行中的计算实例时：重启服务前先停止，重启成功后再启动。

核对方式：Hive catalog 模板（HSBroker 的 `etc/hive.properties`）里是 `hive.config.resources = hdfs-site.xml,core-site.xml`，
表位置取自 Hadoop 配置，所以各角色 `etc/core-site.xml` 里的 `hive.metastore.warehouse.dir` 是 OBS 路径即配置到位。
各角色 `etc/hetumetastore-site.xml` 里另有一条 `/user/hive/warehouse`，那是安装期隐藏参数（`scope=setup`），
属于 HetuEngine 自己的元数据，不受同步配置影响，不用处理。

**运行验证的前提：先向用户说明并让其选择，再动手**

部署 HetuEngine 存算分离前，把它和别的组件不一样的地方讲给用户，由用户做选择（见下文"要问用户的事"）：
HetuEngine 是按需拉起的计算实例，第一次用要新建租户、计算实例，还要下载客户端。这些都是对集群的实际改动。

在 MRS 3.7.0-LTS 云集群上，计算实例的 Coordinator 和 Worker 是通过 **Yarn Service 以容器方式部署**的，跑在有 NodeManager 的节点上，
**不依赖 HSWorker 角色实例**。这台集群的 HetuEngine 只部署了 HSConsole / HSBroker / HSFabric / QAS，照样创建并运行了计算实例。
不要再把"没有 HSWorker"当成阻塞原因（我犯过这个错）。HSWorker 是另一种部署形态（计算实例直接跑在 HSWorker 节点上）才需要的，
如果所在集群是那种形态，**必须让用户自己选 HSWorker 放哪个节点**，不能替用户决定。

真正需要备齐的四件事（实跑验证）：

1. **叶子租户**。Manager > 租户资源管理 > 点"租户资源管理"标题旁的创建图标（`cloud-action-state-create`）：名称、租户类型选"叶子租户"、
   计算资源保持 Yarn、配置模式基础、填默认资源池容量（如 20）；存储资源下拉选"——请选择——"即可不建 HDFS 目录。
   计算实例只能建在叶子租户下。提交后 Yarn 里会出现 `root.<租户名>` 队列。
2. **用户**。能创建计算实例的用户要同时满足：
   - 用户组里有 `hetuadmin`（HSConsole 管理员）和 `hetuuser`（SQL 执行），可直接用 [scripts/add-user-groups.ps1](../scripts/add-user-groups.ps1) 给现有业务用户追加；
   - 角色里绑定了该租户的角色（名字就是租户名）。
   改完后 **HSConsole 的判定有几分钟缓存**：`user_info` 接口先返回 `auth: ordinary`、租户列表为空，几分钟后才变成 `admin` 并出现"创建配置"按钮。
   不要因为一开始看不到按钮就去改别的东西。
3. **Ranger 的 HetuEngine 策略**（PRESTO 区域）。否则查询报 `Access Denied: Cannot show schemas: hive`。做法与 Hive 策略相同：
   catalog `hive`、schema/table/column `*`，选用户组，权限按需（Select、Insert、Create、Drop、Delete、Use、Alter、Show、Update）。策略约 30 秒生效。
4. **客户端**。内置客户端里没有 `hetu-cli`，要从 Manager 下载：首页 > 下载客户端 > 完整客户端、x86_64、**服务器端**（直接落到节点
   `/tmp/FusionInsight-Client/`）、组件列表只勾 HetuEngine（约 800 MB）。下载下来是两层 tar，解到 `…ClientConfig` 目录后 `sh install.sh /opt/hadoopclient`。
   浏览器下载会被取消，不用试。

创建计算实例：用该用户登录 Manager > 服务 > HetuEngine > HSConsole WebUI > 创建配置：所属租户选新租户，Coordinator / Worker 容器资源按需
（测试用各 1 个：5 GB + 10 GB），"立即启动"打开，确定。约 3 分钟变为"运行中"。

查询（实跑通过）：

```bash
cd /opt/hadoopclient && source bigdata_env && source HetuEngine/component_env
kinit <用户>
printf "show schemas in hive;\nselect * from hive.<库>.<表>;\nexit;\n" | hetu-cli --catalog hive --tenant <租户名> --schema default
```

- `--tenant` 写新建的叶子租户名，不是 `default`。
- `hetu-cli --execute "SQL"` 这版包装脚本会静默返回 0 而没有任何输出，**用标准输入交互方式**执行。
- `exit` 不是 SQL，最后一行会报 `mismatched input 'exit'`，无害。
- 建表时 `with (location='obs://…/目录')`，Trino 会在 location 后再拼一级表名；不带 location 的托管表默认落在 OBS 仓库路径下，
  可用 Hive 的 `desc formatted <表>` 看到 Location 确认。
- 实例 WebUI 是 Trino 的集群概览，没有 SQL 编辑器。

**要问用户的事**（部署 HetuEngine 存算分离前必须说明并由用户选）：

| 事项 | 为什么要用户选 |
|------|----------------|
| 计算实例落在哪 | 若集群是"计算实例跑在 HSWorker 节点"的部署形态：**让用户选一个 HSWorker 节点**，并说明该节点会常驻 Coordinator / Worker 进程。若是 MRS 3.7 云集群的 Yarn Service 形态：说明实例是 Yarn 容器，会和任务抢占 NodeManager 节点资源 |
| 用哪个租户 | 新建专用叶子租户，还是用现有租户；占默认资源池的百分比 |
| 实例规格 | Coordinator / Worker 的容器内存、vcore、数量，决定它在 Yarn 上常驻占多少资源 |
| 用哪个用户 | 该用户将获得 HetuEngine 管理员权限（`hetuadmin`），要用户认可 |
| 是否保留运行 | 验证完计算实例是停止、删除还是继续运行 |

---

## HDFS 客户端 · [官方文档](https://support.huaweicloud.com/usermanual-mrs/mrs_01_248996.html)

```bash
cd 客户端安装目录 && source bigdata_env && kinit HDFS组件操作用户
hdfs dfs -ls obs://{{OBS_FS}}/路径
hdfs dfs -mkdir obs://{{OBS_FS}}/hadoop
hdfs dfs -put /opt/test.txt obs://{{OBS_FS}}/hadoop
```

OBS 客户端日志过多影响性能时（HDFS / Yarn 文档均有），在客户端 `HDFS/hadoop/etc/hadoop/log4j.properties` 追加：

```properties
log4j.logger.org.apache.hadoop.fs.obs=WARN
log4j.logger.com.obs=WARN
```

---

## 每个组件对应的 Ranger 用户组（官方示例名）

| 组件 | 用户组（空角色） | 示例用户 | 授权的 OBS 路径 |
|------|------------------|----------|-----------------|
| HDFS 客户端 | `obs_hadoop` | `hadoopuser` | `obs://{{OBS_FS}}/hadoop/` |
| Yarn | `obs_hadoop1` | `hadoopuser1`（关联角色 default） | `obs://{{OBS_FS}}/hadoop1/` |
| Hive | `hiveobs1` | 绑定给业务用户 | Hive 仓库路径 |
| Spark | `obs_spark` | 绑定给业务用户 | 业务路径 |
| Flink | `obs_flink` | 绑定给业务用户 | `obs://{{OBS_FS}}/tmp/flinkjob/` |
| Hudi | `obs_hudi` | 绑定给业务用户 | `obs://{{OBS_FS}}/cow_table/` |
| Impala | 复用 Hive（`hive` 组需先在 Ranger 建 Role，或 `hiveobs1`） | | 仓库路径 |
| CDL（如部署） | `obs_cdl` | `cdluser` | `obs://{{OBS_FS}}/cdldata/` |
