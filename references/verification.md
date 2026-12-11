# 验证（Verification）

每一层单独验证，失败时先定位是哪一层（见 [troubleshooting.md](troubleshooting.md) 的分层表）。
下面的 `<OBS_FS>`、`<测试用户>` 按实际替换。命令都在客户端节点上以 omm 执行，统一通过 `node-client.ps1`
（自动 source 客户端、自动 kinit，密码取自凭据文件，不出现在命令行里）：

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"
& "$s\node-client.ps1" -User <USER> -PasswordFile testuser_pass.txt -TimeoutSec 300 -Cmd '<客户端命令>'
```

会提交 Yarn 作业的命令（Hive 插入、spark-sql、Flink、Hudi）按 [node-recipes.md](node-recipes.md) 的写法放后台并轮询日志。

## L1 IAM 代理（不碰集群）

节点上运行 `scripts/iam-assume-check/run.sh`：候选委托名返回 `HTTP 201 token=yes` 即通过。

## L2 Guardian 取凭据

```powershell
& "$s\node-client.ps1" -User admin -PasswordFile mgr_pass.txt -TimeoutSec 240 -Cmd 'hdfs dfs -ls obs://<OBS_FS>/ 2>&1 | grep -v "INFO\|DEBUG" | tail -15'
```

| 现象 | 含义 |
|------|------|
| 列出根目录下的目录 | Guardian → IAM → OBS 链路通 |
| 访问子目录 `403 AccessDenied` | 正常：admin 的内置角色/组不参与 OBS 授权 |
| `403` 且根目录也列不了 | 策略/标签未生效，或 OBS 侧 AccessLabel 未开通 |
| `No credentials` / `initializing … ResponseCode[-1]` | 没有 Kerberos 票据，先 kinit |

Guardian 侧证据（TokenServer 日志，实例所在节点）：

```bash
su - omm -c "ssh <TokenServer节点> 'ls -t /var/log/Bigdata/guardian/token-server/*.log | head -1 | xargs grep -h -i -E \"assume_role|GetSecurityKey\" | tail -5'"
```

日志里的 IAM 请求体是脱敏的（`*****#*#*****`），能看到 `"methods":["assume_role"]` 和 `agency_name` 即可。

## L3 Ranger OBS 路径鉴权（用业务用户）

```powershell
& "$s\node-client.ps1" -User <USER> -PasswordFile testuser_pass.txt -TimeoutSec 300 -Cmd @'
F=obs://<OBS_FS>
hdfs dfs -mkdir -p $F/<已授权目录>/sub1        # 期望成功
echo hello > /tmp/t.txt; hdfs dfs -put -f /tmp/t.txt $F/<已授权目录>/
hdfs dfs -cat $F/<已授权目录>/t.txt              # 期望 hello
hdfs dfs -ls $F/<策略外目录>/ 2>&1 | tail -2     # 期望 403 AccessDenied
rm -f /tmp/t.txt
'@
```

四项全部符合期望才算通过：策略内的读、写、递归子目录可用，策略外被拒。

## L4 Hive

前提：业务用户属于内置组 `hive`、`hadoop`，且有 Ranger Hive 策略（或走级联授权）：

```powershell
& "$s\ranger-policy.ps1" -Action Create -Service Hive -Name <GROUP>_hive_policy -Groups <GROUP> -Database obsdb1 -Permissions select,update,create,drop,alter,index,lock,all
& "$s\node-client.ps1" -User <USER> -PasswordFile testuser_pass.txt -TimeoutSec 500 -Cmd 'timeout 420 beeline -e "create database if not exists obsdb1; show create database obsdb1;" 2>&1 | grep -i "LOCATION\|ERROR" | head -5'
```

- 通过：`Location` 是 `obs://<OBS_FS>/user/hive/warehouse/obsdb1.db`。
- 再执行建表、插入、查询（插入会提交 Yarn 作业，间接验证 OBS 委托令牌；放后台跑）：

```bash
timeout 900 beeline -e "create table if not exists obsdb1.t1(id int, name string); insert into obsdb1.t1 values(1,'a'); select * from obsdb1.t1;"
```

## L5 Spark

```bash
spark-sql --master yarn -e "create table if not exists obsdb1.s1(a int); insert into obsdb1.s1 values(10); select * from obsdb1.s1;"
spark-beeline -e "create table if not exists obsdb1.b1(a int); insert into obsdb1.b1 select 40; select * from obsdb1.b1;"
```

两个入口都要过；`hdfs dfs -ls obs://<OBS_FS>/user/hive/warehouse/obsdb1.db/` 能看到 `s1`、`b1` 目录。

## L6 MapReduce / Yarn

```bash
yarn jar <hadoop-mapreduce-examples.jar> teragen 1000 obs://<OBS_FS>/<已授权目录>/hadoop1/teragen1
hadoop distcp obs://<OBS_FS>/<已授权目录>/hadoop1/teragen1 /tmp
yarn jar <hadoop-mapreduce-examples.jar> pi -Dmapreduce.job.hdfs-servers=hdfs://hacluster \
  -Dyarn.app.mapreduce.am.staging-dir=/<OBS 上已授权目录>/staging -fs obs://<OBS_FS> 1 1
```

第三条按官方原样（不带暂存目录参数）会因 OBS `/tmp` 无策略而 403，带上暂存目录才通过。日志里的 `Got dt for obs://…` 是委托令牌已取到的证据。

## L7 Impala

```bash
cat /opt/Bigdata/common/runtime/security/cert/ca.crt /opt/Bigdata/common/runtime/security/cert/sslservercert.crt > /tmp/impala_ca.pem && chmod 644 /tmp/impala_ca.pem
A="-i <impalad IP>:21050 -k --ssl --ca_cert /tmp/impala_ca.pem"
impala-shell $A -q "invalidate metadata obsdb1.t1;"
impala-shell $A -c -f /tmp/impala.sql       # select * from obsdb1.t1; create table obsdb1.i1(a int); insert …; select …
```

Hive 写的表 Impala 能读到、Impala 自己写的表 Hive 也能读到，才算 Hive MetaStore 方式对接成功。

## L8 Flink

按 [components.md](components.md) Flink 一节准备好私有配置目录后提交 WordCount：

- 客户端日志只有 `Submitted application application_…`，`yarn application -list -appStates ALL | grep <id>` 为 `FINISHED / SUCCEEDED`。
- `hdfs dfs -cat <输出文件>` 得到词频。

## L9 Hudi

`printf ':quit\n' | spark-shell --master yarn -i /tmp/hudi.scala`，日志里出现 `HUDI_COUNT=10`。不要看退出码。

## L10 HetuEngine

前提：叶子租户、带 `hetuadmin` / `hetuuser` 组并绑定租户角色的用户、Ranger 的 HetuEngine 策略、完整客户端里的 `hetu-cli`、运行中的计算实例。
准备步骤全在 [components.md](components.md) 的 HetuEngine 一节，都是脚本；**第一次做之前要把选项讲给用户并由用户选**，创建计算实例的命令要等用户同意后才带 `-Confirmed`。

```powershell
& "$s\hsconsole.ps1" -Action Whoami                       # role 必须是 admin，且可用租户里有目标租户
& "$s\hsconsole.ps1" -Action List                         # 目标租户下有一个 RUNNING 的计算实例
```

查询用完整客户端（`/opt/hadoopclient`），在节点上以后台脚本执行：认证用导出的 keytab（`mgr-user.ps1 -Action ExportKeytab -Name <业务用户>`）和私有票据缓存。

```bash
source /opt/hadoopclient/bigdata_env && source /opt/hadoopclient/HetuEngine/component_env
export KRB5CCNAME=/tmp/<私有目录>/cc && kinit -kt /tmp/<私有目录>/user.keytab <业务用户>
printf "show schemas in hive;\nselect * from hive.<库>.<表>;\ncreate table hive.<库>.h1(name string) with (location='obs://<OBS_FS>/user/hive/warehouse/<库>.db/h1');\ninsert into hive.<库>.h1 values ('x');\nselect * from hive.<库>.h1;\ncreate table hive.<库>.h2(id int);\ninsert into hive.<库>.h2 values (7);\nselect * from hive.<库>.h2;\nexit;\n" \
  | hetu-cli --catalog hive --tenant <叶子租户名> --schema default
```

全部语句返回结果即通过（最后一句 `mismatched input 'exit'` 无害，但退出码因此是 1，不要拿退出码判成败）。
再用 Hive 的 `desc formatted <库>.h2` 确认不带路径建的表 Location 在 OBS 上。
**同一个 shell 里不要先后 source 两个客户端的 `bigdata_env`**：后者会把 `KRB5CCNAME` 改回它自己的默认缓存，之后的命令就找不到刚才的票据。要换客户端就另开一步、重新 `kinit`。

## 回归检查

- Manager 告警：`mgr-cluster.ps1 -Action Alarms`，对比操作前记录的告警，区分既有告警与本次引入。
- 各服务"配置状态"为"已同步"、"运行状态"为"良好"：`mgr-cluster.ps1 -Action Status`。
- 改过的客户端文件在刷新内置客户端后仍然生效（`refresh-client-config.sh` 会覆盖手工改动）。
- 验证过程中新建的计算实例、租户、客户端目录是否保留，要向用户交代。

## 实跑的验证结果

- 2026-12-10，前一个集群（页面方式配置）：全部以业务用户 `<USER>` 执行，L1～L10 全部通过。
- 2026-12-11，重建的集群 <CLUSTER>（接口方式配置）：L1～L10 全部通过，见 [verification-log.md](verification-log.md)。
