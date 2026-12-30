---
name: spec-grill
description: 审批前 AI 设计漏洞反诘消歧官（Pre-Approval Spec Grill）。在请求人工签字锁定 01_server_rules.md / 06_design_contract.md 之前，自动对照《游戏服 10 大高频漏定边界清单》做只读筛查，只把真正漏定或二义的 3~5 个边界浓缩为带推荐默认项的单选题供人工 1 分钟拍板，拍板后自动回填 STM-*/INV-*/PFS-*（含客户端同步契约列）与可选靶点元数据并通过 check-design-contract.ps1 硬校验。
---

# Spec-Grill Skill（游戏服审批前设计漏洞反诘消歧官 · L2）

> **层级定位**：本 Skill 位于 **L2 Java 游戏服务端技术栈包（`.ai-stack/skills/spec-grill/SKILL.md`）**，跨所有 Java 游戏服务端项目通用；宿主 L3 可按需在 `.ai-workspace/skills/spec-grill/SKILL.md` 覆盖扩展本服专有枚举或规则。

## 一、 触发时机与四项铁律

1. **触发时机**：在 T3/T4 流程起草完 `01_server_rules.md` 与 `06_design_contract.md` 草案后、提交人工审批（`ApproveDesign`）之前自动激活；复杂 T2 需求动刀前也可手动调用做 1 分钟快速消歧。
2. **先只读排查，不拿已知项打扰人工**：先通读需求、设计稿、关联协议（含全部消息/字段注释）与配置表；凡文档或协议已明确的边界标记为 `CLEAR`，绝不重复追问。
3. **高杠杆收敛（每次最多 3～5 题）**：仅将真正未定义、前后矛盾或高风险二义漏点浓缩为 3～5 道带 `(Recommended)` 默认选项的单选题供人工 1 分钟拍板。
4. **回填即校验 + 契约紧贴协议**：拍板后立即回填 `STM-*` / `INV-*` / `PFS-*`（含 `客户端同步契约` 列）与头部单行 JSON 元数据块，并通过 `.ai-stack/scripts/check-design-contract.ps1` 硬校验；凡涉及协议特殊哨兵值（如 `""`/`0`/`-1` 表示全部/默认）或非标准同步分工（如客户端本地读表自算不推 `*Push`），必须在契约中注明并同步写入对应 `.proto` 字段注释，杜绝下游审计与红队误判。

## 二、 游戏服 10 大高频漏定边界清单（`GRILL-01` ～ `GRILL-10`）

| 清单编号 | 高频漏定边界维度 | 必查核心问题 | 回填目标 |
|---|---|---|---|
| `GRILL-01` | 上限与满包溢出策略 | 资源/货币/背包触达上限时：前置报错阻断、截断丢弃，还是超出转邮件？ | `STM-*` + `INV-*` |
| `GRILL-02` | 跨周期临界毫秒与过期未领 | `23:59:59.999` → `00:00:00` 或 `05:00:00` 瞬间请求归属口径？未领奖励过期清空还是邮件补发？ | `STM-*` + `PFS-*` |
| `GRILL-03` | 父子配置 ID 跨表归属校验 | 协议含父子关联配置 ID（如 `shopId + itemId`、`activityId + taskId`）时是否强校 `child.parentId == parentId`？ | `STM-*`（防 `EXP-03`） |
| `GRILL-04` | 批量操作原子性与重复 ID | 批量请求全成全败还是允许部分成功？输入数组含重复 ID（`[idA, idA]`）是报错拦截还是聚合去重扣费？特殊哨兵值（`""`/`0`/`-1`）语义是否已写入契约与 `.proto` 注释？ | `STM-*` + `INV-*` + `.proto` 注释 |
| `GRILL-05` | 客户端数据同步分工 | 新增/变更字段走登录全量包、按需查询 `Response` 还是主动 `*Push`？若存在客户端自算不推 `*Push` 等非标准分工，是否已写入契约与 `.proto` 注释？是否满足三态视图全等？ | `PFS-*`（客户端同步契约列）+ `.proto` 注释 + `pbt-target` |
| `GRILL-06` | 扣费与外部异步超时未知窗口 | 跨服 RPC、分布式锁或独立表写库发生超时/结果未知（`COMMITTED_BUT_TIMEOUT`）时：挂起对账、幂等重放还是补偿回滚？ | `PFS-*` + `dst-target`/`quint-spec` |
| `GRILL-07` | 关闭/下架/热更配置安全降级 | 功能关闭、活动结束或策划热更下架配置行后，老状态玩家发包如何安全降级不抛 NPE？ | `STM-*` + `DR-*` |
| `GRILL-08` | 灰度混跑与历史旧存档兼容 | 老玩家历史存档反序列化新增字段的默认值是什么？灰度混跑是否存在旧节点覆盖新字段风险？ | `PFS-*` + `DR-*` |
| `GRILL-09` | 并发连点与重复请求幂等口径 | 同一高价值请求短时并发或重发：返回幂等原结果还是返回幂等错误码且零重复扣费发奖？ | `STM-*` + `INV-*`（防 `EXP-05`） |
| `GRILL-10` | 联动事件与派生副作用 | 操作成功后是否触发领域事件推进任务/成就/排行/红点？派生奖励是否与主响应隔离？ | `STM-*` + 架构复用表 |

## 三、 回填与校验命令

回填后在 `06_design_contract.md` 头部写入单行留痕：
```markdown
<!-- spec-grill: {"checkedItems":10,"resolvedQuestions":3,"status":"PASSED"} -->
```

并执行硬校验：
```powershell
pwsh -NoProfile -File ./.ai-stack/scripts/check-design-contract.ps1 -ContractPath .ai-specs/features/<FeatureName>/06_design_contract.md -StrictStructuredTables -RequireClientSyncContract
```
