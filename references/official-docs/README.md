# 官方文档索引

本技能依据的华为云官方文档都在线查阅，这里只保留链接（文档版权属于华为，仓库不再附带原文与截图）。
每个页面把地址末尾的 `.html` 换成 `.md` 可以直接取到 Markdown 源文，便于核对。

## 存算分离主流程（用户指南）

| 主题 | 链接 |
|------|------|
| MRS存算分离概述 | https://support.huaweicloud.com/usermanual-mrs/mrs_01_0467.html |
| 配置Guardian服务启用Ranger OBS路径鉴权（主流程） | https://support.huaweicloud.com/usermanual-mrs/mrs_01_300419.html |
| 配置Guardian服务不启用Ranger OBS路径鉴权（对照流程） | https://support.huaweicloud.com/usermanual-mrs/mrs_01_300579.html |

## 各组件对接 OBS（用户指南）

| 组件 | 链接 |
|------|------|
| HDFS 客户端 | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248996.html |
| Yarn | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248997.html |
| MapReduce | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248998.html |
| Spark | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248992.html |
| Flink | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248991.html |
| Hudi | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248993.html |
| Impala | https://support.huaweicloud.com/usermanual-mrs/mrs_01_300642.html |
| HetuEngine | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248995.html |
| Hive | https://support.huaweicloud.com/usermanual-mrs/mrs_01_248989.html |

## 权限、租户与HetuEngine

| 主题 | 链接 |
|------|------|
| 用户组与角色过多导致 IAM 请求体被截断（含不参与 OBS 路径授权的内置组/角色表） | https://support.huaweicloud.com/usermanual-mrs/mrs_01_3010465.html |
| 添加 MRS 租户 | https://support.huaweicloud.com/usermanual-mrs/mrs_01_0305.html |
| 为 MRS 集群用户绑定租户 | https://support.huaweicloud.com/usermanual-mrs/mrs_01_300021.html |
| 访问 MRS 集群 Manager | https://support.huaweicloud.com/usermanual-mrs/mrs_01_0128.html |
| 创建 HetuEngine 权限角色 | https://support.huaweicloud.com/cmpntguide-lts-mrs/mrs_01_1714.html |
| 创建 HetuEngine 计算实例 | https://support.huaweicloud.com/cmpntguide-lts-mrs/mrs_01_1731.html |
| 添加 HetuEngine 的 Ranger 访问权限策略 | https://support.huaweicloud.com/cmpntguide-lts-mrs/mrs_01_1862.html |
| 从零开始使用 Flink（客户端准备步骤） | https://support.huaweicloud.com/cmpntguide-mrs/mrs_01_0473.html |

## 说明

- 文档在持续更新。技能是按 2026-12-10 的版本写的，实跑发现这个版本与 MRS 3.7.0-LTS 有几处不一致（Flink 客户端的 keytab 与密钥库、Hudi 示例代码的 API、Yarn `pi` 的暂存目录、Impala 的参数位置、HetuEngine 的 `--tenant default`），都记录在 `../components.md` 对应小节。
- 用户提供的一份离线保存的页面里，"配置Hive通过Guardian访问OBS"实际存成了 HetuEngine 页面，Hive 一篇是从官网补查的。
