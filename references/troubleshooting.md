# 排障（Troubleshooting）

## 先分层：这条报错属于哪一层？

| 报错关键词 | 层 | 去看 |
|------------|----|------|
| `APIGW.0301 verify ak sk signature failed` | 自写的华为云 API 签名 | 用 skill 自带的 `iam-assume-check`（同一套 SDK），别手写签名 |
| `assume … HTTP 400` | IAM | 委托名不存在 |
| `assume … HTTP 403` | IAM | 委托存在，但集群委托没有对它的代理权限（IAM 控制台处理） |
| `ResponseCode[-1]`、`No credentials provided`、kinit 失败 | Kerberos | 没 kinit、密码错、或新用户首登被要求改密 |
| `Password expired. You must change it now.` | Kerberos | 首登改密：`printf '<旧>\n<新>\n<新>\n' \| kpasswd <用户>` |
| `does not have delegated-admin privilege on given resources` | Ranger | 当前登录 Ranger 的不是 rangeradmin |
| `403 AccessDenied`（根目录可列、子目录不可） | OBS 鉴权 | 正常；该用户对子目录没有 Ranger OBS 策略 |
| `403 AccessDenied`（任何路径都不可，且 Guardian 刚启用） | OBS / Guardian | AccessLabel 未开通、委托策略缺 `*AccessLabel` Action、或 provider 未配 |
| `Permission denied: user=…, access=EXECUTE, inode="/tmp/hive-scratch"` | HDFS（与 OBS 无关） | Hive 业务用户必须属于内置组 `hive`；改组后 NameNode 的组映射缓存约 5 分钟才刷新 |
| `Could not open client transport for any of the Server URI's in ZooKeeper` | beeline 外壳 | 这是上两类错误的外包装，看它后面跟的异常 |
| 保存按钮灰、提示"配置未更改" | Manager 界面 | 自定义参数行没被表单模型接收，见 [manager-ui-recipes.md](manager-ui-recipes.md) |

| `TSocket read 0 bytes`（impala-shell） | Impala 客户端 | impalad 启用了 TLS，加 `--ssl`；还要带根证书 + 中间证书的 bundle、用 IP 连接 |
| `hostname … doesn't match either of '192.168…'` | Impala 客户端 | 证书 SAN 是 IP，`-i` 用 IP 而不是 FQDN |
| `failed to initialize SSL` | Impala 客户端 | `--ca_cert` 文件执行用户读不到，或不是能验证该证书链的 bundle |
| `createFolder on tmp/hadoop-yarn/staging/…: 403` | MapReduce 提交 | `-fs obs://…` 把暂存目录放在 OBS 的 `/tmp`，业务用户没有策略；加 `-Dyarn.app.mapreduce.am.staging-dir=<已授权路径>` |
| Yarn AM `exitCode: 1` 反复重试，AM 日志 `Kerberos security is disabled` / `decrypt content is null` | Flink 客户端 | 没配 keytab / principal，见 [components.md](components.md) 的 Flink 一节 |
| `File …/flink/conf/ssl does not exist` | Flink 客户端 | 没运行 `generate_keystore.sh`，或不需要 `-Dyarn.ship-files=ssl/` |
| `object JavaConversions is not a member of package collection` / `reference to TABLE_NAME is ambiguous` / `Property hoodie.table.name not found` | Hudi 示例代码 | Scala 2.13 与 Hudi 0.15 的 API 变化，用 [components.md](components.md) 里改好的版本 |
| spark-shell 日志里有 `error:` 但退出码是 0 | Spark REPL | `-i` 脚本的错误不反映在退出码上，必须看日志 |
| `Property … not found` 弹出，点保存没反应 | Manager 自定义参数 | 见"保存按钮灰、提示配置未更改" |

| HSConsole 页面只有"刷新"按钮，"租户名"为空，没有"创建配置" | HetuEngine 用户权限 | 用户不在 `hetuadmin` 组，或没绑定租户角色；补上后 HSConsole 还有**几分钟缓存**，`user_info` 接口会先返回 `auth: ordinary` |
| HSConsole 抓到的接口：`user_info` 里 `auth: ordinary`、`tenant_info` 里 `tenants: []` | 同上 | 等几分钟再刷新；仍不对就核对 Manager 里该用户的组与角色 |
| 直接调 HSConsole 接口返回 403 | 调用方式 | 页面先取 `/v1/hsconsole/session/token`，后续请求带 `X-HW-FI-Auth-Token` 头；用 agent-browser 的 `network requests` / `network request <id> --json` 看页面自己的请求与响应 |
| `Access Denied: Cannot show schemas: hive` | Ranger 的 HetuEngine 策略 | 给用户组建一条 PRESTO > HetuEngine 策略，catalog `hive` |
| `hetu-cli --execute "SQL"` 没有任何输出、退出码 0 | hetu-cli 包装脚本 | 改用标准输入交互方式：`printf "SQL;\nexit;\n" \| hetu-cli …` |
| `mismatched input 'exit'` | hetu-cli | `exit` 不是 SQL，是退出命令被当成语句执行，无害 |
| 以为"没有 HSWorker 就跑不了 HetuEngine" | 判断错误 | MRS 3.7 云集群的计算实例是 Yarn Service 容器，不需要 HSWorker；先查官方文档再下结论 |

## PowerShell / agent-browser 操作层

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
