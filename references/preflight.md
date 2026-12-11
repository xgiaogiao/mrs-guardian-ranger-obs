# 预检（Pre-flight）

目标：在改动集群之前，把所有配置值确定下来，并把"做了也白做"的前置条件排掉。
预检全部是只读操作（唯一的例外是向 IAM 申请一个短生命周期的 token，它不改变任何资源）。

## 0. 开工前必须向用户确认的事实

| 事实 | 用在哪 | 用户常给的形态 / 备注 |
|------|--------|------------------------|
| 集群入口（EIP 或跳板机）+ SSH 账号 | 节点操作 | 用户常称"ECS IP"。先探测：它可能就是 master 节点本身 |
| MRS Manager 地址与账号 | 所有服务端配置 | 入口路径是 `/mrsmanager/`，端口 9022 |
| OBS **并行文件系统**名称 | Guardian 之后的每一步 | 只能给普通桶会性能差且不能做 Ranger 路径鉴权 |
| 云服务委托名（已绑定到集群） | 核对 | 可从节点元数据读出，不必问 |
| **普通账号委托名** | `token.server.access.label.agency.name` | 用户常常记不清。用第 3 节的方法实测，不要猜 |
| OBS 侧 AccessLabel 是否开通 | 决定读写是否成功 | 未开通时仍可先把配置做完，验证阶段会暴露 |
| 要配置的组件范围 | 工作量 | 以 Manager 的服务列表为准，不以文档目录为准 |
| 可接受的重启窗口 | 影响面 | `fs.obs.guardian.*` 是全服务参数，会连带 10 个左右的服务 |

经验：用户第一次回答的委托名很可能是那个"云服务委托"。只有当它对 OBS 直接访问返回 403 时，才说明还需要
普通账号委托；此时应当面把两种委托的区别讲清楚，再用第 3 节实测。

## 1. 节点探测（只读）

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"
& "$s\mrs-ssh.ps1" -Cmd @'
hostname; whoami; hostname -I; cat /opt/VERSION
echo '--- MRS nodes ---'; grep -E "node-(master|group|core)" /etc/hosts | awk '{print $1, $2}' | sort -u
echo '--- Manager listener ---'; (ss -ltnp 2>/dev/null || netstat -ltnp) | grep ":9022" | awk '{print $4}' | sort -u
echo '--- deployed service dirs on this node ---'; ls /opt/Bigdata/components/current
echo '--- security mode ---'; grep -A1 "hadoop.security.authentication" /opt/Bigdata/client/HDFS/hadoop/etc/hadoop/core-site.xml | grep value
echo '--- bound agency ---'; curl -s -m 5 http://169.254.169.254/openstack/latest/meta_data.json | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['meta'].get('agency_name'), d['meta'].get('user_domain_id'), d.get('project_id'), d['meta'].get('region_id'))"
'@
```

怎么读结果：

- `hostname` 形如 `<HOST>` → 这个 IP 就是 master 节点，Manager 直接在
  `https://<EIP>:9022/mrsmanager/`，不需要跳板。`/etc/hosts` 给出全部节点内网 IP。
- 监听 `9022` 的地址里有形如 `192.168.0.x` 的两个地址，其中一个是 Manager 浮点 IP。
- `/opt/VERSION` → MRS 版本。MRS 3.3.0-LTS 之前不支持 Guardian 方式；MRS 3.5.0 之前级联授权只支持安全模式。
- `hadoop.security.authentication` 为 `kerberos` → 安全模式，所有验证都要 kinit，且必须经 Ranger 赋权。
- `agency_name` 为空 → 集群没有绑定委托，属于控制台侧的前置工作，先让用户去 MRS 控制台绑定。

## 2. 判断已绑定委托的类型（只读）

Guardian 未启用时，HDFS 客户端访问 OBS 走的是集群绑定委托的临时凭据，所以一次目录列举就能判断委托类型：

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"
& "$s\node-client.ps1" -User admin -PasswordFile mgr_pass.txt -TimeoutSec 240 -Cmd 'hdfs dfs -ls obs://<OBS_FS>/ 2>&1 | grep -v "INFO\|DEBUG\|Debug is\|Acquire TGT\|Principal is\|Commit Succeeded" | tail -12'
```

这一步同时验证了 Manager 账号（admin 的密码就是 kinit 密码）和节点通道。顺带确认接口通道与集群现状：

```powershell
& "$s\mgr-cluster.ps1" -Action Status                        # 服务健康、配置状态
& "$s\mgr-cluster.ps1" -Action Alarms                        # 开工前的告警，记进报告
& "$s\mgr-user.ps1" -Action Get -Name rangeradmin            # rangeradmin 是否存在
& "$s\mgr-tenant.ps1" -Action List                           # 已有租户
```

| 结果 | 含义 | 下一步 |
|------|------|--------|
| 列出目录 | 云服务委托自己有 OBS 权限（"不启用 Ranger OBS 路径鉴权"流程的形态） | Ranger 流程仍需要普通账号委托，进入第 3 节 |
| `403 AccessDenied` | 仅代理型：策略只有 `iam:agencies:assume` | 正是 Ranger 鉴权流程的形态，进入第 3 节 |
| `bucket` 之类的参数异常 | 根路径不能列桶，必须带文件系统名 | 检查命令里的路径 |

`hdfs dfs -ls obs://`（不带桶名）在任何情况下都会报 `IllegalArgumentException: bucket`，不是故障。

`node-client.ps1` 会把密码经 SSH 标准输入喂给 kinit；若 admin 的 kinit 报 `Password expired`，说明这个 Manager 账号自身处于首登改密状态，先处理。

## 3. 确定普通账号委托名（只读，关键步骤）

Guardian 取凭据的第一跳是：用集群委托的临时 AK/SK，请求 IAM `POST /v3/auth/tokens`
（`methods: ["assume_role"]`，`assume_role: {domain_id, agency_name}`）。本技能自带的小程序用 Guardian 依赖的
同一套 SDK 签名重复这一跳，候选名字哪个能返回 201，哪个就是正确的委托名。**不碰集群。**

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"
# 1) 上传两个文件到节点
& "$s\mrs-scp.ps1" put "$s\iam-assume-check\run.sh" /tmp/iam-assume-check/run.sh     # 目录需先建，见下
& "$s\mrs-scp.ps1" put "$s\iam-assume-check\IamAssumeCheck.java" /tmp/iam-assume-check/IamAssumeCheck.java
# 2) 运行（sed 去 CRLF，以防 Windows 行尾）
& "$s\mrs-ssh.ps1" -Cmd 'mkdir -p /tmp/iam-assume-check && cd /tmp/iam-assume-check && sed -i "s/\r$//" run.sh IamAssumeCheck.java && IAM_AGENCY_ECS=<云服务委托> IAM_CANDIDATES="候选1,候选2" bash run.sh'
```

输出示例（2026-12-10 实跑）：

```
cluster agency <ECS_AGENCY>: temporary credentials OK | domain=8b54… | project=3066…
  assume not-exist-agency                       HTTP 400 token=no
  assume <ACCOUNT_AGENCY>                      HTTP 201 token=yes
ACCOUNT_AGENCY=<ACCOUNT_AGENCY>
```

- `HTTP 201` → 这个名字可用，把它填进 `token.server.access.label.agency.name`。
- `HTTP 400` → 名字不存在。其他 4xx → 名字存在但集群委托没有对它的代理权限，需要在 IAM 控制台处理。
- 所有候选都失败 → 把候选列表交给用户去 IAM 控制台核对，不要在 Guardian 里逐个试。

为什么不用 curl 或 Python 手写签名：华为云这套 SDK 的签名串是
`"SDK-HMAC-SHA256\n" + X-Sdk-Date + "\n" + hex(sha256(CanonicalRequest))`，并且 `x-security-token` 参与签名；
自己复现容易踩坑，直接用节点上已有的 SDK 最可靠。

## 4. 核对 OBS 文件系统名是否真实存在（只读）

OBS 的桶域名对不存在的名字返回 404，对存在但无权限的名字返回 403：

```powershell
curl.exe -sk -o NUL -w "%{http_code}" "https://<OBS_FS>.obs.<region>.myhuaweicloud.com/"
```

只用来核对用户给出的名字是否笔误。桶名在区域内全局唯一，**不要**用它去枚举猜测：命中的通用名很可能是别的账号的。

## 5. 重启前检查

```powershell
& "$s\node-client.ps1" -User admin -PasswordFile mgr_pass.txt -TimeoutSec 180 -Cmd 'yarn application -list -appStates RUNNING,ACCEPTED 2>&1 | grep -E "Total number|application_[0-9]"'
& "$s\mgr-cluster.ps1" -Action Alarms          # 记下现有告警（可能与本次操作无关，但要在报告里区分）
& "$s\mgr-cluster.ps1" -Action Running         # 没有别的命令在执行
```

Total 为 0 才执行"重启配置过期的实例"（`mgr-cluster.ps1 -Action RestartStale` 自己也会要求过期服务全部为"良好"）。

## 6. 预检结论

把下面几行填好再进入 Guardian 步骤：

```
集群入口      = <IP>  (角色: master1 / 跳板机)
Manager       = https://<IP>:9022/mrsmanager/   账号 = admin
MRS 版本      = <版本>        认证模式 = <安全 / 普通>
已部署组件    = <Manager 服务列表>
OBS_FS        = <并行文件系统名>
云服务委托    = <agency_name>   （直接访问 OBS: 403 / 成功）
普通账号委托  = <实测得到的名字>  （assume: HTTP 201）
AccessLabel   = <已开通 / 未知>
rangeradmin   = <初始密码已给 / 已完成首登改密>
Yarn 运行作业 = 0        现有告警 = <条数>
```
