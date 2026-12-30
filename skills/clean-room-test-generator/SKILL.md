---
name: clean-room-test-generator
description: 双盲洁净室测试生成与 JDK 25 内存热变异反证加固专家。在不读取业务实现源码的物理隔离净室沙盒中，严格依据三表可执行设计契约（STM-* / INV-* / PFS-*）与 .proto 完整协议注释生成契约测试，并通过 zero-bug-game-kit 的 CleanRoomIsolationVerifier AST 门禁与 InJvmMutationEngine 高危算子 0 存活门禁彻底消灭测试“假绿灯”。
---

# Clean-Room Test Generator & Mutation Hardening Skill（双盲净室测试与热变异反证 · L2）

> **层级定位**：本 Skill 位于 **L2 Java 游戏服务端技术栈包（`.ai-stack/skills/clean-room-test-generator/SKILL.md`）**，配合 `zero-bug-game-kit` 的 `CleanRoomIsolationVerifier`（AST 隔离门禁）、`InJvmMutationEngine`（JDK 25 内存热变异引擎）与宿主 `DomainBytecodeSemantics.json` 跨项目复用。

## 一、 核心设计哲学

切断业务实现者与测试编写者之间的同源脑补污染（Tautological Testing）：
1. **物理双盲**：测试生成阶段仅读取 `01_server_rules.md`、`06_design_contract.md`（`STM-*` / `INV-*` / `PFS-*` 三表）、协议定义（**必读 `.proto` 全部消息与字段注释，含哨兵值语义与客户端同步分工**）与配置表，严禁翻看被测业务 `src/main/java` 实现源码；
2. **AST 反作弊守门**：`CleanRoomIsolationVerifier` 静态拦截反射后门、越界直调实现类、吞没 `AssertionError` 及无断言空壳测试；
3. **热变异反证**：`InJvmMutationEngine` 对目标生产类实施同进程字节码热变异（结束时 100% 无损恢复原始字节码），四类游戏服高危算子（删扣费、删发奖、删错误码守卫、删持久化/重置，签名由宿主 `host-semantics.json` 声明）强制 **0 存活**，常规算子总杀死率达到 `minMutationScore`（默认 `>= 80%`）。

## 二、 五步标准闭环

1. **校验三表契约与元数据**：运行 `.ai-stack/scripts/check-design-contract.ps1 -ContractPath <06> -StrictStructuredTables -RequireClientSyncContract`；
2. **仅凭契约与协议注释编写黑盒测试**：先通读三表契约与 `.proto` 完整消息/字段注释，逐行映射 `STM-*` 正反状态转换、`INV-*` 资产/计数守恒断言、`PFS-*` 跨周期自愈与冷重载等价断言，全部经正式协议分发入口注入；
3. **执行 AST 隔离 + 原版基线核验**：确保基线 100% 通过且零反射/越界调用；
4. **执行热变异反证**：若基线失败且确属代码违背契约，标记 `SPEC_CODE_MISMATCH` 交开发修复生产代码（严禁改测试迁就错误实现）；若变异体存活，仅依据脱敏盲区提示补强契约断言直至达标；
5. **归档永久回归并清理沙盒**。
