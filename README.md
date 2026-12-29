# agent-sop-java-game

AI SOP 三层平铺架构中的 **第 2 层（L2）Java 游戏服务端通用技术栈研发包（`.ai-stack`）**。

本仓库提供 100% 跨 Java 游戏服务端项目零修改复用的通用研发资产：工程红线规范、状态型游戏服架构原则、17 项游戏服已知缺陷模式库、框架无关双轨验收方法论、Maven/Gradle 通用测试执行与防假绿门禁脚本、JDK/构建工具诊断脚本，以及第 3 层最小宿主骨架初始化器。

## 三层架构定位

| 层级 | 目录 | 职责边界 |
|---|---|---|
| L1 通用流程引擎 | `.ai-sop/` | 任务生命周期、状态机、Hook 守护、通用检查与投影安装器 |
| **L2 技术栈研发包（本仓库）** | **`.ai-stack/`** | **Java 游戏服通用编码/架构/缺陷规则、双轨验收方法论、JVM 测试门禁、JDK 诊断与宿主骨架初始化** |
| L3 宿主项目上下文 | `.ai-workspace/` | 宿主私有模块图谱、API 签名、配置表与业务测试夹具 |

## 目录结构

```text
agent-sop-java-game/
├── README.md                              # 本说明文档
├── .gitignore                             # 本仓库忽略规则
├── stack.json                             # L2 栈元数据与入口清单
├── stack-policy.json                      # L2 策略（兼容 L1 project-policy.schema.json）
├── rules/
│   ├── coding-style-base.md               # 外科手术修改、遗留扩展三铁律、中文注释与异常日志规范
│   ├── architecture-principles.md         # 七段请求链路、条件/状态/展示分离、串行队列与跨服边界
│   └── defect-catalog.md                  # 17 项游戏服已知缺陷模式库、伪代码正反例与严重度分级
├── skills/
│   ├── dual-track-acceptance/SKILL.md     # 框架无关双轨验收（CONTRACT + MATRIX_SCAN）方法论
│   ├── spec-grill/SKILL.md                # 审批前 10 大边界反诘消歧（GRILL-01..GRILL-10）
│   ├── proof-carrying-audit/SKILL.md      # 游戏服三路正交窄域猎手 + 反证审计（L1 通用框架特化）
│   ├── exploit-red-teamer/SKILL.md        # 黑帽红队八大攻击向量（EXP-01..EXP-08）与零作弊 PoC
│   ├── clean-room-test-generator/SKILL.md # 双盲洁净室契约测试 + JDK 25 内存热变异门禁
│   └── stateful-pbt-tester/SKILL.md       # 状态型 PBT + 极简影子模型 + Swarm + ddmin Shrink
├── scripts/
│   ├── jvm-test-evidence.ps1              # JUnit XML 报告防假绿核验库（零执行/过期/跳过/清单校验）
│   ├── run-jvm-tests.ps1                  # 单/多模块 Maven & Gradle 通用测试执行入口
│   ├── check-design-contract.ps1          # 三表设计契约（STM-*/INV-*/PFS-* + 靶点校验）门禁
│   ├── check-quint-spec.ps1               # 可选 Quint / TLA+ 形式化规约门禁
│   ├── run-exploit-gate.ps1               # 红队攻防门禁执行器
│   ├── run-t4-zero-bug-gate.ps1           # T4 零缺陷综合总编排门禁
│   ├── run-nightly-fuzzing.ps1            # 夜间 10,000+ 种子持续混沌 Fuzz 编排与失败回放器
│   ├── doctor-stack.ps1                   # JDK 版本匹配与 Maven/Gradle 可用性诊断
│   ├── init-host.ps1                      # 第 3 层最小宿主骨架初始化（支持 Team / Solo 模式）
│   └── tests/
│       ├── run-jvm-tests.tests.ps1        # 全仓自动化自测套件
│       └── zero-bug-gates.tests.ps1       # 零缺陷门禁与夜间 Fuzz 脚本测试套件
├── templates/
│   ├── design-contract-starter.md         # 三表设计契约标准模板
│   ├── audit-evidence-card.template.json  # 三路正交猎手审计证据卡模板
│   ├── host-semantics.template.json       # 宿主字节码语义声明（DomainBytecodeSemantics）模板
│   └── ai-workspace/
│       └── context/                       # init-host.ps1 使用的 L3 宿主上下文模板
└── zero-bug-game-kit/                     # 零宿主耦合 JDK 25 可复用质量平台 Maven 组件（io.agentsop:zero-bug-game-kit）
```

## 快速接入宿主项目

### 0→1 新项目冷启动（3 步）

在全新 Java 游戏服务端宿主根目录依次执行：

```powershell
# 1. 引入 L1 通用引擎（Git 推荐 submodule；SVN 或无 submodule 可改用 git clone）
git submodule add https://github.com/jitawangzi/agent-sop.git .ai-sop

# 2. 首次安装 L1（生成根入口 ai-sop.ps1、tools/ai-sop/ai-sop.lock.json 与多端 IDE 挂载）
pwsh -NoProfile -File ./.ai-sop/distribution/bootstrap/install-ai-sop.ps1 -Mode Auto -Action Install

# 3. 挂载 L2 技术栈包并初始化 L3 宿主最小骨架（按需选择 Team 或 Solo）
# Team 模式（.ai-workspace / .ai-specs 独立仓库协作，宿主代码人工合入）
pwsh -NoProfile -File ./ai-sop.ps1 InitHost -Stack <agent-sop-java-game-repo-url-or-path> -CollaborationMode Team
# Solo 模式（.ai-specs 与 .ai-workspace 随宿主仓库共享管理）
pwsh -NoProfile -File ./ai-sop.ps1 InitHost -Stack <agent-sop-java-game-repo-url-or-path> -CollaborationMode Solo
```

> **T4 强门禁说明**：L2 默认生成的 `.ai-workspace/context/verification-commands.json` 为保持领域中立，未预置 `tierGates.T4.requiredBatches`（T1/T2/T3 不受影响；直接以 T4 完结会按 fail-closed 触发 `T4_HOST_GATES_UNCONFIGURED`）。需要启用 T4 业务验收硬门禁时，请在宿主 `.ai-workspace/context/verification-commands.json` 中声明本服 `tierGates.T4.requiredBatches` 及对应验收 Profile。
>
> **VCS 交付策略默认说明**：`InitHost -CollaborationMode Team` 默认生成 `vcsDeliveryPolicy.hostCode = "manual"`（宿主代码由人工审阅提交），如需改为 `"local-commit-only"` 或 `"auto-push"`，请在宿主 `.ai-workspace/context/project-policy.json` 中显式覆盖。

### 日常同步与诊断

```powershell
# 同步 L2 技术栈版本、刷新 tools/ai-sop/ai-stack.lock.json 与三层投影
pwsh -NoProfile -File ./ai-sop.ps1 SyncStack -StackRef <tag-or-branch>

# 环境诊断（L1 doctor.ps1 会自动串联调用 .ai-stack/scripts/doctor-stack.ps1）
pwsh -NoProfile -File ./ai-sop.ps1 Doctor
```

## 通用 JVM 测试执行器

```powershell
# 单模块或多模块 Maven（自动优先使用 mvnw/mvnw.cmd，破除 <skipTests>true</skipTests>；宿主 POM 已声明 Surefire 时沿用宿主配置，否则自动回退 Surefire 3.5.2）
pwsh -NoProfile -File ./.ai-stack/scripts/run-jvm-tests.ps1
pwsh -NoProfile -File ./.ai-stack/scripts/run-jvm-tests.ps1 -Project game -Test SampleServiceTest

# 显式指定 Surefire 版本并校验预期测试清单（清单文件需按宿主项目测试集合自行维护）
pwsh -NoProfile -File ./.ai-stack/scripts/run-jvm-tests.ps1 -Project core -SurefireVersion 3.5.3 -ExpectedTestsFile <path-to-expected-tests.json>

# Gradle 项目（自动优先使用 gradlew/gradlew.bat 并强制 --rerun-tasks；支持 Class#m1+m2 多方法选择器）
pwsh -NoProfile -File ./.ai-stack/scripts/run-jvm-tests.ps1 -Project app -Test com.example.AppTest#testA+testB
```

## 运行本仓库自测

```powershell
pwsh -NoProfile -File ./scripts/tests/run-jvm-tests.tests.ps1
```
