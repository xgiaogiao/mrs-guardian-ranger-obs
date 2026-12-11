# Ranger OBS 路径鉴权与权限配置

官方依据：[MRS 存算分离概述](https://support.huaweicloud.com/usermanual-mrs/mrs_01_0467.html)（OBS 权限配置说明）、
[用户组与角色过多导致 IAM 请求体被截断](https://support.huaweicloud.com/usermanual-mrs/mrs_01_3010465.html)、
各组件文档的"Ranger 权限配置"一节（链接见 [官方文档索引](README.md)）。

## 机制

Guardian 启用 AccessLabel 后，用户访问 `obs://` 时 Guardian TokenServer 把该用户的用户组和角色转成
access label（#W / #R 标签），经 IAM 换取带标签策略的临时密钥，OBS 按标签鉴权。Ranger 负责维护
"哪个用户组对哪条 OBS 路径有 read / write"。因此：

- **Ranger 策略的对象只能是 Manager 里的用户组**，不是单个用户。用户要访问 OBS，先把它放进一个被授权的组。
- Hive 级联授权（`ranger.ext.authorization.cascade.enable=true`）：在 Ranger 的 Hive 策略里给库/表授权，
  系统自动关联其 OBS 存储路径的权限，不用再到 OBS 插件里二次授权。

## 硬规则

1. **OBS 侧必须已开通 AccessLabel**。未开通时读写 OBS 会报错，需要联系华为 OBS 运维开通。
2. **只能对 Manager 中自定义的用户组授权**，内置用户组不支持在 OBS 策略里配置。
3. **组名约束**：仅数字 0~9、字母 a~Z、下划线（概述篇另列出 `#`），最长 52 个字符，否则策略添加失败。
4. **路径约束**：必须以 `/` 结尾表示目录；不允许通配符 `*`；目录不存在要先创建。
5. 安全模式（Kerberos）集群**必须**经 Ranger 赋权；普通模式集群默认拥有 OBS 权限，无需额外配置。
6. 用户的用户组和角色过多会导致请求 IAM 时请求体被截断（Guardian 会为每个组/角色追加 #W、#R 标签）。
   处理：减少该用户的组/角色，或在 Guardian 全部配置 > 自定义 的 `token.server.config.expandor` 中，
   把不参与 OBS 授权的组/角色追加进 `token.server.manager.internal.roles` / `token.server.manager.internal.groups`，保存后重启 Guardian。

## 操作步骤

A. Manager 建用户组（空角色）：系统 > 权限 > 用户组 > 添加用户组。
B. Manager 建用户并关联该组：系统 > 权限 > 用户 > 添加用户。
C. Ranger 授权：用 `rangeradmin` 登录 Ranger 管理页面 → 首页 **EXTERNAL AUTHORIZATION** 区域 → 组件插件 **OBS**
   → **Add New Policy** → 选择用户组 → 填 OBS 路径 → 勾选 **Read** 和 **Write** → 保存。
D. Hive 相关：在 HADOOP SQL > Hive 的策略里给用户组授权库/表（级联授权自动生成 OBS 权限）；
   自定义 Location 建表时另加 URL 策略（如 `hive_url_policy`）授予对应 OBS 目录的 Read/Write。

验证用户应当是**只属于自定义组**的业务用户（见下节），不要用 admin。

## 业务用户还要满足的三个前提（实跑踩到，与 OBS 无关）

只加自定义组并配 OBS 策略，`hdfs dfs obs://…` 就能通过；但要让这个用户在 Hive / Spark 里跑作业，还要：

1. **首登改密**：Manager 新建的用户第一次 kinit 会被要求改密，非交互下用
   `printf '<旧>\n<新>\n<新>\n' | kpasswd <用户>`。
2. **加入内置组 `hive` 和 `hadoop`**（Manager > 用户 > 修改 > 用户组 > 添加）：前者否则 HDFS `/tmp/hive-scratch` 无执行权限，
   后者否则无法提交 Yarn 作业（`queue root.default ACL check failed`）。这两个内置组都在 Guardian 的跳过列表里，
   不影响 OBS 鉴权，OBS 权限仍然只来自自定义组的策略。改组后 NameNode、ResourceManager 约 5 分钟后才按新组判权。
3. **Ranger 的 Hive 策略**（HADOOP SQL > Hive）：给自定义组一条策略，例如库 `<业务库>`、表 `*`、列 `*`，
   权限 select / update / create / drop / alter / index / lock / all。开启级联授权后，这条策略会自动带出表存储路径的 OBS 权限；
   但 `create database` 需要用户对仓库目录本身有写权限，所以仓库路径上仍要有一条 OBS 策略（如 `hive_warehouse_<GROUP>`）。

## 级联授权的约束（官方说明）

- 配置的 OBS 路径必须以 `/` 结尾。
- 视图表授权需要授予视图表权限和视图表对应的物理表路径权限。
- 仅支持对数据库/表级联授权，不支持对分区；分区路径不在表路径下时需手动授权分区路径。
- 不支持对 Hive Ranger 策略中的 Deny Conditions 级联授权。
- 级联生成的 HDFS/OBS 权限弱于直接配置的 HDFS Ranger 策略：若已对表的 HDFS 存储源设了策略，级联权限不生效。
- 对存储源为 OBS 的表级联授权后不能直接 alter，需额外授予 OBS 表路径**父目录**的 Read/Write。

## 不参与 OBS 路径授权的内置角色与用户组

Guardian 默认跳过下列角色和用户组，不为它们生成标签（它们也不会得到 OBS 路径权限）：

| 参数 | 默认值 |
|------|--------|
| `token.server.manager.internal.roles` | `Manager_administrator,Manager_auditor,Manager_operator,Manager_tenant,Manager_viewer,System_administrator,default,launcher-job` |
| `token.server.manager.internal.groups` | `hadoop,hadoopmanager,hive,kmsadmin,ficommon,yarnviewgroup` |

由此可知：`admin` 以及只挂在 `hive`、`hadoop` 等内置组上的服务账号，不能用来验证 Ranger OBS 路径鉴权。
验证时要新建一个只关联自定义组的用户（例如 `<USER>` 只属于 `<GROUP>`）。

> 注意：`default` 角色在跳过列表里。官方 Yarn/HDFS 示例给测试用户关联了 `default` 角色，这不影响鉴权，
> 起作用的是其自定义用户组。

## 各组件的授权路径速查

见 [components.md](components.md) 末尾的表。Ranger 策略里的路径一律写成 `obs://{{OBS_FS}}/目录/`（以 `/` 结尾）。
