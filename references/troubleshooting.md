# 排障（Troubleshooting）

## 先分层：这条报错属于哪一层？

| 报错关键词 | 层 | 去看 |
|------------|----|------|
| `APIGW.0301 verify ak sk signature failed` | 自写的华为云 API 签名 | 用 skill 自带的 `iam-assume-check`（同一套 SDK），别手写签名 |
| `assume … HTTP 400` | IAM | 委托名不存在 |
| `assume … HTTP 403` | IAM | 委托存在，但集群委托没有对它的代理权限（IAM 控制台处理） |
| `ResponseCode[-1]`、`No credentials provided`、kinit 失败 | Kerberos | 没 kinit、密码错、或新用户首登被要求改密 |
| `Password expired. You must change it now.` | Kerberos | 首登改密（新用户、被管理员重置过的用户都会遇到）：`mgr-user.ps1 -Action ChangePassword -Name <用户> -UserFile <用户>_user.txt -PasswordFile <用户>_pass.txt -SavePassword` |
| `does not have delegated-admin privilege on given resources` | Ranger | 当前身份不是 rangeradmin（admin 不行）；脚本用的是 rangeradmin 会话，不会遇到 |
| `403 AccessDenied`（根目录可列、子目录不可） | OBS 鉴权 | 正常；该用户对子目录没有 Ranger OBS 策略 |
| `403 AccessDenied`（任何路径都不可，且 Guardian 刚启用） | OBS / Guardian | AccessLabel 未开通、委托策略缺 `*AccessLabel` Action、或 provider 未配 |
| `Permission denied: user=…, access=EXECUTE, inode="/tmp/hive-scratch"` | HDFS（与 OBS 无关） | Hive 业务用户必须属于内置组 `hive`；改组后 NameNode 的组映射缓存约 5 分钟才刷新 |
| `Could not open client transport for any of the Server URI's in ZooKeeper` | beeline 外壳 | 这是上两类错误的外包装，看它后面跟的异常 |

| `TSocket read 0 bytes`（impala-shell） | Impala 客户端 | impalad 启用了 TLS，加 `--ssl`；还要带根证书 + 中间证书的 bundle、用 IP 连接 |
| `hostname … doesn't match either of '192.168…'` | Impala 客户端 | 证书 SAN 是 IP，`-i` 用 IP 而不是 FQDN |
| `failed to initialize SSL` | Impala 客户端 | `--ca_cert` 文件执行用户读不到，或不是能验证该证书链的 bundle |
| `createFolder on tmp/hadoop-yarn/staging/…: 403` | MapReduce 提交 | `-fs obs://…` 把暂存目录放在 OBS 的 `/tmp`，业务用户没有策略；加 `-Dyarn.app.mapreduce.am.staging-dir=<已授权路径>` |
| Yarn AM `exitCode: 1` 反复重试，AM 日志 `Kerberos security is disabled` / `decrypt content is null` | Flink 客户端 | 没配 keytab / principal，见 [components.md](components.md) 的 Flink 一节 |
| `File …/flink/conf/ssl does not exist` | Flink 客户端 | 没运行 `generate_keystore.sh`，或不需要 `-Dyarn.ship-files=ssl/` |
| `object JavaConversions is not a member of package collection` / `reference to TABLE_NAME is ambiguous` / `Property hoodie.table.name not found` | Hudi 示例代码 | Scala 2.13 与 Hudi 0.15 的 API 变化，用 [components.md](components.md) 里改好的版本 |
| spark-shell 日志里有 `error:` 但退出码是 0 | Spark REPL | `-i` 脚本的错误不反映在退出码上，必须看日志 |
| `[LOCATION_ALREADY_EXISTS] Cannot create a managed table … as its associated location 'obs://…/库.db/表' already exists` | Spark | OBS 上留有同名表目录（例如重建集群前建的表）。它说明建表位置已经指向 OBS 仓库；换个表名，或先清理旧目录 |
| Impala：`AuthorizationException: User 'x@…' does not have privileges to execute 'SELECT' on: 库.表` | Ranger Hive 策略 | 策略只有 `database` 一级资源，表级请求不匹配。策略要同时含 `database`、`table=*`、`column=*`（`ranger-policy.ps1 -Action List` 看 resources） |

## 接口 / 脚本层（Manager API，详见 [manager-api.md](manager-api.md)）

先看报错里的 HTTP 状态，再到主 OMS 节点 `/var/log/Bigdata/tomcat/web.log` 搜用户名或接口名，服务端会写明原因（中文）。

| 现象 | 原因 | 处理 |
|------|------|------|
| `login failed … wrong password or account locked` | 密码不对，或连续失败被锁 5 分钟 | 核对凭据文件；`mgr-user.ps1 -Action Get -Name <用户>` 看 `locked` |
| `user X must change its password at first login` | 新用户 / 被重置过的用户 / 新集群的 rangeradmin | `mgr-user.ps1 -Action ChangePassword …-SavePassword` |
| `HTTP 401` / `HTTP 403`，响应为空 | 会话过期（空闲约 10～15 分钟） | 客户端会自动重登一次；仍失败就删凭据目录下的 `mgr_session_*.json` 或加 `-Fresh` |
| `redirected to the CAS login page: the session is not valid for this gateway path` | 经网关访问 Ranger 时单点会话无效（缓存里的 `TGC` Cookie 丢了，或 User-Agent 与登录时不一致） | 删 `mgr_session_rangeradmin.json` 重来；不要改 `$script:MgrUserAgent` |
| `HTTP 404 … /clusters/1/commands/<id>` | 命令的路径在顶层 | 用 `mgr-cluster.ps1 -Action Command -Id <id>`（即 `/commands/<id>`） |
| `user rangeradmin cannot read the cluster list`（rangeradmin、业务用户都是这样） | 该账号没有 Manager 的集群权限，`/clusters` 对它是 403 | 正常；集群级操作用 admin 会话。`hsconsole.ps1` 查 HSConsole 实例 id 时会自己用 admin 会话 |
| 重置密码 / 导出凭据返回 `HTTP 500` | 该账号是系统内部账号（如 rangeradmin），日志写"无法操作系统内部账户" | 只能在知道旧密码时自助改密；丢了按 [manager-api.md](manager-api.md) 用 kadmin 恢复 |
| `parameter not found in <Service>: <名字>` | 名字不对，或该参数是"自定义"行里的键值 | `mgr-service-config.ps1 -Service X -Filter <关键字>` 查；自定义行用 `-Custom` |
| `custom row not found …` | 角色或行名不对（行名如 `custom`、`mapred.core-site.customized.configs`） | `-Filter Customization` 列出全部自定义行及其角色 |
| `parameter X exists under several roles` | 同名参数在多个角色下 | 加 `-Role <角色>` |
| 建策略返回空的 `HTTP 400` | 浏览器型或 WindowsPowerShell 的 User-Agent；或 Content-Type 带 charset | 用 `mgr-api.ps1` 发请求（已处理），不要自己拼 `Invoke-WebRequest` |
| Ranger 返回 `Another policy already exists for matching resource` | 同一路径在同一服务的两条策略里重复 | `ranger-policy.ps1 -Action List -Service obs` 找到那条，`-Action Update` 改它而不是新建 |
| `Cannot process argument transformation on parameter 'AddGroups'` 之类 | PowerShell 把逗号列表当成了数组 | 列表参数加引号：`-AddGroups 'hive,hadoop'`、`-Permissions read,write` |
| `基础连接已经关闭: 未能为 SSL/TLS 安全通道建立信任关系` 或请求全部超时 | 没走 `mgr-api.ps1`（证书、代理未处理），或本机残留代理变量 | 用脚本；运行前 `$env:HTTPS_PROXY=$null; $env:HTTP_PROXY=$null` |
| `parameter is null`（服务端日志，400） | 请求体缺必填字段 | 对照 [manager-api.md](manager-api.md) 里的请求体；Manager 升级后从新前端包里重新找 |
| 脚本解析报一堆语法错 | 脚本必须纯 ASCII（PS 5.1 按 ANSI 读无 BOM 文件） | 保持脚本纯 ASCII，中文只写在 md 里 |

## HetuEngine / HSConsole

| 现象 | 层 | 处理 |
|------|----|------|
| `hsconsole.ps1 -Action Whoami` 显示 role 不是 `admin`（`ordinary` / `hetuuser`），或可用租户里没有目标租户；页面上表现为只有"刷新"按钮、"租户名"为空 | 用户权限 | 用户要同时属于 `hetuadmin`、`hetuuser` 并绑定租户的角色（`mgr-user.ps1 -Action Set -Name <用户> -AddGroups 'hetuadmin,hetuuser' -AddRoles <租户>`）；补上后 HSConsole 还有**几分钟缓存**，等几分钟再查 |
| HSConsole 接口返回 `HTTP 403`，响应为空 | 调用方式 | 调过 `session/token` 之后，请求头 `X-HW-FI-Auth-Token` 必须带 HSConsole 自己发的令牌（带 Manager 的令牌就是 403）。用 `hsconsole.ps1`，不要自己拼请求 |
| `hsconsole.ps1` 只打印 `NOT EXECUTED: …` | 未经用户同意 | 这是设计如此：创建、启停、删除计算实例要先让用户选，同意后给命令加 `-Confirmed` |
| `tenant "x" is not usable by <用户>` | 租户 | 租户没建成，或角色没绑到该用户：`mgr-tenant.ps1 -Action List`、`mgr-user.ps1 -Action Get -Name <用户>` |
| `Access Denied: Cannot show schemas: hive` | Ranger 的 HetuEngine 策略 | `ranger-policy.ps1 -Action Create -Service HetuEngine … -Catalog hive`，约 30 秒生效 |
| `hetu-cli --execute "SQL"` 没有任何输出、退出码 0 | hetu-cli 包装脚本 | 改用标准输入交互方式：`printf "SQL;\nexit;\n" \| hetu-cli …` |
| `mismatched input 'exit'`，退出码 1 | hetu-cli | `exit` 不是 SQL，是退出命令被当成语句执行，无害；看上面各语句的输出判成败 |
| hetu-cli 能查，紧接着的 beeline / `hdfs dfs` 报 `No credentials provided`、`Unable to read HiveServer2 configs from ZooKeeper` | 票据缓存 | 同一个 shell 里先后 source 了两个客户端的 `bigdata_env`，后者把 `KRB5CCNAME` 改回默认。换客户端另开一步，重新 `kinit` |
| 以为"没有 HSWorker 就跑不了 HetuEngine" | 判断错误 | MRS 3.7 云集群的计算实例是 Yarn Service 容器，不需要 HSWorker；先查官方文档再下结论 |

## 页面操作层（仅兜底时用到）

| HSConsole 抓到的接口：`user_info` 里 `auth: ordinary`、`tenant_info` 里 `tenants: []` | 同上 | 等几分钟再刷新；仍不对就核对 Manager 里该用户的组与角色 |
| 直接调 HSConsole 接口返回 403 | 调用方式 | 页面先取 `/v1/hsconsole/session/token`，后续请求带 `X-HW-FI-Auth-Token` 头；用 agent-browser 的 `network requests` / `network request <id> --json` 看页面自己的请求与响应 |

## PowerShell / agent-browser 操作层

只在接口失效、退回页面操作时相关。

| 现象 | 处理 |
|------|------|
| `Missing arguments for: click` | ref 必须加引号：`click "@e3"`（不加引号是 splatting） |
| JS 传参变形 | 用 `eval -b <base64>` |
| `Element is covered by <div.ti3-modal>` | 先处理弹窗（"注意"提示、确认框） |
| `Element is covered by <div.fi-page-footer>` / `<a.title>` / `<div.detail-head>` | 被固定栏遮住，朝反方向滚动后再点 |
| 打开深链接却看到用户名密码框 | Manager 会话超时（约 10～15 分钟），`auth login <profile> --no-navigate` 原地重登 |
| agent-browser 命令超时 `os error 10060` | 该会话的浏览器卡死：`close` 该 session 后重新登录 |
| Ranger 页面路由不变 | 单页应用按 hash 路由，`open` 后再 `reload` |
| `No Policies found!` 但刚建完策略 | 渲染未完成，`reload` 后再看 |
| `Stale ref … cannot be recovered` | 下拉菜单已收起，ref 失效；重新点开菜单、取新鲜 ref 再点 |
| `wait --text` 等满超时 | 前面的点击其实没生效；先确认页面状态再等，不要盲目等 4 分钟 |
| `download` 报 `Download was canceled`（Manager 下载认证凭据） | 用对话框里的"服务器端"方式，文件直接落到节点 `/tmp/FusionInsight-Keytab/` |
| `Failed to read password from stdin` | `--password-stdin` 要用 cmd.exe 管道喂（`ab-login.ps1` 已处理） |
| `.ps1` 脚本解析报错 | 脚本必须纯 ASCII（PS 5.1 按 ANSI 读无 BOM 文件） |

## 节点操作层

| 现象 | 处理 |
|------|------|
| `su - omm -c "ssh <ip> '…\"…\"…'"` 嵌套引号报 `unexpected EOF` | 改用 heredoc：`su - omm <<'EOF' … EOF`；跨节点分发用 `ssh <ip> bash -s < 脚本` |
| 每个节点都列出一堆角色名 | `ps \| grep -oE "(NameNode\|…)"` 匹配到了 grep 自己的命令行，先 `grep -v grep` |
| `kinit: Cannot read password while getting initial credentials` | 多半是首登改密提示（见上表），加 `-V` 看完整输出 |
| `node-client.ps1` 报 `remote command did not finish within N seconds` | 远端命令在等输入，或作业本身很长 | 看报错里附带的输出定位；长作业改放后台 |
| `the password of X must be changed at first login`（node-client.ps1） | 该用户还没完成首登改密 | `mgr-user.ps1 -Action ChangePassword` |
| `hdfs dfs -ls obs://` 报 `IllegalArgumentException: bucket` | 根路径不能列桶，必须带文件系统名 |
| `strings: command not found` | 节点没有该工具，用 `python3` 读 jar/二进制 |
| 用户改了组但 HDFS 仍按旧组判权 | NameNode 用本机 `id` 做映射并缓存约 300 秒；确认 NameNode 所在节点已同步后等缓存过期 |

## 配置层

| 现象 | 处理 |
|------|------|
| Manager 里枚举参数显示两个选项，但下发文件里是空 | 显示的是可选项；要真正勾选并保存 |
| 改完参数服务都重启了，客户端仍是旧值 | 在主 OMS 节点执行 `refresh-client-config.sh`；另装的客户端手工改 |
| 刷新内置客户端后手工改的客户端配置没了 | Flink/Hudi 的客户端改动是手工的，刷新后要重做 |
| 同一个全服务参数分两次保存 | 多重启一轮（约 8 分钟）。一次改完再保存 |
