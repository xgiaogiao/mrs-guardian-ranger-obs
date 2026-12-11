# Manager 与 Ranger 的接口用法（不开浏览器）

本技能对 MRS Manager 和 Ranger 的全部操作都走它们自己的 REST 接口，由 `scripts/mgr-api.ps1` 统一封装；节点上的操作走 SSH。
**不需要浏览器，也不需要 agent-browser**。只有在接口随版本失效时才退回页面方式（见文末）。

本页是查接口细节和踩坑时用的；日常只需按 [SKILL.md](../SKILL.md) 的工作流调用脚本。2026-12-11 在 MRS-3.7.0-LTS 上逐项实跑验证。

## 两条接口通道

| 通道 | 地址 | 身份 | 用途 |
|------|------|------|------|
| Manager REST | `https://<EIP>:9022/mrsmanager/api/v2/...` | Manager 用户（一般 admin） | 服务配置、同步/重启、用户组、租户、客户端、告警 |
| Ranger REST | `https://<EIP>:9022/mrsranger/service/public/v2/api/...`（Knox 网关） | **必须是 rangeradmin** | Ranger 策略 |

接口没有公开文档，本文的路由和请求体是从 Manager 前端 JS 包里读出来并实跑确认的。Manager 升级后如果某项失效，
用同样办法重新找：`index.html` 引用的 `main.*.js` 加上 `runtime.*.js` 里登记的 17 个延迟加载块，搜接口路径即可。

## 登录与鉴权（`mgr-api.ps1` 已封装，这里只讲原理）

```
GET  /mrsmanager/                 → 302 到 /mrscas/login?service=…，页面隐藏域里有 lt
POST /mrscas/login?service=…      → 表单 username / password / lt / _eventId=submit（密码明文即可）
                                  → 302 Location: /mrsmanager/cas_security_check.htm?ticket=ST-…（下发 Cookie TGC，path=/mrscas）
GET  /mrsmanager/cas_security_check.htm?ticket=… → 200（下发 JSESSIONID，path=/mrsmanager）
POST /api/v2/session/login_check  → {"token":"…32 位…","needOTP":false,"pwdExpired":false,…}
```

之后每个请求都要带 **`X-HW-FI-Auth-Token: <token>` 请求头，同时带 `FI_Auth_Token=<token>` Cookie**（双提交）。只带请求头不带 Cookie 一律 403——这是纯 HTTP 方式最初卡住的地方。

- **会话缓存**：登录后把 Cookie 和 token 存到凭据目录的 `mgr_session_<用户>.json`，下次调用先探测 `/session/user`，失效才重登。Manager 会话空闲约 10～15 分钟过期；接口返回 401/403 时客户端会自动重登一次再重试。
- **密码的传输格式**：Manager 前端不直接发明文，而是发 `123 个随机字符 + base64(密码) + 125 个随机字符`，并配 `isEncoded: true`。危险操作（重启、停止、重置密码）把这个值放进 **`operation-auth`** 请求头，等同于页面上的"验证身份"弹窗。`Get-MgrOpAuthHeaders` 生成它。
- **首登用户**：CAS 认证通过但不发票据，而是返回一个跳转页（内容含 `loginModifyPassword`）。此时直接调改密接口即可，见"密码"一节。
- **User-Agent 必须全流程一致且不是浏览器**：网关只对浏览器型 UA 发起 CAS 单点重定向；而 Ranger 应用对浏览器型 UA 和 WindowsPowerShell 的默认 UA 的请求直接回空 400。`mgr-api.ps1` 的做法是：登录和业务请求用 `mrs-skill/1.0 (mgr-api.ps1)`，第一次访问 `/mrsranger` 时先用浏览器型 UA 做一次 GET 建立网关会话。
- **Content-Type 用 `application/json`**：带 `; charset=UTF-8` 时经网关到 Ranger 会被拒（空 404/400）。
- rangeradmin 这类账号没有"集群"权限，调 `/clusters` 是 403；客户端对它不解析集群 id，集群级接口自然不可用。

## 命令（保存、同步、重启都是异步命令）

所有写操作返回 `{"commandId": N}`，然后轮询：

```
GET /api/v2/commands/{id}?include_details=true
→ {"id":12,"name":"重启配置过期的实例","state":"INPROGRESS|SUCCESS|FAILED|…",
   "steps":[{"name":"…","title":"校验请求参数","state":"SUCCESS","progress":100,"beginTime":"…","detailMessage":"…日志…"}]}
```

**以 `state` 为准**（`SUCCESS` 即成功）；这些命令的 `result` 字段是空的。命令路径在顶层，**不带** `/clusters/{cid}` 前缀（带了是 404）。
正在执行的命令：`GET /commands?state=INPROGRESS,ABORTING`。封装：`Wait-MgrCommand`、`Show-MgrCommandResult`（失败步骤自动打印日志尾部）。

## 服务配置（`mgr-service-config.ps1`）

| 动作 | 接口 |
|------|------|
| 读某服务全部参数 | `GET /clusters/{cid}/services/{svc}/configs` → `configurations[]`（服务级）+ `rolesConfigurations[{name, configurations[]}]`（角色级） |
| 保存 | `PUT /clusters/{cid}/configs` |

保存的请求体按 服务 → 角色 → 参数 三层组织，**只放要改的参数**：

```json
{"serviceConfigs":[{"name":"Guardian",
  "roleConfigs":[{"name":"TokenServer","configurations":[
     {"name":"fs.obs.guardian.enabled","value":"true","configFile":"token-server.xml"}]}]}]}
```

- 角色名、参数的 `configFile` 从读接口里取；脚本按参数名自动定位角色，同名参数出现在多个角色时要用 `-Role` 指定。
- 布尔值发 `"true"` / `"false"`；多选枚举发英文逗号拼接的选项名。
- **"自定义"行（expandor 类型）的值**是一个 JSON 数组字符串 `[{"name":"参数","data":"值"}]`，前端发送时把引号转义成 `\"`；
  读回来的值两种形态都可能出现，脚本都兼容。名称为空的对会被前端丢弃，脚本同样丢弃。`-Custom` 一项一对键值。
- 保存只是把值写进 Manager，各服务变为"配置过期"，之后要同步配置并重启配置过期的实例。一次把一个服务的参数改完再保存。

```powershell
mgr-service-config.ps1 -Service Guardian -Filter fs.obs                       # 只读
mgr-service-config.ps1 -Service Guardian -Set @{ '参数' = '值' }               # 预演：打印 旧值 → 新值，不写
mgr-service-config.ps1 -Service Guardian -Set @{ … } -Save                    # 保存并等待命令结束，回读新值
mgr-service-config.ps1 -Service Spark -Custom @{ Role='SparkResource'; Row='custom'; Name='k'; Value='v' } -Save
```

## 同步配置与重启（`mgr-cluster.ps1`）

| 页面动作 | 接口（POST） | 请求体 | 备注 |
|----------|--------------|--------|------|
| 首页 更多 > 同步配置 | `/clusters/{cid}/commands/synchronize_config` | 无 | |
| 服务 更多 > 同步配置 | `/clusters/{cid}/services/{svc}/commands/synchronize_config` | 无 | HetuEngine 改完配置必须单独做 |
| 首页 更多 > 重启配置过期的实例 | `/clusters/{cid}/commands/restart_expired_instances` | 无 | 要 `operation-auth` |
| 重启服务 | `/clusters/{cid}/services/{svc}/commands/restart` | `{"cascadeUpper":false,"upperServices":[]}` | 要 `operation-auth` |
| 启动 / 停止 / 滚动重启 | 同上，末尾换成 `start` / `stop` / `rolling_restart` | 停止和滚动重启要 `operation-auth` | |
| 重启某些实例 | `/clusters/{cid}/services/{svc}/instance_commands/restart` | `{"instances":["50","49"]}` | 要 `operation-auth`；实例 id 来自下表 |
| 同步某些实例 | `…/instance_commands/synchronize_config` | 同上 | |

| 只读 | 接口 |
|------|------|
| 各服务的健康与配置状态 | `GET /clusters/{cid}/services?no_page=true` → `runningStatus`、`configStatus`（`SYNCHRONIZED` / `EXPIRED`）、`roleList[].roleInstances[].deployedHostIp` |
| 轻量服务列表 | `GET /clusters/{cid}/service_list` |
| 实例列表 | `GET /clusters/{cid}/services/{svc}/instances?limit=100&offset=0` → `instances[{id,name,roleName,host:{ip,hostname},runningStatus,configStatus}]` |
| 某服务的告警 | `GET /alarms/clusters/{cid}/services/{svc}/alarms_and_events` → `[{id,level,name,object,occurTime,clearTime,autoClear,…}]`（`clearTime` 为空即未清除） |
| 审计 | `GET /audits?limit=40&offset=0` → `auditItems[{user,startTime,detail,failReason}]` |

```powershell
mgr-cluster.ps1 -Action Status            # 全部服务：健康 / 配置状态
mgr-cluster.ps1 -Action Stale             # 配置过期的服务
mgr-cluster.ps1 -Action Alarms [-Service X] [-All]
mgr-cluster.ps1 -Action Sync [-Service HetuEngine]
mgr-cluster.ps1 -Action RestartStale      # 列出过期服务、要求全部 GOOD 才执行
mgr-cluster.ps1 -Action Restart -Service Hive
mgr-cluster.ps1 -Action RestartRole -Service Ranger -Role RangerAdmin
mgr-cluster.ps1 -Action Command -Id 12 [-Tail 20]
```

重启窗口里 Manager 会产生"X 服务不可用"告警（可自动清除），实例全部 GOOD 后几分钟内自行恢复；开工前把告警记下来，事后才能区分。

## 用户、用户组、密码、凭据（`mgr-user.ps1`）

| 动作 | 接口 | 请求体 / 备注 |
|------|------|---------------|
| 用户列表 / 用户详情 | `GET /permission/users?limit=500&offset=0`、`GET /permission/users/{name}` | 列表只返回普通用户；系统内部账号要用详情接口按名字查 |
| 建用户组 | `POST /permission/user_groups` | `{"name":"<GROUP>","isImaUserGroup":false,"description":"…","userRoles":[],"users":[]}` |
| 建用户 | `POST /permission/users` + 头 `isEncoded: true` | `{"userName","userType":"HM","description","primaryGroup","userGroups":[组名],"userRoles":[角色名],"pwdPolicy":"default","password":<编码>}` |
| 改用户的组 / 角色 | `PUT /permission/users/{name}` | 同上但不含 password，是**完整列表**（脚本按读到的现状合并） |
| 锁定 / 解锁 | `POST /permission/users/{name}/lock`、`/unlock` | |
| **用户自己改密**（含首登） | `PUT /permission/users/{name}/password` + `isEncoded: true` | `{"newPassword":<编码>,"oldPassword":<编码>}`；首登状态下用 CAS 刚建立的会话直接调也行 |
| 管理员重置密码 | `POST /permission/users/{name}/password/reset` + `operation-auth` | `{"newPassword":<编码>}`；**系统内部账号不允许**（500，日志"无法操作系统内部账户"）；重置后该用户下次登录必须改密 |
| 是否首登 | `GET /permission/user/is_first_login?user_name=` | 管理员重置造成的改密要求**不会**体现在这里，以 CAS/`kinit` 的实际提示为准 |
| 导出认证凭据 | `POST /permission/users/{name}/export_keytab` | `{"downloadToServer":true,"downloadKeytabToServer":{"downloadToRemote":false,"keytabPath":"/tmp/<用户>.keytab"}}` → `{"serverIp","keytabPath"}`；文件落在 OMS 节点；内部账号不允许 |
| 角色 | `GET /permission/user_roles`、`GET /permission/user_groups` | |

```powershell
mgr-user.ps1 -Action CreateGroup -Name <GROUP> -Description '…'
mgr-user.ps1 -Action Create -Name <USER> -PrimaryGroup <GROUP> -Groups <GROUP> -Roles default -PasswordFile testuser_pass.txt
mgr-user.ps1 -Action ChangePassword -Name <USER> -UserFile testuser_user.txt -PasswordFile testuser_pass.txt -SavePassword
mgr-user.ps1 -Action Set -Name <USER> -AddGroups 'hive,hadoop'
mgr-user.ps1 -Action ResetPassword -Name <USER> -NewPasswordFile x.txt -PasswordFile testuser_pass.txt -SavePassword
mgr-user.ps1 -Action ExportKeytab -Name <USER>
```

密码永远只在凭据目录的文件里：`ChangePassword` 不给 `-NewPasswordFile` 时生成随机密码，**改密成功后立刻**写回 `-PasswordFile`。

### rangeradmin 的两个事实（实跑踩到）

1. **rangeradmin 是系统内部账号**：admin 不能重置它的密码、不能导出它的凭据，Manager 页面上的"重置密码"同样会被拒。它的密码只能在知道旧密码时自己改。
2. **新集群的 rangeradmin 是首登状态**（`is_first_login` 为 true，初始密码由用户给出）。第一步就是上面的 `ChangePassword`。
   如果它的密码丢了：官方文档《[修改或重置 MRS 集群 admin 用户密码](https://support.huaweicloud.com/usermanual-mrs/admin_guide_000250.html)》的"重置"步骤对它同样适用——
   在 Master1 上 `cd /opt/Bigdata/client && source bigdata_env && kadmin -p kadmin/admin`（MRS 3.x 默认密码 `Admin@123`，首次登录会强制换密码，**换完的密码必须保存，丢了不可找回**），
   然后 `cpw rangeradmin`。重置后用新密码登录 Manager 即可，Ranger 策略照常。

## 租户（`mgr-tenant.ps1`）

| 动作 | 接口 | 备注 |
|------|------|------|
| 租户树 | `GET /tenant/tenants?with_resources=false&with_resources_pool_name=` | 两个参数必须带（可为空）；返回 `tenants[{id,name,roleName,parentId,status,leafTenant,…}]` |
| 调度器模式 | `GET /clusters/{cid}/tenants/calc_resource/scheduler_mode` | `SUPER` 或 `CAPACITY`，决定建租户请求体的形态 |
| 详情 | `GET /clusters/{cid}/tenants/{id}` | 路径里是 **id（UUID）**，用名字是 500 |
| 队列 | `GET /clusters/{cid}/tenants/queue_config_by_page/super_scheduler?parent_tenant_name=&limit=100&offset=0&filter=&with_launcher_job=true` | |
| 新建 | `POST /clusters/{cid}/tenants` | 叶子租户、只有 Yarn 计算资源、不建 HDFS 目录；见脚本 |

## 客户端下载到节点（`mgr-client.ps1`）

| 动作 | 接口 | 备注 |
|------|------|------|
| 可用平台 | `GET /clusters/{cid}/client/platforms` | |
| 生成 | `POST /clusters/{cid}/client/create_asyn` | `{"clientType":"X86_ALL_IN_ONE"|"CONFIG_ONLY","services":["HetuEngine"],"platform":"x86_64","creationPath":"/tmp/FusionInsight-Client/","retainOnServer":true,"downloadToRemote":false,"downloadClientToRemote":{…空串…},"autoDeploy":false,"deployPath":""}` → `{"clientId"}` |
| 进度 | `GET /clusters/{cid}/client/progress/{clientId}` | 每 5 秒一次，`progress` 到 100 后看 `state` 与 `clientInfo{serverIp,clientPath,clientName}` |

## Ranger 策略（`ranger-policy.ps1`，身份 rangeradmin）

| 动作 | 接口 |
|------|------|
| 服务列表 | `GET service` → 本集群为 `obs`(id 1)、`hacluster`(hdfs)、`HetuEngine`(trino)、`Yarn`、`Hive` |
| 服务定义 | `GET servicedef`、`GET servicedef/name/obs` |
| 策略列表 / 详情 | `GET policy`、`GET policy/{id}` |
| 建 / 改 / 删 | `POST policy`、`PUT policy/{id}`、`DELETE policy/{id}` |

请求体是标准的 Ranger 策略 JSON（脚本生成）：`resources`（OBS 是 `path`，带 `isRecursive:true`；Hive 是 `database/table/column`，另有 `url`；HetuEngine 是 `catalog/schema/table/column`）、
`policyItems[{accesses:[{type,isAllowed}],users,groups,roles,conditions,delegateAdmin:false}]`，外加一组空数组字段。
OBS 的权限只有 `read` / `write`；Hive 有 `select,update,create,drop,alter,index,lock,all,read,write,…`；HetuEngine 有 `select,insert,create,drop,delete,use,alter,show,update,…`。
同一条路径不能出现在同一服务的两条策略里（校验错误 3010 `Another policy already exists for matching resource`）。

**Hive 策略要同时带 `table` 和 `column` 两级资源**（都填 `*`）：只有 `database` 一级的策略只匹配库级操作，
`select` / `insert` 这类表级请求会被判无权限——Impala 报 `AuthorizationException: User '…@…' does not have privileges to execute 'SELECT'`，
而 Hive 自己的 beeline 表现不同，容易误判成用户组没同步。`ranger-policy.ps1` 给了 `-Database` 就默认带上这两级；想建只有库级的策略时传 `-Table '' -Column ''`。

```powershell
ranger-policy.ps1 -Action Services
ranger-policy.ps1 -Action Create -Service obs -Name <GROUP>_user_policy -Groups <GROUP> -Paths 'obs://<OBS_FS>/user/<USER>/' -Permissions read,write
ranger-policy.ps1 -Action Create -Service Hive -Name <GROUP>_hive_policy -Groups <GROUP> -Database obsdb1 -Permissions select,update,create,drop,alter,index,lock,all
ranger-policy.ps1 -Action Update -Id 22 -Paths 'obs://<OBS_FS>/user/<USER>/' -Replace     # 收紧路径
ranger-policy.ps1 -Action Delete -Id 22
```

## HSConsole：HetuEngine 计算实例（`hsconsole.ps1`）

HSConsole 是 HetuEngine 自己的 Web 应用，挂在网关的 `/component/HetuEngine/HSConsole/<实例id>/` 下；实例 id 就是 Manager 里 HSConsole 实例的 id
（脚本用 admin 会话自动查，也可用 `-Instance` 指定）。接口前缀是 `<页面路径>/v1/hsconsole/`，响应统一为 `{"result":"success","content":…,"code":null,"msg":null}`。
它的鉴权规则和 Manager、Ranger 都不一样：

| 动作 | 接口 | 说明 |
|------|------|------|
| 取会话令牌 | `GET session/token` → `{"token":"…"}` | **调过它之后，每个请求头 `X-HW-FI-Auth-Token` 必须带这个令牌**，带 Manager 的令牌是 403；另带 `X-Language: zh-cn` |
| 身份与可用租户 | `GET clusters/user_info` → `content.auth`（`admin` / `hetuuser` / `ordinary`）、`GET clusters/tenants` → `{租户名: true/false}` | 只有 `admin` 能创建实例；`clusters/tenants` 为 false 表示该租户**已有计算实例**、不能再建（一个租户一个实例） |
| 每个租户的实例数 | `GET clusters/tenant_info?sort=asc&condition=tenant&size=50&page=0&filterType=tenant&filterContent=` | |
| 实例列表 | `GET clusters?page=0&size=100[&tenant=<租户>]` → `content.clusters[{computerClusterId,name,state,tenant,startTime,computerClusterSource{cn,cnMemory,cnVcores,initWorker,workerMemory,workerVcores},webui,…}]` | 状态 `CREATING → STARTING → RUNNING`，另有 `STOPPED`、`ERROR` 等 |
| 各租户的容器数 | `GET clusters/cnworker_num` → `[{tenant,clusterName,cnNum,cnNotStartNum,workerNum,workerNotStartNum}]` | 按租户名与实例对应 |
| 创建模板 | `GET clusters/default_config` → `content` 是一个 JSON 字符串 | 取其中的 JVM 选项和部署超时 |
| 创建 | `POST clusters/config` | 请求体见下 |
| 修改 | `PUT clusters/tenant/<租户>/manual`（动态伸缩用 `flex`） | 同请求体，另带 `initWorker / curWorker / targetWorker` |
| 启动 / 停止 / 重启 | `POST clusters/<computerClusterId>/start`、`/stop`、`/restart`；批量 `POST clusters/batch_start` 等，请求体是 id 列表 | |
| 删除 | `DELETE clusters/<computerClusterId>/delete`；批量 `DELETE clusters/batch_delete` | |
| 导入 / 导出配置 | `POST clusters/upload_config`、`GET clusters/download_config` | 未使用 |

创建的请求体就是页面上"创建配置"表单：

```json
{"flexType":"MANUAL","tenant":"<TENANT>","instanceNum":1,"deployTimeoutSec":300,
 "cnMemory":5120,"cn":1,"cnVcores":1,"workerMemory":10240,"workerVcores":1,
 "openDynamic":false,"maintenanceInstance":false,"queryRatio":0.7,"start":true,
 "seniorConfig":{"customizeConfig":{
   "coordinator.jvm.config":{"extraJavaOptions":"<default_config 的 yarnHetuserverEngineCoordinatorJvm>"},
   "worker.jvm.config":{"extraJavaOptions":"<default_config 的 yarnHetuserverEngineWorkerJvm>"}}},
 "initWorker":1,"curWorker":1,"targetWorker":1}
```

```powershell
hsconsole.ps1 -Action Whoami                      # 当前用户是不是 HSConsole 管理员、能用哪些租户
hsconsole.ps1 -Action List                        # 计算实例：状态、容器数（运行/配置）、内存、启动时间
hsconsole.ps1 -Action Create -Tenant <租户> -Confirmed [-Wait]      # 默认 1 个 Coordinator 5 GB + 1 个 Worker 10 GB，立即启动
hsconsole.ps1 -Action Start|Stop|Restart -Id <computerClusterId> -Confirmed
hsconsole.ps1 -Action Delete -Id <computerClusterId> -Confirmed
```

- 操作身份必须是同时属于 `hetuadmin`、`hetuuser` 且绑定了租户角色的用户（默认用业务用户 `testuser_*`）；HSConsole 对组和角色有几分钟缓存。
  这类用户没有 Manager 的集群权限，所以实例 id 由脚本另用 admin 会话查。
- 网关单点对 User-Agent 的规则与 Ranger 相同；另外 CAS 的票据只认登录时的那个 User-Agent。
- **创建、启停、删除都会实际占用或释放 Yarn 资源，必须先让用户选**：脚本的写操作一律要求 `-Confirmed`，不带时只打印计划、不执行。

## 接口失效时

某个调用返回 404 / 400 且请求体确认无误，多半是 Manager 版本变了：

1. 用 `Invoke-WebRequest` 把 `/mrsmanager/` 的 HTML 和它引用的 `main.*.js`、`runtime.*.js` 下载到本地，按 `runtime` 里的映射再下载延迟加载块，搜接口路径和请求体字段（见本页开头）。
2. 仍解决不了的操作，再退回页面方式：`scripts/ab-login.ps1` + `scripts/ab.ps1`（agent-browser），页面结构见 [manager-ui-recipes.md](manager-ui-recipes.md)。
