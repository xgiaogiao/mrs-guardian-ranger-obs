# 验证（Verification）

每一层单独验证，失败时先定位是哪一层（见 [troubleshooting.md](troubleshooting.md) 的分层表）。
下面的 `<密码>`、`<OBS_FS>`、`<测试用户>` 按实际替换；命令都在客户端节点上以 omm 执行。

## L1 IAM 代理（不碰集群）

节点上运行 `scripts/iam-assume-check/run.sh`：候选委托名返回 `HTTP 201 token=yes` 即通过。

## L2 Guardian 取凭据

```bash
su - omm -c 'source /opt/Bigdata/client/bigdata_env; echo "<admin密码>" | kinit admin; cd /tmp; hdfs dfs -ls obs://<OBS_FS>/'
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

```bash
su - omm <<'EOF'
source /opt/Bigdata/client/bigdata_env
cd /tmp
echo "<测试用户密码>" | kinit <测试用户>
hdfs dfs -mkdir -p obs://<OBS_FS>/<已授权目录>/sub1        # 期望成功
echo hello > /tmp/t.txt; hdfs dfs -put -f /tmp/t.txt obs://<OBS_FS>/<已授权目录>/
hdfs dfs -cat obs://<OBS_FS>/<已授权目录>/t.txt              # 期望 hello
hdfs dfs -ls obs://<OBS_FS>/<策略外目录>/                   # 期望 403 AccessDenied
EOF
```

四项全部符合期望才算通过：策略内的读、写、递归子目录可用，策略外被拒。

## L4 Hive

前提：业务用户属于内置组 `hive`，且有 Ranger Hive 策略（或走级联授权）。

```bash
timeout 420 beeline -e "create database if not exists obsdb1; show create database obsdb1;"
```

- 通过：`Location` 是 `obs://<OBS_FS>/user/hive/warehouse/obsdb1.db`。
- 再执行建表、插入、查询（插入会提交 Yarn 作业，间接验证 OBS 委托令牌）：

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
准备步骤全在 [components.md](components.md) 的 HetuEngine 一节，第一次做之前要把选项讲给用户并由用户选。

```bash
cd /opt/hadoopclient && source bigdata_env && source HetuEngine/component_env
kinit <业务用户>
printf "show schemas in hive;\nselect * from hive.<库>.<表>;\ncreate table hive.<库>.h1(name string) with (location='obs://<OBS_FS>/user/hive/warehouse/<库>.db/h1');\ninsert into hive.<库>.h1 values ('x');\nselect * from hive.<库>.h1;\ncreate table hive.<库>.h2(id int);\nexit;\n" \
  | hetu-cli --catalog hive --tenant <叶子租户名> --schema default
```

全部语句返回结果即通过；再用 Hive 的 `desc formatted <库>.h2` 确认不带路径建的表 Location 在 OBS 上。

## 回归检查

- Manager 首页告警：对比操作前记录的告警，区分既有告警与本次引入。
- 各服务"配置状态"为"已同步"，"运行状态"为"良好"。
- 改过的客户端文件在刷新内置客户端后仍然生效（`refresh-client-config.sh` 会覆盖手工改动）。
- 验证过程中新建的计算实例、租户、客户端目录是否保留，要向用户交代。

## 这次实跑的验证结果（2026-12-10，<CLUSTER>）

全部以业务用户 `<USER>` 执行，逐项结果见 [verification-log.md](verification-log.md)。L1～L10 全部通过。
