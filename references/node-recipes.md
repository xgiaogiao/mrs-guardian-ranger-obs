# 节点操作（SSH / 客户端 / 验证命令）

## 两个助手

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"

# 执行远端 shell（多行用 here-string；命令含中文时自动走 base64 传过去再解码）
& "$s\mrs-ssh.ps1" -Cmd @'
hostname; cat /opt/VERSION
'@
& "$s\mrs-ssh.ps1" -ScriptFile C:\path\to\script.sh -TimeoutSec 600     # 长任务调大超时

# 传 / 取文件
& "$s\mrs-scp.ps1" put  C:\local\a.sh   /tmp/a.sh
& "$s\mrs-scp.ps1" get  /var/log/x.log   C:\out\x.log
```

连接信息来自纯文本文件（每文件一个值），默认目录 `%USERPROFILE%\.mrs\cred`（或 `$env:MRS_CRED_DIR`）：
`node_host.txt`、`node_user.txt`、`node_pass.txt`、`mgr_user.txt`、`mgr_pass.txt`。密码不出现在命令行里，
也不要把它们写进 skill、报告或聊天记录。

`Invoke-SSHCommand` 有超时，前台最多等十几分钟。更长的任务（服务重启、刷新全部客户端）要么放到 Manager 里做，
要么在节点上 `nohup … &` 后轮询日志。

## 集群内的固定约定（MRS 3.x 实测）

| 事项 | 做法 |
|------|------|
| 节点之间免密 | root 之间**不**互信。用 `su - omm -c "ssh -o BatchMode=yes <内网IP> '<命令>'"`，omm 全集群免密 |
| 全部节点内网 IP | master1 的 `/etc/hosts` 里 `node-master*` / `node-group*` / `node-core*` 行 |
| 跑客户端命令 | `su - omm -c 'source /opt/Bigdata/client/bigdata_env; <命令>'`（集群自带内置客户端在 `/opt/Bigdata/client`） |
| Kerberos 认证（非交互） | `su - omm -c '…; echo "<密码>" | kinit 用户'`。SSH exec 通道没有 tty，kinit 会从 stdin 读密码。用完 `kdestroy` |
| Manager admin 能否 kinit | 能，密码就是 Manager 登录密码（principal `admin@<集群ID大写>.COM`）。但 admin 不能用来验证 Ranger OBS 鉴权 |
| 刷新内置客户端 | 主 OMS 节点上 `su - omm -c 'sh /opt/executor/bin/refresh-client-config.sh'`。主 OMS 节点 = Manager 浮点 IP 所在的那台（`ss -ltnp \| grep 9022`） |
| 运行时配置文件 | `/opt/Bigdata/FusionInsight_<Svc>_<ver>/<n>_<Role>/etc/*.xml`。Manager 保存后**不会**立即变化，重启实例时才重新生成 |
| 组件包元数据 | `/opt/Bigdata/components/current/<Svc>/configurations.xml` 是默认值模板，不是运行值 |
| Guardian 实例 | TokenServer 可能不在 master1：`ps -ef \| grep -i tokenserver`，或 `su - omm -c "ssh <ip> '…'"`。日志在 `/var/log/Bigdata/guardian/token-server/` |
| 节点上可用的工具 | 有 `python3`、JDK 8/17/21（`/opt/Bigdata/common/runtime0/`）；**没有** `strings`、`git` |

## 执行作业前先认证

```bash
su - omm -c 'source /opt/Bigdata/client/bigdata_env; cd /tmp; echo "<密码>" | kinit <用户> >/dev/null 2>&1; klist | head -4'
```

输出里有 `Default principal: <用户>@…` 和 `Valid starting` 即认证成功。安全模式下任何 `hdfs dfs obs://…`、
beeline、spark-sql 之前都必须先 kinit，否则报 `No credentials provided` 之类。

## 查看运行中的 Yarn 作业

```bash
su - omm -c 'source /opt/Bigdata/client/bigdata_env; echo "<密码>" | kinit admin >/dev/null 2>&1; cd /tmp; yarn application -list -appStates RUNNING,ACCEPTED 2>&1 | grep -E "Total number|application_[0-9]"'
```

## 新用户首次登录必须改密（实跑验证）

在 Manager 里新建的用户，第一次 kinit 会报 `Password expired. You must change it now.`，随后
`kinit: Cannot read password while getting initial credentials`。非交互通道下用 kpasswd 完成首登改密：

```bash
printf '<旧密码>\n<新密码>\n<新密码>\n' | kpasswd <用户>     # 输出 Password changed.
echo '<新密码>' | kinit <用户>                               # 之后正常
```

把新密码写回 cred 目录。另有两个与 OBS 无关、但业务用户跑 Hive 必须满足的前提：属于内置组 `hive`（否则 HDFS
`/tmp/hive-scratch` 无执行权限），属于内置组 `hadoop`（否则 `cannot submit application to queue root.default, ACL check failed`）。
在 Manager 里给用户追加这两个组。NameNode、ResourceManager 按本机 `id` 解析组并缓存约 5 分钟，改组后要等各节点同步完并等缓存过期。

## 刷新内置客户端（实跑验证）

```bash
su - omm -c 'cd /tmp && sh /opt/executor/bin/refresh-client-config.sh'
```

成功时最后两行是 `refresh config for default client successful.` / `Success to refresh config for default client.`，约 15 秒。
它会按服务端配置重新生成 `/opt/Bigdata/client`，所以 Hive、Spark 客户端里跟着服务端走的参数会自动更新；
手工加的客户端配置（Flink、Hudi）会被覆盖，需要重做。

## Guardian 生效后的 OBS 访问（实跑验证）

```bash
su - omm <<'EOF'
source /opt/Bigdata/client/bigdata_env
cd /tmp
echo '<业务用户密码>' | kinit <业务用户>
hdfs dfs -mkdir -p obs://<OBS_FS>/<已授权目录>/sub1
echo hello > /tmp/t.txt; hdfs dfs -put -f /tmp/t.txt obs://<OBS_FS>/<已授权目录>/
hdfs dfs -cat obs://<OBS_FS>/<已授权目录>/t.txt
hdfs dfs -ls obs://<OBS_FS>/<策略外目录>/          # 预期 403 AccessDenied
EOF
```

正常输出里会夹着 `Do rpc request with user: <用户>` 一类的 TokenServer 客户端日志，不是错误。
`ls:` 行以 `ResponseCode[403],ErrorCode[AccessDenied]` 结尾就是被 Ranger 拒绝。

## Hive / Spark 验证（实跑验证）

```bash
timeout 420 beeline -e "create database if not exists obsdb1; show create database obsdb1;"
```

输出的 `LOCATION 'obs://<OBS_FS>/user/hive/warehouse/obsdb1.db'` 即通过。插入和查询会提交作业，放到后台并轮询：

```bash
nohup setsid bash -c "source /opt/Bigdata/client/bigdata_env; cd /tmp; echo '<密码>' | kinit <用户>; \
  beeline -e \"insert into obsdb1.t1 values(1,111); select * from obsdb1.t1;\"; echo BEELINE_EXIT=\$?" \
  > /tmp/hive_dml.log 2>&1 < /dev/null &
```

Spark 同理：`spark-sql --master yarn -e "create table if not exists obsdb1.s1(a int); insert into obsdb1.s1 values(10); select * from obsdb1.s1;"`。

## 改客户端配置并分发到各节点（实跑验证）

客户端只装在 master 节点。把要执行的步骤写成脚本再分发，避免嵌套引号：

```bash
cat > /tmp/edit.sh <<'EOF'
C=/opt/Bigdata/client
cp -p $C/Flink/flink/conf/flink-conf.yaml $C/Flink/flink/conf/flink-conf.yaml.bak_obs_20261210
grep -q "^security.kerberos.access.hadoopFileSystems:" $C/Flink/flink/conf/flink-conf.yaml || \
  echo "security.kerberos.access.hadoopFileSystems: hdfs://hacluster;obs://<OBS_FS>" >> $C/Flink/flink/conf/flink-conf.yaml
EOF
su - omm -c "bash /tmp/edit.sh"                                                   # 本机
su - omm -c "ssh -o BatchMode=yes <其他master内网IP> bash -s < /tmp/edit.sh"      # 其他 master
```

## 核对配置是否真的下发（实跑验证）

| 内容 | 位置 |
|------|------|
| Guardian 运行值 | TokenServer 所在节点 `/opt/Bigdata/FusionInsight_Guardian_8.7.0/1_17_TokenServer/etc/token-server.xml` |
| 各服务的 OBS 令牌参数 | `/opt/Bigdata/FusionInsight_HD_8.7.0/1_13_HiveServer/etc/core-site.xml` 等 |
| Hive 仓库路径 | `1_13_MetaStore/etc/hivemetastore-site.xml`、客户端 `Hive/config/` 与 `Hive/HCatalog/conf/` 的 `hivemetastore-site.xml` |
| Spark 自定义参数 | `/opt/Bigdata/FusionInsight_Spark_8.7.0/1_14_SparkResource|1_14_JDBCServer/etc/spark-defaults.conf`（在 master2/3） |
| MapReduce 自定义参数 | `/opt/Bigdata/FusionInsight_HD_8.7.0/1_3_JobHistoryServer/etc/core-site.xml`（master2/3） |
| Impala 仓库路径 | `/opt/Bigdata/FusionInsight_Impala_8.7.0/1_18_*/etc/hive-site.xml`（Catalog/StateStore 在 master2，Impalad 在 core 节点） |

角色不在 master1 上时，用 `su - omm -c "ssh <ip> '…'"` 去对应节点看。
