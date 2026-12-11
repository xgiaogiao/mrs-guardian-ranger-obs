# mrs-guardian-ranger-obs

华为云 MRS 存算分离配置技能：Guardian 对接 OBS + Ranger OBS 路径鉴权（AccessLabel），含预检、配置、授权、各组件对接与验证。
入口是 [SKILL.md](SKILL.md)，细节按需加载 `references/`。

## 目录

```
SKILL.md                       入口：硬约束、参数、工作流主干、路由表
设计文档.md                    为什么这样设计（对标 agent-browser skill 的结构）
CHANGELOG.md                   版本记录（当前 v1.0.0）
references/
  preflight.md                 开工前的事实核对与只读探测
  manager-ui-recipes.md        用 agent-browser 操作 MRS Manager / Ranger
  node-recipes.md              节点上的 SSH、kinit、客户端刷新与验证命令
  ranger-obs-permissions.md    Ranger OBS 策略规则与操作
  components.md                Hive / Spark / MapReduce / Yarn / Flink / Hudi / Impala / HetuEngine / HDFS 客户端
  verification.md              分层验证方法
  troubleshooting.md           报错分层与已知坑
  verification-log.md          实跑记录（哪些验证过、哪些没有）
  official-docs/               华为云官方文档的链接索引（原文在官网，仓库不附带）
scripts/
  mrs-ssh.ps1                  在节点上执行命令（Posh-SSH，密码走文件）
  mrs-scp.ps1                  传 / 取文件
  ab.ps1                       agent-browser 包装器（清代理、独立 session、忽略自签证书）
  ab-login.ps1                 登录 MRS Manager（凭据进 agent-browser auth vault）
  add-custom-param.ps1         给服务"自定义"配置加一个键值
  add-user-groups.ps1          给已有用户追加用户组和角色
  iam-assume-check/            只读实测"哪个普通账号委托可被代理"（节点上运行）
templates/
  iam-guardian-policy.json     普通账号委托策略（含 AccessLabel Action）
  iam-guardian-assume-policy.json  云服务委托的代理策略
  mrs-env.example.json         环境参数样例（不含密码）
  report-template.md           配置记录 / 验证报告模板
```

## 使用

1. 读 `SKILL.md`，按 `references/preflight.md` 做预检。
2. 凭据放 `%USERPROFILE%\.mrs\cred`（见 `SKILL.md` 的"参数"一节），不要放进本目录。
3. 依赖：agent-browser skill（`agent-browser skills get core`）、Posh-SSH、节点上的 Python 3 与 MRS 客户端。

## 实跑状态

2026-12-10 在 MRS-3.7.0-LTS（安全模式）上实跑：预检、Guardian、Ranger 级联授权、用户组/用户、Ranger OBS 策略、
Ranger Hive 策略、各组件服务端与客户端配置均已执行并核对下发。端到端验证已覆盖全部组件：HDFS 客户端、Hive（Tez 与 MapReduce 引擎）、
MapReduce / Yarn、Spark（spark-sql 与 spark-beeline）、Impala、Flink、Hudi、HetuEngine。
逐项结果与留下的测试对象（含仍在运行的 HetuEngine 计算实例）见 `references/verification-log.md`。
部署 HetuEngine 存算分离前，技能会先让用户选择计算实例落在哪、用哪个租户等，见 `references/components.md`。

## 关于本仓库的内容

- 仓库里没有任何密码、令牌。凭据按约定放在本机 `%USERPROFILE%\.mrs\cred`，不入仓库。
- 文中的环境信息已替换为占位符，使用时换成自己的值：`<EIP>`（Manager 入口 IP）、`<OBS_FS>`（OBS 并行文件系统名）、
  `<ECS_AGENCY>`（绑定集群的云服务委托）、`<ACCOUNT_AGENCY>`（普通账号委托）、`<CLUSTER>`、`<USER>`、`<GROUP>`、`<TENANT>`、`<HOST>`、`<INSTANCE_ID>`。
- 华为云官方文档的原文和截图不随仓库分发，`references/official-docs/README.md` 里是官网链接。

## 版本迭代

- 当前版本 **v1.0.0**，记录在 `SKILL.md` 的 `version` 字段和 `CHANGELOG.md`，GitHub 上有同名 tag 和 Release。
- 发布新版本的步骤：
  1. 改 `SKILL.md` 的 `version`。
  2. 在 `CHANGELOG.md` 顶部加一条：版本号、日期、发生了什么变化。
  3. 提交，打 tag `vX.Y.Z` 并推送。
  4. 在 GitHub 上基于这个 tag 创建 Release。
- 版本号规则：流程有不兼容调整升主版本，新增能力升次版本，修正问题升修订号。
- 公开的是脱敏版；环境信息只存在于本地工作副本，同步更新时注意不要把真实值带进仓库。
