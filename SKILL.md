---
name: mrs-guardian-ranger-obs
description: "华为云 MRS 集群存算分离（数据存 OBS、集群只做计算）的配置技能，走 Guardian 对接 OBS 并启用 Ranger OBS 路径鉴权（AccessLabel）。覆盖：预检（节点探测、云服务委托类型判定、用 SDK 实测普通账号委托名、OBS 文件系统核对、作业检查）→ Guardian 四参数一次改完 → 同步配置 / 重启配置过期实例 / 刷新内置客户端 → Ranger 级联授权 → 用户组、用户与 Ranger OBS 策略（含首个目录的引导建法）→ Hive / Spark / MapReduce / Flink / Hudi / Impala / HetuEngine 各组件对接 → 端到端验证 → OBS 生命周期规则。MRS Manager 与 Ranger 的界面用 agent-browser 驱动，节点操作走 SSH。Triggers: "存算分离", "MRS 存算分离", "MRS 对接 OBS", "Guardian 对接 OBS", "Guardian", "Ranger OBS 路径鉴权", "OBS 路径鉴权", "AccessLabel", "accesslabel", "OBS 并行文件系统", "obs:// 报 403", "Hive 仓库迁移到 OBS", "MRS Ranger 鉴权", "配置 MRS Ranger", "MRS 委托"."
allowed-tools: Bash(agent-browser:*), PowerShell(agent-browser:*)
tags: [huaweicloud, mrs, obs, guardian, ranger, compute-storage-separation]
version: 0.1.0
---

# MRS 存算分离：Guardian + Ranger OBS 路径鉴权

把华为云官方 11 篇"配置 MRS 集群存算分离"文档（[官网链接索引](references/official-docs/README.md)）变成可执行、可验证的操作流程，
并在 2026-12-10 于一套真实集群（MRS-3.7.0-LTS、安全模式）上实跑过主流程。

## 先读这五条

1. **必须用 OBS 并行文件系统**。普通对象桶性能差，且不能做 Ranger 路径鉴权。
2. **两个委托各司其职**。绑定到集群的云服务委托只负责"代理"；Guardian 的 `token.server.access.label.agency.name` 填的是**普通账号委托**的名字。
   用户常把前者当成答案，**用 [scripts/iam-assume-check](scripts/iam-assume-check/run.sh) 实测，不要猜**。
3. **OBS 侧要先开通 AccessLabel**（找华为 OBS 运维）。未开通时配置能保存，但读写 OBS 会失败。
4. **Guardian 的四个参数一次改完再保存**。它们是全服务范围的参数，每保存一轮就有约 10 个服务要重启一轮（每轮约 8 分钟）。
5. **顺序不能乱**：Guardian 生效并验证能访问 `obs://` 之后，才改 Hive 仓库路径等组件配置；否则 Hive 起不来或建不了库。

## 参数（Setup）

| 参数 | 必填 | 怎么得到 |
|------|------|----------|
| 集群入口 + SSH 账号 | 是 | 用户给的"ECS IP"可能就是 master 节点本身，先探测 |
| MRS Manager 地址与账号 | 是 | `https://<EIP>:9022/mrsmanager/`（入口路径是 `/mrsmanager/`） |
| OBS 并行文件系统名 | 是 | 只能问用户；可用桶域名 403/404 核对拼写 |
| 云服务委托名 | 否 | 节点元数据 `meta.agency_name` 直接读 |
| 普通账号委托名 | 是 | 预检脚本实测，见 [references/preflight.md](references/preflight.md) 第 3 节 |
| rangeradmin 密码 | 是 | 建策略必须用 rangeradmin；首次登录会被强制改密 |
| 要对接的组件范围 | 否 | 以 Manager 服务列表为准，默认全部 |
| 可接受的重启窗口 | 是 | 动手前确认 Yarn 没有运行中的作业 |

连接信息与密码放 `%USERPROFILE%\.mrs\cred`（每文件一个值：`node_host.txt`、`node_user.txt`、`node_pass.txt`、
`mgr_user.txt`、`mgr_pass.txt`、`rangeradmin_user.txt`、`rangeradmin_pass.txt`），不要写进 skill、报告或对话。

## 工作流

```
0 预检      读事实、判委托类型、实测委托名、查作业
1 Guardian  四参数 → 保存 → 同步配置 → 重启配置过期实例 → 刷新内置客户端
2 Ranger    ranger.ext.authorization.cascade.enable=true → 重启 RangerAdmin
3 首次验证  hdfs dfs -ls obs://<文件系统>/       （根目录可列、子目录 403 即为鉴权已生效）
4 权限      建组/用户 → Ranger OBS 策略 → 用业务用户验证读写与越权拒绝
5 组件      Hive → Spark → MapReduce → Impala（一轮重启）→ 客户端 Flink/Hudi → HetuEngine（先问用户再动）
6 验证      hdfs dfs / Hive / Spark / Yarn
7 收尾      OBS 生命周期规则（控制台，人工）、报告
```

每一步的命令、判读方法和坑都在对应参考页里；下面只给出主干与硬性判据。

### 0 预检

按 [references/preflight.md](references/preflight.md) 走完并填好第 6 节的结论表。预检全是只读操作。
在结论表填完之前不要进入下一步。

### 1 Guardian

Manager → 集群 > 服务 > Guardian > 配置 > 全部配置，搜索并设置：

| 参数 | 值 |
|------|----|
| `fs.obs.guardian.enabled` | `true`（单选，会弹"注意"提示框，点确定） |
| `fs.obs.guardian.accesslabel.enabled` | `true`（单选） |
| `fs.obs.delegation.token.providers` | 两个都勾：`com.huawei.mrs.dt.MRSDelegationTokenProvider`、`com.huawei.mrs.dt.GuardianDTProvider` |
| `token.server.access.label.agency.name` | 普通账号委托名 |

- 枚举型参数显示的是**可选项**而不是已选值，勾选状态要用 JS 读 checkbox（见 [references/manager-ui-recipes.md](references/manager-ui-recipes.md)）。
  漏配 providers 时命令行能访问，但 Yarn 上的任务拿不到 OBS 委托令牌。
- 保存 → 同步配置 → 首页"更多 > 重启配置过期的实例"（约 10 个服务、8 分钟）。
- 主 OMS 节点上以 omm 执行 `sh /opt/executor/bin/refresh-client-config.sh`。
- 核对下发的值：Guardian 实例的 `token-server.xml`、各服务 `core-site.xml`、客户端 `core-site.xml`。

### 2 Ranger 级联授权

集群 > 服务 > Ranger > 配置：`ranger.ext.authorization.cascade.enable=true` → 保存 → 重启 RangerAdmin（集群级"重启配置过期的实例"即可，约 2 分钟）。

### 3 首次验证

```bash
su - omm -c 'source /opt/Bigdata/client/bigdata_env; echo "<密码>" | kinit admin; cd /tmp; hdfs dfs -ls obs://<OBS_FS>/'
```

TokenServer 日志里出现 `assume_role` + `agency_name` + policy 的 IAM 请求体，且根目录可列而子目录 403，说明
IAM 代理、AccessLabel、Ranger 鉴权整条链路都通了。admin 的内置角色/组会被 Guardian 跳过，**不能**用它验证业务权限。

### 4 权限

见 [references/ranger-obs-permissions.md](references/ranger-obs-permissions.md)。要点：

- Ranger 建策略要用 **rangeradmin** 登录 Manager 后再进 Ranger WebUI（经 Manager 单点，地址 `/mrsranger/`）；
  用 admin 身份进 Ranger 会报 `does not have delegated-admin privilege`。
- 授权对象只能是自定义用户组；路径必须已存在、以 `/` 结尾、不带 `*`。
- **首个目录的引导**：先给测试组一条覆盖上级目录（如 `/user/`）的策略 → 用测试用户 `hdfs dfs -mkdir` 建出目标目录 →
  再把策略收紧到目标目录。目录由谁创建就带谁的访问标签，所以别用 admin 建。
- 新用户首次登录必须改密：`printf '<旧>\n<新>\n<新>\n' | kpasswd <用户>`，之后 `echo <新> | kinit <用户>` 才可用。
- 要让业务用户在 Hive / Spark 里跑作业，还要：加入内置组 `hive` 和 `hadoop`，并有一条 Ranger 的 Hive 策略。
  这三项与 OBS 无关，但缺任何一项都会在验证阶段报出看起来像存算分离失败的错误。

### 5 组件

逐个组件的步骤见 [references/components.md](references/components.md)。可以先把 Hive、Spark、MapReduce、Impala 的参数
全部改完再统一重启一轮，最后做纯客户端的 Flink、Hudi 配置。改"自定义"参数用 [scripts/add-custom-param.ps1](scripts/add-custom-param.ps1)。

三处容易漏：

- **HetuEngine 是例外，不能顺手往下做**：它要单独"同步配置"再重启，而且第一次使用要新建叶子租户、创建计算实例、下载完整客户端。
  动手前必须先把选项讲清楚并**让用户自己选**（尤其是计算实例落在哪里：若是需要 HSWorker 节点的部署形态，就由用户指定一个 HSWorker 节点），
  详见 [references/components.md](references/components.md) 的"要问用户的事"。
- Flink 在安全集群里还要配 keytab / principal 并生成 SSL 密钥库，这是官方 OBS 文档没写的客户端准备步骤。
- Impala 在这版里没有预置仓库路径参数，要用"自定义"加到 `hive.hive-site.customized.configs`。

### 6 验证

按 [references/verification.md](references/verification.md) 的 L1～L10 逐层做，每层用业务用户。实测表明"配置下发成功"和"组件能跑"之间
还隔着若干与 OBS 无关的客户端前提（Impala 的证书、Flink 的 keytab、Hudi 的 API 版本、Yarn 暂存目录授权、HetuEngine 的租户与权限缓存），
都要实际跑一遍才算验证。

## 操作通道

| 用途 | 脚本 |
|------|------|
| 节点上执行命令 | `scripts/mrs-ssh.ps1 -Cmd @'…'@`（含中文自动 base64） |
| 节点传取文件 | `scripts/mrs-scp.ps1 put/get` |
| 登录 Manager | `scripts/ab-login.ps1 -ManagerUrl https://<EIP>:9022/mrsmanager/` |
| 操作网页 | `scripts/ab.ps1 <agent-browser 参数>`（`-Session rgr` 切到 rangeradmin 会话） |
| 加自定义参数 | `scripts/add-custom-param.ps1 -RowKey <行名> -Name <参数> -Value <值>` |
| 给用户加组和角色 | `scripts/add-user-groups.ps1 -User <用户> -Groups a,b -Roles x,y` |
| 实测委托名 | 节点上 `bash scripts/iam-assume-check/run.sh` |

agent-browser 的核心循环（快照 → 按 ref 操作 → 再快照）先读 `agent-browser skills get core`。
**PowerShell 下 ref 必须加引号**：`click "@e3"`。

## 停下来问用户的情形

- 预检发现集群没绑委托、普通账号委托不存在、AccessLabel 未开通：这些是控制台侧工作，列出让用户去办。
- Yarn 有运行中的作业，或"重启配置过期的实例"列表里有非"良好"的服务。
- 要授予的范围超出用户要求（例如给业务组开放 `/user/` 这类上级目录）。
- **要部署 HetuEngine 的存算分离时，先停下来向用户说明并让其选择**：计算实例放在哪（需要 HSWorker 节点的形态下，**由用户指定一个 HSWorker 节点**）、
  用哪个租户及资源占比、实例规格、用哪个用户（会获得 HetuEngine 管理员权限）、验证后实例是否保留运行。
  用户明确同意前不建租户、不建计算实例、不装客户端。

## References

| 参考 | 什么时候读 |
|------|------------|
| [references/preflight.md](references/preflight.md) | 开工时；确定 OBS 文件系统名、委托类型与委托名 |
| [references/manager-ui-recipes.md](references/manager-ui-recipes.md) | 每次操作 Manager 或 Ranger 界面之前 |
| [references/node-recipes.md](references/node-recipes.md) | 每次在节点上执行命令之前 |
| [references/ranger-obs-permissions.md](references/ranger-obs-permissions.md) | 配权限、建策略之前 |
| [references/components.md](references/components.md) | 对接某个组件之前 |
| [references/verification.md](references/verification.md) | 验证阶段；判断某条报错属于哪一层 |
| [官方文档索引](references/official-docs/README.md) | 需要查官方原文、截图、参数说明时（链接指向华为云官网） |
| [references/troubleshooting.md](references/troubleshooting.md) | 命令失败、页面异常、签名被拒时 |

## Templates

| 模板 | 用途 |
|------|------|
| [templates/iam-guardian-policy.json](templates/iam-guardian-policy.json) | 普通账号委托的策略（含 AccessLabel 三个 Action） |
| [templates/iam-guardian-assume-policy.json](templates/iam-guardian-assume-policy.json) | 云服务委托的代理策略 |
| [templates/mrs-env.example.json](templates/mrs-env.example.json) | 环境参数样例（不含密码） |
| [templates/report-template.md](templates/report-template.md) | 配置记录与验证报告 |
