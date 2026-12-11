# 节点操作（SSH / 客户端 / 验证命令）

## 三个助手

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"

# 1) 跑客户端命令：自动 source 内置客户端、以 omm 身份执行、按需先 kinit（密码经 SSH 标准输入喂给 kinit，不进命令行）
& "$s\node-client.ps1" -User <USER> -PasswordFile testuser_pass.txt -Cmd 'hdfs dfs -ls obs://<OBS_FS>/user/<USER>/'
& "$s\node-client.ps1" -Cmd 'ls /opt/Bigdata/client'                      # 不需要 Kerberos 的命令

# 2) 执行任意远端 shell（多行用 here-string；命令含中文时自动走 base64 传过去再解码）
& "$s\mrs-ssh.ps1" -Cmd @'
hostname; cat /opt/VERSION
'@
& "$s\mrs-ssh.ps1" -ScriptFile C:\path\to\script.sh -TimeoutSec 600     # 长任务调大超时

# 3) 传 / 取文件
& "$s\mrs-scp.ps1" put  C:\local\a.sh   /tmp/a.sh
& "$s\mrs-scp.ps1" get  /var/log/x.log   C:\out\x.log
```

连接信息来自纯文本文件（每文件一个值），默认目录 `%USERPROFILE%\.mrs\cred`（或 `$env:MRS_CRED_DIR`）：
`node_host.txt`、`node_user.txt`、`node_pass.txt`、`mgr_user.txt`、`mgr_pass.txt` 等。密码不出现在命令行里，
也不要把它们写进 skill、报告或聊天记录。

`node-client.ps1` 的输出末尾有 `exit=<退出码>`；长作业（beeline 插入、spark-sql、Flink 提交）不要用它前台等，
按下面的写法在节点上 `nohup … &` 后轮询日志。`Invoke-SSHCommand` 有超时，前台最多等十几分钟。

## 集群内的固定约定（MRS 3.x 实测）

| 事项 | 做法 |
|------|------|
| 节点之间免密 | root 之间**不**互信。用 `su - omm -c "ssh -o BatchMode=yes <内网IP> '<命令>'"`，omm 全集群免密 |
| 全部节点内网 IP | master1 的 `/etc/hosts` 里 `node-master*` / `node-group*` / `node-core*` 行；或 `mgr-cluster.ps1 -Action Status` 对应接口里的 `deployedHostIp` |
| 跑客户端命令 | `node-client.ps1`（内部是 `su - omm -c 'source /opt/Bigdata/client/bigdata_env; …'`，集群自带内置客户端在 `/opt/Bigdata/client`） |
| Kerberos 认证（非交互） | `node-client.ps1 -User <用户> -PasswordFile <该用户的密码文件>`。用完自动 `kdestroy` |
| Manager admin 能否 kinit | 能，密码就是 Manager 登录密码（`-PasswordFile mgr_pass.txt`）。但 admin 不能用来验证 Ranger OBS 鉴权 |
| 刷新内置客户端 | 主 OMS 节点上 `su - omm -c 'sh /opt/executor/bin/refresh-client-config.sh'`。主 OMS 节点 = Manager 浮点 IP 所在的那台（`ss -ltnp \| grep 9022`） |
| 运行时配置文件 | `/opt/Bigdata/FusionInsight_<Svc>_<ver>/<n>_<Role>/etc/*.xml`。Manager 保存后**不会**立即变化，重启实例时才重新生成 |
| 组件包元数据 | `/opt/Bigdata/components/current/<Svc>/configurations.xml` 是默认值模板，不是运行值 |
| Guardian 实例 | TokenServer 可能不在 master1：`ps -ef \| grep -i tokenserver`，或 `su - omm -c "ssh <ip> '…'"`。日志在 `/var/log/Bigdata/guardian/token-server/` |
| Manager 服务端日志 | 主 OMS 节点 `/var/log/Bigdata/tomcat/web.log`（接口报错原因都在这里，含中文错误说明）、`web_root.log`（参数校验）、`catalina.out`（CAS 登录） |
| 节点上可用的工具 | 有 `python3`、JDK 8/17/21（`/opt/Bigdata/common/runtime0/`）；**没有** `strings`、`git` |

## 新用户首次登录必须改密（实跑验证）

在 Manager 里新建的用户（以及被管理员重置过密码的用户），第一次 kinit 会报 `Password expired. You must change it now.`。
不要用 kpasswd 一步步试，直接调 Manager 的自助改密接口：

```powershell
& "$s\mgr-user.ps1" -Action ChangePassword -Name <USER> -UserFile testuser_user.txt -PasswordFile testuser_pass.txt -SavePassword
```

新密码随机生成并立刻写回 `-PasswordFile`；执行后 `node-client.ps1` 就能 kinit 了。
`node-client.ps1` 遇到未改密的用户会直接报同样的提示，不会卡住。

另有两个与 OBS 无关、但业务用户跑 Hive 必须满足的前提：属于内置组 `hive`（否则 HDFS `/tmp/hive-scratch` 无执行权限），
属于内置组 `hadoop`（否则 `cannot submit application to queue root.default, ACL check failed`）。一条命令追加：
`mgr-user.ps1 -Action Set -Name <USER> -AddGroups 'hive,hadoop'`。NameNode、ResourceManager 按本机 `id` 解析组并缓存约 5 分钟，改组后要等缓存过期。

## 刷新内置客户端（实跑验证）

```powershell
& "$s\mrs-ssh.ps1" -Cmd 'su - omm -c "cd /tmp && sh /opt/executor/bin/refresh-client-config.sh"'
```

成功时最后两行是 `refresh config for default client successful.` / `Success to refresh config for default client.`，约 15 秒。
它会按服务端配置重新生成 `/opt/Bigdata/client`，所以 Hive、Spark 客户端里跟着服务端走的参数会自动更新；
手工加的客户端配置（Flink、Hudi）会被覆盖，需要重做。

## Guardian 生效后的 OBS 访问（实跑验证）

```powershell
& "$s\node-client.ps1" -User <USER> -PasswordFile testuser_pass.txt -TimeoutSec 300 -Cmd @'
F=obs://<OBS_FS>
hdfs dfs -mkdir -p $F/<已授权目录>/sub1
echo hello > /tmp/t.txt; hdfs dfs -put -f /tmp/t.txt $F/<已授权目录>/
hdfs dfs -cat $F/<已授权目录>/t.txt
hdfs dfs -ls $F/<策略外目录>/          # 预期 403 AccessDenied
rm -f /tmp/t.txt
'@
```

正常输出里会夹着 `Do rpc request with user: <用户>`、`INFO obs.OBSFileSystem` 一类的日志，不是错误，按需用 `grep -v "INFO\|DEBUG"` 过滤。
`ls:` 行以 `ResponseCode[403],ErrorCode[AccessDenied]` 结尾就是被 Ranger 拒绝。

## Hive / Spark 验证（实跑验证）

短的（建库、查元数据）直接跑：

```powershell
& "$s\node-client.ps1" -User <USER> -PasswordFile testuser_pass.txt -TimeoutSec 500 -Cmd 'timeout 420 beeline -e "create database if not exists obsdb1; show create database obsdb1;" 2>&1 | grep -i "LOCATION\|ERROR\|succeeded"'
```

输出的 `LOCATION 'obs://<OBS_FS>/user/hive/warehouse/obsdb1.db'` 即通过。插入和查询会提交作业，放到后台并轮询——写成脚本传上去执行，避免嵌套引号：

```bash
cat > /tmp/hive_dml.sh <<'EOF'
source /opt/Bigdata/client/bigdata_env
cd /tmp
echo '<密码>' | kinit <USER>
beeline -e "insert into obsdb1.t1 values(1,111); select * from obsdb1.t1;"
echo BEELINE_EXIT=$?
EOF
nohup setsid bash -c "su - omm -c 'bash /tmp/hive_dml.sh'" > /tmp/hive_dml.log 2>&1 < /dev/null &
```

脚本里的密码不要明文落盘，用 keytab：`mgr-user.ps1 -Action ExportKeytab -Name <USER>` 导出后，在节点上
`tar -xf <包> -C <私有目录>`，脚本里 `kinit -kt <私有目录>/user.keytab <USER>`。后台脚本还要**开私有票据缓存**
（`export KRB5CCNAME=/tmp/krb5cc_<作业名>`，结束时 `kdestroy` 并删掉）：节点上的客户端命令都以 omm 运行、默认共用一个票据缓存，
`node-client.ps1` 已经这样做，手写的后台脚本不做的话，别处一次 `kdestroy` 就会让它中途认证失败。Spark 同理：
`spark-sql --master yarn -e "create table if not exists obsdb1.s1(a int); insert into obsdb1.s1 values(10); select * from obsdb1.s1;"`。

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
