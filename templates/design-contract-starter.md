# 技术设计契约：`<FeatureName>`（`<功能中文名>`）

<!-- 审批前先按 .ai-stack/skills/spec-grill/SKILL.md 过筛 10 大边界，拍板回填后保留并更新下一行 spec-grill 留痕 -->
<!-- spec-grill: {"checkedItems":10,"resolvedQuestions":0,"status":"TODO_CONTRACT_PASSED"} -->
<!-- 无独立业务模块/测试页的纯底座功能可删除下一行 acceptance-target；常规业务功能（尤其 T4）请填写实际模块号与测试页文件名 -->
<!-- acceptance-target: {"moduleIds":["0x00"],"expectedPanelFiles":["TODO_CONTRACT_PANEL.html"],"includeLogin":false} -->
<!-- 新增/核心改造业务类接入变异反证门禁时保留并填写下一行 mutation-target -->
<!-- mutation-target: {"targetClasses":["com.example.game.TODO_CONTRACT_PKG.TODO_CONTRACT_Handler","com.example.game.TODO_CONTRACT_PKG.TODO_CONTRACT_Module"],"testClasses":["com.example.game.TODO_CONTRACT_PKG.TODO_CONTRACT_Test"],"acceptanceModuleIds":["0x00"],"minMutationScore":0.80,"enforceZeroCriticalSurvivors":true} -->
<!-- 状态机/周期密集玩法按需保留下一行 pbt-target（不涉及可删除） -->
<!-- pbt-target: {"testClasses":["com.example.game.TODO_CONTRACT_PKG.TODO_CONTRACT_StatefulPbtTest"],"minTrials":20,"stepsPerTrial":30,"requireClientViewOracle":true} -->
<!-- 含数值/批量/父子配置ID写协议的玩法按需保留下一行 exploit-target（不涉及可删除） -->
<!-- exploit-target: {"moduleIds":["0x00"],"fuzzerTestClasses":["com.example.game.TODO_CONTRACT_PKG.TODO_CONTRACT_ExploitTest"],"vectors":["EXP-01","EXP-02","EXP-03","EXP-04","EXP-05","EXP-06","EXP-07","EXP-08"]} -->

> **依据需求**：[01_server_rules.md](01_server_rules.md)  
> **调用模式**：`NEW` / `INCREMENTAL`  
> **非目标**：`TODO_CONTRACT_明确本次不涉及的边界`

---

## 一、 人工把关核心：可执行结构化契约三表（Executable Contract Tables）

### 表 1：状态机转换矩阵（State Transition Matrix, `STM-*`）

| 编号 (`STM-*`) | 当前状态 | 触发协议 / 系统事件 | 前置条件与参数约束 | 目标状态 | 预期回包 / 错误码 | 关联条款 (`BR`/`EX`) |
|---|---|---|---|---|---|---|
| `STM-01` | `TODO_CONTRACT_初始态` | `TODO_CONTRACT_Request` | 功能开启、条件满足、货币充足、未达周期上限 | `TODO_CONTRACT_目标态` | `errorCode = 0`，回包携带真实入账奖励 | `BR-01` |
| `STM-02` | `TODO_CONTRACT_任意态` | `TODO_CONTRACT_Request` | 消耗资源不足 | 状态保持不变（零脏改） | `RESOURCE_NOT_ENOUGH` | `EX-01` |
| `STM-03` | `TODO_CONTRACT_已达上限态` | `TODO_CONTRACT_Request` | 当前周期计数 `>=` 配表上限 | 状态保持不变（零扣费、零发奖） | `TODO_CONTRACT_LIMIT_ERR` | `EX-02` |
| `STM-04` | `TODO_CONTRACT_跨周期旧满额态` | **未先调查询接口**，直接发写协议 | 时钟已跨过重置边界，货币充足 | 先自愈重置旧计数为 `0`，再推进至 `count = 1` 并更新周期锚点 | `errorCode = 0` | `BR-02` |

### 表 2：全局业务守恒不变量清单（Global Conservation Invariants, `INV-*`）

| 不变量 ID (`INV-*`) | 守恒域（资产/计数/状态/跨服） | 数学恒等式 / 永真谓词 | 观测与断言入口 | 违背判定级别 |
|---|---|---|---|---|
| `INV-01` | 资产扣减与发放净额守恒 | `货币扣减净额 == 配表消耗单价 × 本次成功次数` 且 `Response.rewards == 权威入账多重集` | 协议账本对账 + 请求收尾审计 | `FATAL` |
| `INV-02` | 周期限购/计数上界守恒 | 同一周期标识内：`0 <= 已完成次数 <= 配表上限`，任何异常/并发重入下永不超限 | 模块内生不变量自检 `checkModuleInvariants` | `FATAL` |
| `INV-03` | 持久化冷重载与客户端三态等价守恒 | 任意成功写请求经冷序列化重载后一致，且「初始登录全量 ⊕ 增量 Response/Push 折叠 ≡ 重登全量 ≡ 冷重载全量」 | `ClientViewEquivalenceOracle` + `PersistenceAndFaultSpi` | `FATAL` |

### 表 3：持久化与故障恢复语义声明表（Persistence & Failure Semantics, `PFS-*`）

| 编号 (`PFS-*`) | 持久化单元 / 模块类 | 存储模式（主表快照 / 独立表 / 跨服 Redis+DB） | 跨天口径（`00:00` 自然日 / `05:00` 业务日 / 无） | 查询懒重置落库闭环 | 超时 / 崩溃窗口语义（幂等重放 / 挂起对账 / 快照回滚） | 客户端同步契约（`LoginResponse全量` / `按需Response` / `主动*Push` / `无前端视图`） | 冷重载验证方式 |
|---|---|---|---|---|---|---|---|
| `PFS-01` | `TODO_CONTRACT_Module` | 主表全量快照（无未豁免 `transient` 业务字段） | `00:00` 自然日 | 查询与写入口共用同一周期自愈函数并闭合写保护链 | 单玩家串行域内原子内存推进；未落盘前崩溃随上一完整快照回滚 | `TODO_CONTRACT_LoginResponse全量 + 写协议Response回传` | 存档冷序列化往返 + 三态全等校验 |

---

## 二、 架构复用、模块落点与协议核对

1. **既有能力复用表**：`TODO_CONTRACT_列出复用的 Handler/Module/Service/ConfigManager`
2. **受影响文件清单**：`TODO_CONTRACT_列出新增或修改的具体路径`
3. **对外协议字段设计核对表**（凡含特殊哨兵值如 `""`/`0`/`-1` 表示全部/默认，或存在非标准客户端同步分工如前端读表自算不推 `*Push`，须在此列明并同步写入对应 `.proto` 字段注释）：`TODO_CONTRACT_若无协议变更写明无新增/无修改`

---

## 三、 下游可验证技术契约条款（`DC-*` / `DR-*` / `TW-*`）

- **DC-01 `TODO_CONTRACT_核心数据与状态迁移契约`（依据：`BR-01`, `STM-01`, `INV-01`）**：`TODO_CONTRACT_写明唯一可独立验证的技术结论`
- **DR-01 `TODO_CONTRACT_兼容性、并发与故障恢复风险约束`（依据：`EX-01`, `PFS-01`）**：`TODO_CONTRACT_写明旧存档兼容或跨异步边界重检约束`
- **TW-01 `TODO_CONTRACT_可测性挂钩与门禁靶点`（依据：`AC-01`）**：`TODO_CONTRACT_写明双轨套件与 mutation-target / pbt-target / exploit-target 覆盖范围`
