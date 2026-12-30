---
name: stateful-pbt-tester
description: 有状态属性测试（Stateful PBT）与极简影子参考模型专家。基于 zero-bug-game-kit 的 StatefulPropertyEngine + SwarmConfigMutator + SequenceShrinker 基座，严格遵循“先读需求设计与协议注释，再建影子模型”原则，直接从三表设计契约（STM-* / INV-* / PFS-*）编写 50~80 行极简 ShadowModel，串联跨自然日/业务日、精准边界毫秒、存档冷重载、断线重登与连续重发等环境恶魔动作，对状态型玩法发动长序列随机轰炸并自动 Shrink 坍缩为最短必现反例。
---

# Stateful PBT Tester Skill（有状态属性测试与影子参考模型 · L2）

> **层级定位**：本 Skill 位于 **L2 Java 游戏服务端技术栈包（`.ai-stack/skills/stateful-pbt-tester/SKILL.md`）**，配套 `zero-bug-game-kit` 的 `io.agentsop.zerobug.stateful.*` 通用属性测试引擎与 `SwarmConfigMutator` 跨项目复用。

## 一、 接入四步法

1. **先读契约与协议注释，再编写 50～80 行极简 `ShadowModel`**：建模前先按顺位核对 `01_server_rules.md`、`06_design_contract.md` 与对应协议（如 `*Msg.proto`）字段注释（存量无规格模块以协议注释为准契约），严禁仅凭源码倒推假设；`ShadowModel` 严禁碰缓存、红点、持久化或异步框架，只用纯 Java `Map`/`int`/`long`/`boolean` 表达三表契约中的状态迁移（`STM-*`）、守恒方程（`INV-*`）与重置口径（`PFS-*`），导出确定性 `snapshotState()`；
2. **注册业务动作、不变量与恶魔动作**：
   - 正常/边界/非法业务动作统一经宿主 `ProtocolAndViewSpi` 正式协议入口发送；
   - 串联六类标准环境恶魔动作：跨 `00:00` 自然日、跨 `05:00` 业务日、精准边界 `T-1ms/T/T+1ms`、存档冷重载、断线重登全量对账（叠加 `ClientViewEquivalenceOracle`）与原样连续重发最近协议；
   - 按种子启用 `SwarmConfigMutator` 将限购/堆叠/批大小动态压缩至 `[1, 3]`，放大百倍边界碰撞概率（`finally` 无损还原）；
3. **运行长序列轰炸**：通过宿主 `stateful-pbt` 门禁或夜间万级种子脚本 `.ai-stack/scripts/run-nightly-fuzzing.ps1` 持续施压；
4. **持 64 位 `Seed` 1 秒复现修复**：任何失败均由 `SequenceShrinker`（4 阶段 ddmin）自动坍缩为最短 2～5 步确定性复现链，修复后重放失败种子并纳入永久回归种子库。
