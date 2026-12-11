# mrs-guardian-ranger-obs

华为云 MRS 存算分离配置技能：Guardian 对接 OBS + Ranger OBS 路径鉴权（AccessLabel），含预检、配置、授权、各组件对接与验证。
Manager 与 Ranger 上的全部操作由脚本直接调它们的 REST 接口完成（不开浏览器、不点页面），节点操作走 SSH。
入口是 [SKILL.md](SKILL.md)，细节按需加载 `references/`。

## 目录

```
SKILL.md                       入口：硬约束、参数、工作流主干（每步一条脚本命令）、路由表
设计文档.md                    为什么这样设计
CHANGELOG.md                   版本记录（当前 v1.1.0）
references/
  preflight.md                 开工前的事实核对与只读探测
  manager-api.md               Manager / Ranger 接口用法：登录鉴权、各操作的接口与请求体、踩坑
  node-recipes.md              节点上的 SSH、kinit、客户端刷新与验证命令
  ranger-obs-permissions.md    Ranger OBS 策略规则与操作
  components.md                Hive / Spark / MapReduce / Yarn / Flink / Hudi / Impala / HetuEngine / HDFS 客户端
  verification.md              分层验证方法
  troubleshooting.md           报错分层与已知坑
  verification-log.md          实跑记录（哪些验证过、哪些没有）
  manager-ui-recipes.md        兜底：接口失效时用 agent-browser 操作页面
  official-docs/               华为云官方文档的链接索引（原文在官网，仓库不附带）
scripts/
  mgr-api.ps1                  接口客户端公共库：CAS 登录、token、命令轮询、密码编码（被下列脚本自动加载）
  mgr-service-config.ps1       读 / 改服务参数（含"自定义"行），保存并等待命令结束
  mgr-cluster.ps1              同步配置、重启（集群 / 服务 / 角色 / 实例）、状态、告警、命令进度
  mgr-user.ps1                 用户组、用户、改密、重置密码、导出凭据
  mgr-tenant.ps1               租户
  mgr-client.ps1               客户端下载到节点
  ranger-policy.ps1            Ranger 策略（rangeradmin 身份）
  hsconsole.ps1                HetuEngine 计算实例的创建 / 启停 / 删除 / 状态（写操作要 -Confirmed）
  node-client.ps1              在节点上以 omm 跑客户端命令，自动 kinit
  mrs-ssh.ps1                  在节点上执行任意命令（Posh-SSH，密码走文件）
  mrs-scp.ps1                  传 / 取文件
  ab.ps1, ab-login.ps1         兜底：agent-browser 包装器与登录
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
3. 依赖：Windows PowerShell 5.1、Posh-SSH（`mrs-ssh.ps1` / `mrs-scp.ps1` / `node-client.ps1` 用）、节点上的 Python 3 与 MRS 客户端。
   接口脚本不需要浏览器；只有兜底走页面时才需要 agent-browser skill。

## 实跑状态

- 2026-12-10，MRS-3.7.0-LTS（安全模式）前一个集群：以页面方式完成全部配置，L1～L10 端到端验证全部通过。
- 2026-12-11，重建的集群 <CLUSTER>：**从零开始全程用接口脚本重跑**——Guardian、同步与重启、Ranger 级联、用户组 / 用户 / 改密、
  Ranger 的 OBS / Hive / HetuEngine 策略、四个组件的参数与重启、租户、完整客户端、HetuEngine 计算实例，全部不经浏览器；L1～L10 全部通过。
  逐项结果与留下的测试对象（含仍在运行的 HetuEngine 计算实例）见 `references/verification-log.md`。

部署 HetuEngine 存算分离前，技能会先让用户选择计算实例落在哪、用哪个租户等，见 `references/components.md`。

## 关于本仓库的内容

- 仓库里没有任何密码、令牌。凭据按约定放在本机 `%USERPROFILE%\.mrs\cred`，不入仓库。
- 文中的环境信息已替换为占位符，使用时换成自己的值：`<EIP>`（Manager 入口 IP）、`<OBS_FS>`（OBS 并行文件系统名）、
  `<ECS_AGENCY>`（绑定集群的云服务委托）、`<ACCOUNT_AGENCY>`（普通账号委托）、`<CLUSTER>`、`<USER>`（业务验证用户）、
  `<GROUP>`（自定义用户组）、`<TENANT>`（叶子租户）、`<HOST>`、`<INSTANCE_ID>`（HetuEngine 计算实例）。
- 华为云官方文档的原文和截图不随仓库分发，`references/official-docs/README.md` 里是官网链接。
- `references/manager-api.md` 里提到的 `kadmin/admin` 默认密码是华为云官方文档公开的产品默认值，不是任何实际环境的密码。

## 版本迭代

- 当前版本 **v1.1.0**，记录在 `SKILL.md` 的 `version` 字段和 `CHANGELOG.md`，GitHub 上有同名 tag 和 Release。
- 每个版本的差异看 [CHANGELOG.md](CHANGELOG.md)，或 GitHub 的 Releases 页（每个 tag 对应一个 Release，正文写明相对上一版的变化）。
- 发布新版本的步骤：
  1. 改 `SKILL.md` 的 `version`。
  2. 在 `CHANGELOG.md` 顶部加一条：版本号、日期、发生了什么变化。
  3. 提交，打 tag `vX.Y.Z` 并推送。
  4. 在 GitHub 上基于这个 tag 创建 Release，正文写清这一版相对上一版的差异。
- 版本号规则：流程有不兼容调整升主版本，新增能力升次版本，修正问题升修订号。
- 公开的是脱敏版；环境信息只存在于本地工作副本，同步更新时注意不要把真实值带进仓库。
