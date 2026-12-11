# 兜底：用 agent-browser 操作 MRS Manager / Ranger

**v1.1.0 起本页不再是常规路径**：Manager 与 Ranger 的全部操作由脚本直接调接口完成，见 [manager-api.md](manager-api.md)
（服务配置、同步 / 重启、用户组与用户、租户、客户端、Ranger 策略）。只有在接口随 Manager 版本失效、一时又找不到新接口时，
才按本页用浏览器操作。依赖 `agent-browser` skill（先 `agent-browser skills get core` 读它的核心循环）。
全部命令通过本技能的包装器执行，不要裸敲 `agent-browser`。

## 包装器

```powershell
$s = "$env:USERPROFILE\.claude\skills\mrs-guardian-ranger-obs\scripts"
& "$s\ab-login.ps1" -ManagerUrl https://<EIP>:9022/mrsmanager/   # 登录（凭据取自 cred 目录，存入 agent-browser auth vault）
& "$s\ab.ps1" snapshot -i -c                                         # 之后每条命令都带独立 session
```

`ab.ps1` 每次都会清掉 `HTTP_PROXY/HTTPS_PROXY/ALL_PROXY`（agent-browser 会把它们交给 Chrome，死代理会让所有页面打不开）、
设 `AGENT_BROWSER_NO_VERSION_CHECK=1`、加 `--ignore-https-errors`（集群自签证书）和 `--session mrs-mgr`。

## PowerShell 下必知的坑

| 现象 | 原因 | 做法 |
|------|------|------|
| `click @e3` 报 `Missing arguments for: click` | `@e3` 是 PowerShell 的 splatting 语法，被吞掉 | ref 一律加引号：`click "@e3"` |
| 带引号的 JS 传进去变形 | PowerShell 5.1 给原生命令传参时不转义内嵌双引号 | 用 `eval -b <base64>`，不要内联 |
| 页面刚打开快照里没有任何元素 | Angular 单页应用还在渲染 | `wait --fn "document.querySelectorAll('a,button').length > 5"` 后再快照 |
| 深链接打开却看到用户名/密码框 | Manager 会话空闲超时（约 10~15 分钟）被登出 | `agent-browser --session mrs-mgr --ignore-https-errors auth login mrs-mgr --no-navigate` 原地重登，再重新 `open` |
| `Element is covered by <div.ti3-modal>` | 修改敏感参数会先弹"注意"提示框 | 先快照，点掉提示框的"确定"再继续 |

大页面把快照落盘再读，省 token：

```powershell
$snap = "$env:USERPROFILE\.claude\tmp\mrs-work\snap"
& "$s\ab.ps1" snapshot -c | Out-File -Encoding utf8 "$snap\x.txt"
$lines = Get-Content "$snap\x.txt"
$i = ($lines | Select-String -Pattern 'cell "参数名"' | Select-Object -First 1).LineNumber
$lines[($i-1)..($i+12)] | Where-Object { $_ -match 'cell|textbox|LabelText' } | ForEach-Object { $_.Trim() }
```

## 入口与 URL

| 页面 | URL |
|------|-----|
| Manager 入口 | `https://<EIP>:9022/mrsmanager/`（`/` 和 `/mrsmgr/` 都是 404；入口路径看登录响应的 Cookie Path） |
| 首页 | `…/mrsmanager/homepage` |
| 服务概览 | `…/mrsmanager/service/service/detail/status/<Service>/<Service>?serviceName=<Service>&componentName=<Service>` |
| 服务配置 | `…/mrsmanager/service/service/detail/serviceConfiguration?serviceName=<Service>&componentName=<Service>` |

`<Service>` 用 Manager 里的服务名，例如 `Guardian`、`Ranger`、`Hive`、`Spark`、`Mapreduce`（注意小写 r）、`HetuEngine`。
Manager 浮点 IP 的判定：在节点上 `ss -ltnp | grep 9022`，同一进程监听的两个内网地址里非本机地址的那个。

## 登录

`ab-login.ps1` 做了三件事：凭据经 **cmd.exe 管道**送进 `agent-browser auth save --password-stdin`
（PowerShell 5.1 的管道到不了它的 stdin，会报 `Failed to read password from stdin`）；密码只进 agent-browser 的
auth vault；然后 `auth login` 自动识别 CAS 登录表单。登录成功后标题为 `FusionInsight Manager`，URL 落在
`/mrsmanager/homepage/detail/summary`。

## 首页能读到什么

- 顶部服务区：集群名 + 已部署服务链接（点服务名直达服务概览）。
- 告警表：告警 ID / 名称 / 级别。动手前记下来，事后区分"既有告警"和"本次引入的告警"。
- 右上 `下载客户端`、`更多`（重启 / 滚动重启 / 同步配置 / **重启配置过期的实例** / 健康检查 / 导出配置…）。

## 改一个服务参数（已实跑验证，以 Guardian 为例）

1. 打开服务配置 URL → 等渲染 → `snapshot -i -c`。关键元素：`保存` 按钮（未改前 disabled）、搜索框（placeholder
   `请输入关键字`）、左侧 `基础配置` / `全部配置`。
2. 点 `全部配置`。在搜索框 `fill` 参数名（支持子串），等 2~3 秒让表格过滤。
3. 快照落盘，按参数名定位到那一行：
   - 文本参数：该行里的 `textbox`。`fill "@eN" "值"`。
   - 布尔参数：行内两个 `LabelText`，第一个文字是 `true`、第二个是 `false`，点对应的 LabelText。
   - 枚举多选：值显示为若干个带删除叉的标签。
4. **参数表按过滤结果重新渲染，每换一次搜索词 ref 都会变**，改下一个参数前必须重新快照。
5. 确认布尔值：快照不显示勾选态。用 JS 读真实状态：
   ```powershell
   $js = 'JSON.stringify(["ti_auto_id_78","ti_auto_id_79"].map(id => id + "=" + document.getElementById(id).checked))'
   $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($js)); & "$s\ab.ps1" eval -b $b64
   ```
   单选框的真实 `<input type=radio id="ti_auto_id_N">` 的 id 写在 LabelText 的 hint 里（`id:ti_auto_id_N_radio`）。
6. 点 `保存`。若弹出"注意"提示（修改 `fs.obs.guardian.enabled` 必弹），点其 `确定`；再点一次 `保存`。
7. "保存配置"确认框会列出**修改项（旧值 → 新值）**，逐项核对后点 `确定`。
8. 进度到 100% 并显示 `操作成功。单击完成继续。` 后点 `完成`。

保存只是把值写进 Manager，实例的运行时配置文件此时**仍是旧值**，"配置状态"变为 `配置过期`。

## 同步配置

服务概览页 → `更多` → `同步配置` → `确定` → 各实例 100%、`操作成功` → `完成`。

## 重启配置过期的实例

首页 → `更多` → `重启配置过期的实例`：

1. 先弹 `验证身份`：用户名 admin，输入密码（`fill` 密码框）后 `确定` 才可点。
2. 再弹 `重启集群配置过期的实例`，列出每个配置过期的服务及其健康状态。逐个确认都是"良好"。
3. `确定` 后是三阶段进度：`1.校验请求参数` → `2.停止角色实例` → `3.启动角色实例`，`完成` 按钮在结束前是 disabled。

`fs.obs.guardian.*` 是全服务范围（core-site.xml）的参数，一次改动会让 HDFS、Yarn、Mapreduce、Hive、Spark、Flink、
HetuEngine、Impala、JobGateway、Guardian 共 10 个服务配置过期，重启期间这些服务短暂中断。

## 服务重启（单个服务）

服务概览页 → `更多` → `重启服务`（或 `滚动重启服务`）→ 按提示输入密码确认。

## 重启单个角色的全部实例（如 RangerAdmin）

服务概览页 → `实例` 页签 → 勾选该角色的所有实例 → `更多 > 重启实例` → 弹框输入密码 → `确定`。

## Ranger：身份与入口（实跑验证）

| 事实 | 内容 |
|------|------|
| 入口 | Manager 服务页点 `Ranger Web UI`，或直接开 `https://<EIP>:9022/mrsranger/#!/policymanager/resource`（经 Manager 单点，不需隧道） |
| OBS 策略列表 | `/mrsranger/#!/service/1/policies/0`（服务名 `obs`；Hive 是 5，Yarn 4，HDFS 2，HetuEngine 3） |
| 建策略的身份 | **必须是 rangeradmin**。用 admin 登录后进 Ranger 只能看，点 Add 报 `User 'admin' does not have delegated-admin privilege on given resources` |
| rangeradmin 怎么登录 | 在独立 session（`ab.ps1 -Session rgr …`）里打开 `/mrsmanager/`，用 CAS 表单登录 `rangeradmin`。首次登录会被带到"用户首次登录，请修改密码"页，改完回到登录页再用新密码登录一次 |
| REST 写请求 | 经 Knox 的 `POST /mrsranger/service/public/v2/api/policy` 被拒（fetch 得 400、`$.ajax` 得 404，原因未查明）；读请求正常。所以策略用表单建 |

rangeradmin 的初始密码向用户要。改密后的新密码记到 cred 目录的 `rangeradmin_pass.txt` 并告知用户。

## Ranger：新建一条 OBS 策略（实跑验证）

1. 开 `…/mrsranger/#!/service/1/policies/create/0`，然后 `reload`（hash 路由不一定触发渲染）。
2. 策略名：`fill "input[name=name]" "<名称>"`。
3. Resource Path 是 tagit 标签控件：`fill ".tagit-new input" "obs://<OBS_FS>/<目录>/"` 再 `press Tab`，值变成一个标签，
   输入框清空是正常现象。用 `document.querySelectorAll(".tagit-label")` 读已录入的标签。Recursive 默认开启。
4. 用户组：点 `Select Groups` 输入框，`type` 组名前缀，等下拉出现，`press Enter`。用 `fill` 不触发搜索。
5. 权限：点链接 `Add Permissions`，弹出 Read / Write 两个复选框，点选后对勾按钮被图标的伪元素遮住，
   用 JS 点：`document.querySelector(".editable-submit").click()`。之后链接文字变成 `Read Write`。
6. 行里那个可见的复选框是 `input[data-js=delegatedAdmin]`（委托管理员），**不要勾**。
7. 点 `Add`。成功回到列表；若还停在表单页，找页面上的 `alert` 文本看原因。

## Ranger：修改已有策略的路径（实跑验证）

1. 开 `…/mrsranger/#!/service/1/policies/<ID>/edit`，`reload`。
2. 删除旧标签：JS `document.querySelector(".tagit .tagit-close").click()`。
3. 录新标签（同上第 3 步），`find role button click --name "Save"`。

## Ranger：新建 Hive 策略（实跑验证）

与 OBS 的差别在资源和权限控件：

- 资源分三级，每级是一个资源类型下拉加一个 select2 输入：`[data-name="field-database"]`、`field-table`、`field-column`。
  录入方式是**真实击键**：点输入框、`type` 值、`press Enter`，然后 `press Escape` 关掉下拉遮罩。
  用 `fill` 只会留下残字。`field-table`、`field-column` 要各录一个 `*`（输入框里显示的 `*` 只是占位）。
  已选项读 `.select2-search-choice` 的文本；录错了点它的 `.select2-search-choice-close`。
- 权限弹窗里是 15 个复选框（select、update、create、drop、alter、index、lock、all、read、write、repladmin…）。
  用 JS 按 `value` 勾选需要的项再点 `.editable-submit`。
- 表单有 Allow / Deny / Allow Exceptions / Deny Exceptions 四段，第一段 `Select Groups` 才是 Allow Conditions。

## Manager：建用户组、建用户、改用户的组（实跑验证）

- 用户组：`系统 > 权限 > 用户组 > 添加用户组`，只有组名和描述，不选角色即"空角色"。
- 用户：`系统 > 权限 > 用户 > 添加用户`。密码框要点**带占位文字的那个输入框**（另一个是外层容器，填进去不生效）。
  "用户组 > 添加"是独立的小链接，不是按钮；弹出的"选择并加入用户组"里复选框本体是隐藏的，
  用 JS 按组的名字找到它所在行的 `input[type=checkbox]` 的 id，再 `click "label[for=<id>]"`；
  弹窗的确定按钮用 JS 点 `.ti3-modal button` 里文字为"确定"的那个。主组是下拉框，点开后在选项列表里选。
- 改用户的组：用户列表里该用户行的 `修改` > `添加`，同上。提交前先 `scroll up`，否则确定按钮被底部固定栏遮住。

## Manager："自定义"配置加一个键值（实跑验证）

`全部配置` 左侧树按角色分组，角色节点默认折叠。展开要点它的图标：`i.ti3-icon-plus-square#ti_auto_id_N_icon`
（节点的 id 用 `document.querySelectorAll(".ti3-tree-node-text")` 连同最近的 `.ti3-tree-content-box` 的 id 一起读）。
树靠下时节点会被页面底部固定栏遮住，先 `scrollintoview`。

"自定义"里每个参数文件一行，行首文字就是行名（如 `custom`、`mapred.core-site.customized.configs`、`hive.hive-site.customized.configs`）。
这行的两个输入框只有在一条特定顺序下才会被表单接收：先点该行的 `tp-icon[name="cloud-action-add"]` 新增一行，
用 `tp-icon[name="cloud-action-reduce"]` 删掉另一行，在剩下的行里输入名称、回车、值、回车，再做一次真实滚动。
否则"保存"一直是灰的，提示"配置未更改，不需要保存"。这条路径没有封装成脚本（常规做法是 `mgr-service-config.ps1 -Custom`）。
保存后的确认清单里应出现 `Name:<参数> | Value:<值>`，否则就是没进模型。

## Manager：建租户（实跑验证）

入口不是按钮：租户资源 > 租户资源管理 页面上，标题"租户资源管理"右侧的创建图标（`generic` 带 `name:cloud-action-state-create`，快照里没有角色标签，
`snapshot -i` 看不到，要在完整快照里找）。表单：

- 名称：字母、数字、下划线。
- 租户类型：单选，默认就是"叶子租户"（用 JS 读 `input[type=radio]` 的 checked 确认）。
- 计算资源：`ti-select` 多选，默认 Yarn，保持。
- 配置模式：基础，默认容量 20。
- 存储资源：`ti-select` 多选，默认 HDFS。不想要 HDFS 目录就点它的 `ti-dominator`，在下拉里选"——请选择——"，
  下方三个存储字段会消失。
- 服务：这台集群上是置灰的。

## Manager：把客户端下载到服务器（实跑验证）

首页 > 下载客户端：完整客户端 / 平台 x86_64 / 下载位置"服务器端" / 保存路径 `/tmp/FusionInsight-Client/`。
"组件列表"输入框是只读的，要点它右侧的 `...`（一个 `generic`）打开服务选择框，那里是隐藏的 checkbox（`label[for=id]` 可点），
默认全不勾；只勾需要的组件能大幅减小包体（只选 HetuEngine 约 800 MB，"所有服务"会大得多）。
提交后在节点上轮询该目录，文件大小不再变化即生成完成。产物是两层 tar，内层 `…ClientConfig` 目录里才有 `install.sh`。

## HSConsole：创建计算实例（兜底时的页面操作；常规做法是 `scripts/hsconsole.ps1`）

常规做法：`hsconsole.ps1 -Action Create -Tenant <租户> -Confirmed`（接口细节见 [manager-api.md](manager-api.md)）。下面是接口失效时的页面操作。

入口：Manager > 服务 > HetuEngine > 概览 > `HSConsole WebUI` 链接，经 Manager 单点，地址形如
`/component/HetuEngine/HSConsole/<实例id>/#/computeInstances`（实例 id 是 Manager 里 HSConsole 实例的 id）。要用**同时具备 `hetuadmin` 组和租户角色**的用户登录 Manager 再点。

- 页面是否认可该用户是管理员，看它自己发的 `…/v1/hsconsole/clusters/user_info` 响应（`auth` 为 `admin`）与 `tenant_info`。
  普通用户只看到"刷新"按钮。
- "创建配置"表单：所属租户是 `ti-select`（点 `ti-dominator`，在 `.ti3-dropdown-option` 里按文字点选）；容器内存、vcore、数量是数字输入框；
  "是否开启维护实例""是否开启动态伸缩""立即启动"是开关，关着时标签显示"否"，点一下变"是"。
- 提交后租户行出现"0 0 0 1"表示启动中，"1 0 0 0"表示运行中。刷新页面后租户行默认收起，展开图标被遮挡，用 JS 点 `.ti3-toggle-details`。
- 实例行的 `LINK` 是 Trino 集群概览，不是 SQL 编辑器。
