---
name: game-proof-carrying-audit
description: Java 游戏服务端三路正交窄域猎手 + 异构模型盲审 + 反证式审计门禁（Proof-Carrying Audit）专家。强制“先读需求设计与 .proto 协议注释，后审实现代码”的三层真源顺序，拆分为数值与资产守恒（NUMERICAL_ASSET）、跨表归属与遗留切面（CROSS_TABLE_LEGACY）、异步窗口与视图同步（ASYNC_VIEW_SYNC）三路正交只读猎手独立盲审，填报真实契约路径、源码行号与符号证据卡并经 L1 check-audit-evidence.ps1 硬校验防敷衍 PASS，且任何高危逻辑发现必须先经具备权威依据的 RED 复现测试确认（CONFIRMED_RED）方可修改生产源码。
---

# Proof-Carrying Audit Skill（Java 游戏服务端三路正交窄域盲审 · L2）

> **层级定位**：本 Skill 为 **L2 Java 游戏服务端技术栈包（`.ai-stack/skills/game-proof-carrying-audit/SKILL.md`）**对 L1 通用 `proof-carrying-audit` 的领域细化，定义游戏服三层真源读取顺序与三路正交窄域猎手角色枚举，并直接复用 L1 `.ai-sop/scripts/check-audit-evidence.ps1` 执行物理校验。

## 〇、 三层真源读取顺序（契约先于代码，严禁跳过）

三路只读猎手在阅读任何一条 `src/main` 实现代码之前，**必须严格按以下顺位先读契约与协议真源**，并将实际读过的文件路径写入证据卡 `contractSourcesRead[]`：

1. **第一顺位 — 需求与设计契约**：先检索并通读 `.ai-specs/features/<FeatureName>/` 下的 `01_server_rules.md` 与 `06_design_contract.md`（若为无历史规格目录的存量老模块，在 `contractSourcesRead` 中显式写入 `"spec:none"`）；
2. **第二顺位 — 协议原文与字段注释**：必读目标模块对应的 `*Msg.proto` 原文及**全部消息/字段注释**（含哨兵值如 `""`/`0`/`-1`、缺省批量语义、客户端同步分工说明）与关键配表字段注释——对无 `.ai-specs` 的存量老模块，`.proto` 注释即最高优先级准契约，`contractSourcesRead` 至少须包含实际读取的 `*Msg.proto` 路径；
3. **第三顺位 — 业务源码 `src/main`**：最后才读 Java 实现源码，对照前两层真源与通用安全红线审视实现，**严禁仅凭源码倒推业务意图或脑补限制条件**。

## 一、 游戏服三路正交窄域猎手角色枚举

每次审计必须按以下 3 个互不重叠的窄域视角并行或分轮独立只读审阅，**首轮互不共享结论**：

| 猎手角色 (`auditorRole`) | 聚焦单一靶点（绝不越界泛评） | 必填证据卡核查项 (`checks[]`) |
|---|---|---|
| `NUMERICAL_ASSET` | ① `int * count` 32/64 位乘法溢出与负数/0 绕过（避开契约/`.proto` 明确声明的合法哨兵语义，仅查其安全边界）；<br>② 除法/万分比取整截断损益不对等；<br>③ 批量数组重复 ID 未先聚合即逐项校验扣费；<br>④ 满上限/满包静默截断吞玩家消耗；<br>⑤ 权威资产入账与协议回包奖励一致性。 | 每个写入口的：① 参数/溢出校验行号；② 批量去重或原子扣费行号；③ 发奖与回包映射行号。 |
| `CROSS_TABLE_LEGACY` | ① 含父子关联配置 ID 时是否严格校验 `child.parentId == parentId`；<br>② 增量扩展遗留模块是否旁路公共前置门槛（功能开放/限购/支付校验）；<br>③ 对照 `04_change_impact.json` 核对遗留系统 8 大生命周期切面是否漏改。 | 每个协议/扩展点的：① 跨表归属校验行号；② 公共前置校验链复用行号；③ 关联生命周期切面同步行号。 |
| `ASYNC_VIEW_SYNC` | ① 异步 `await`/分布式锁挂起恢复后是否复用过期内存快照覆写；<br>② 查询懒重置与写入口防卫性周期自愈是否统一时钟口径（`00:00` vs `05:00`）并闭合落库；<br>③ 写接口增量 `Response`/`*Push` 与登录全量视图字段、口径、单位是否严格等价（核对 `06` 同步契约列与 `.proto` 注释声明的分工）。 | 每个异步/同步点的：① 周期自愈或挂起后重读校验行号；② 持久化写入行号；③ 登录全量视图与增量推送构造行号。 |

## 二、 证据卡落盘与 L1 硬校验

三路证据卡统一输出至 `.ai-specs/features/<FeatureName>/findings/audit-evidence-card-<role>.json`（模板见 `.ai-stack/templates/audit-evidence-card.template.json`），随后调用 L1 通用校验脚本：

```powershell
# 初审行号、符号、契约真源与三路角色齐备性校验
pwsh -NoProfile -File ./.ai-sop/scripts/check-audit-evidence.ps1 `
    -Feature <FeatureName> `
    -AllowedRoles NUMERICAL_ASSET,CROSS_TABLE_LEGACY,ASYNC_VIEW_SYNC `
    -RequiredRoles NUMERICAL_ASSET,CROSS_TABLE_LEGACY,ASYNC_VIEW_SYNC `
    -RequireContractSources

# 开启异构模型核验与改码前强制 CONFIRMED_RED（含 basis）反证门禁
pwsh -NoProfile -File ./.ai-sop/scripts/check-audit-evidence.ps1 `
    -Feature <FeatureName> `
    -AllowedRoles NUMERICAL_ASSET,CROSS_TABLE_LEGACY,ASYNC_VIEW_SYNC `
    -RequiredRoles NUMERICAL_ASSET,CROSS_TABLE_LEGACY,ASYNC_VIEW_SYNC `
    -RequireContractSources `
    -RequireCrossModel `
    -RequireConfirmedRedForFix
```

## 三、 高危发现先 `RED` 后修复闭环与防伪 `CONFIRMED_RED` 裁决

1. 猎手初报阶段一律记为 `proofStatus = "UNPROVEN_OBSERVATION"`，并填写 `basis` 说明判据出处；
2. 凡 `severity == "HIGH"` 的逻辑缺陷，**严禁直接修改生产代码**，须先通过最小单测或 `exploit-red-teamer` 跑出真实 `RED` 复现并回填 `CONFIRMED_RED` + `basis` + `reproTest`；
3. **防伪 `CONFIRMED_RED` 铁律**：每条 `CONFIRMED_RED` 的 `basis` 必须二选一明确指向：
   - **绝对安全/稳定性红线**（未捕获 NPE/越界/强转/格式崩溃、整数溢出变负、重复键多发少扣、并发双花、冷重载丢状态/复活、越权操作）；
   - **显式契约/协议违背**（标明具体违反了 `01_server_rules.md`、`06_design_contract.md` 或 `*Msg.proto` 的哪条声明）。
   - 若某特殊值（如 `""`/`0`/`-1`）或客户端本地算表同步方式已在 `01`/`06` 或 `.proto` 注释中明确声明，**属于合法设计，严禁判为缺陷**；若文档与 `.proto` 均未说明、且修改会改变对外交互语义又不涉及安全红线，须先向人工确认口径后再决定修代码或补文档；
4. 蓝队修复后原 `RED` 用例转绿并沉淀进永久回归集，多轮盲审直至新增 `CONFIRMED_RED` 清零。
