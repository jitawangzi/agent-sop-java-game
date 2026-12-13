# Java 游戏服务端逻辑专项审计：已知缺陷模式库（Defect Catalog）

本文件属于第 2 层（`.ai-stack`）通用缺陷模式库，沉淀 Java 状态型游戏服务端高频高危的 **17 项已知缺陷模式**、典型伪代码正反例与严重度分级标准。

## 使用范围与宿主叠加约定

- **适用角色**：供 `logic-auditor`、`design-reviewer`、`implementation-auditor` 在高风险专项审查时使用，也供开发工程师在实现与自查阶段提前拦截隐患；本文件本身不为 T1/T2 额外增加独立审批门禁。
- **宿主项目叠加**：宿主项目可在第 3 层创建 `.ai-workspace/context/defect-checkpoints.md`（或兼容既有 `.ai-workspace/context/logic-audit-game-server.md`），将本目录中的通用缺陷模式映射到宿主具体的存储框架、玩家队列、时钟工具与验证命令。
- **审计证据纪律**：必须以当前源码与功能规格为证据；与强制规范冲突必须如实报告，不能以“设计已批准”豁免。报告中需标明实际检查项与不适用项及原因，不得把勾选清单冒充已执行测试。

---

## 17 项游戏服已知缺陷模式库

> 说明：加粗代号（**`LAZY_RESET_UNPERSISTED`**、**`LIMIT_STATE_POISONING`**、**`IN_MEMORY_TEST_MIRAGE`**）为跨层共享的标准机器识别代号；其余条目保留清晰描述性模式名与英文标识，便于审查定位与宿主映射。

| # | 模式 / 标准标识 | 风险与典型表现 | 通用检查点与验证方法 | 默认严重度参考 |
|---|---|---|---|---|
| 1 | 并发重入与竞态 (`CONCURRENT_REENTRANCY`) | 条件判断后跨越异步等待或并发窗口再次执行关键副作用，导致双倍发奖、超额扣费或状态错乱 | 核查单玩家串行队列归属、跨玩家/跨节点锁范围与释放、异步回调重入与重复请求幂等防护 | BLOCKER / MAJOR |
| 2 | 锁内外快照不一致 (`STALE_SNAPSHOT_ACROSS_LOCK`) | 加锁前或异步挂起前读取旧对象快照，持锁/恢复后直接基于旧快照计算并回写覆盖 | 确认受保护作用域内重读最新必要状态；确认不持锁执行无关慢 IO 引发超时或死锁 | MAJOR |
| 3 | 缓存/持久化不一致 (`CACHE_PERSISTENCE_DIVERGENCE`) | 回包或内存缓存已更新，但落库失败、延迟丢写，或旧异步回写任务晚到覆盖新状态 | 核查托管模块保存链、独立实体写入契约、落库完成信号、重登/切节点与失败恢复路径 | BLOCKER / MAJOR |
| 4 | 持久实体装配缺失 (`PERSISTENT_ENTITY_WIRING_MISSING`) | 新增持久化模块或实体漏接加载、注册、保存、脏标记或删除生命周期链，导致重启丢数据 | 核查宿主模块注册表与持久实体装配清单；禁止绕过公共存储框架自造孤立结构 | BLOCKER |
| 5 | 恶意输入与跨账号越权 (`UNTRUSTED_INPUT_OR_CROSS_ACCOUNT`) | 直接信任客户端上报的玩家归属、奖励数量、折扣、进度、层数或跳过前置步骤的请求顺序 | 核查玩家身份来自可信连接上下文、参数范围/归属/资格/重复领取校验与乱序请求拦截 | BLOCKER |
| 6 | 测试入口污染 (`TEST_HOOK_PRODUCTION_POLLUTION`) | 正式业务逻辑调用调试/GM 后门、测试夹具或条件豁免开关直接改状态，或生产环境未隔离测试权限 | 核查正式链路只走生产协议与业务服务；测试辅助仅用于准备/观察/清理并具备严格环境边界 | BLOCKER / MAJOR |
| 7 | 关键副作用非原子 (`NON_ATOMIC_CRITICAL_SIDE_EFFECT`) | 扣费、发奖、领取位更新、事件广播等组合副作用只成功一半，导致吞道具、白嫖奖励或状态悬挂 | 枚举每个失败窗口的回滚/补偿策略、多项消耗部分失败防护与稳定幂等键设计 | BLOCKER / MAJOR |
| 8 | 奖励与回包不一致 (`REWARD_RESPONSE_MISMATCH`) | 协议响应返回了未实际入账的预览奖励，或已入账奖励漏填响应/与资源通知口径冲突 | 核查响应携带实际发放结果、资源增量与通知分工一致、流水日志与客户端展示对齐 | MAJOR |
| 9 | **`LAZY_RESET_UNPERSISTED`** | 查询展示接口中在内存执行懒重置并返回新值，但变更未纳入持久化保存链路，重启或冷读后旧值复活 | 确认查询副作用进入托管保存或显式写入契约；等待保存完成后新对象冷读断言；写入口独立自愈 | BLOCKER / MAJOR |
| 10 | **`LIMIT_STATE_POISONING`** | 未先校验并重置旧周期计数，直接在旧周期次数上累加后再覆写当前周期标识，导致新周期额度被污染或提前锁死 | 确认写入口先按统一时间口径重置旧周期计数，再校验额度并累加，最后更新周期标识；覆盖未先查直接写与跨天边界 | BLOCKER / MAJOR |
| 11 | **`IN_MEMORY_TEST_MIRAGE`** | 测试仅断言协议响应或同一内存玩家对象字段，误把内存可见性当作持久化落库证明 | 确认测试包含真实保存完成边界 → 从底层存储或序列化载体冷重载新对象 → 断言真实字段（协议刷新不等同冷重载） | MAJOR |
| 12 | 补偿/迁移不幂等 (`NON_IDEMPOTENT_COMPENSATION_OR_MIGRATION`) | 超时重试、跨天补偿、补发邮件或旧数据懒迁移重复触发，导致重复发奖或反复覆盖已推进进度 | 核查已结算标记、数据版本号/周期键、重放测试与中途中断后的恢复测试 | BLOCKER / MAJOR |
| 13 | 周期口径不一致 (`CYCLE_BOUNDARY_MISMATCH`) | 自然日（`00:00`）与业务日（如 `05:00`）混用、活动结束与销毁窗口混用、不同模块时钟/时区口径不一致 | 核查宿主统一时钟源、跨日/跨周事件与活动/排行周期定义，逐字段核对保留/重置/补偿口径 | MAJOR |
| 14 | 重登重建缺失 (`RELOGIN_REBUILD_MISSING`) | 玩家断线重连、重新登录或切服后，未正确重建事件监听、内存派生索引、运行时缓存、红点或初始推送 | 核查新对象加载链路、模块/活动登录恢复钩子及多次登录重复触发的幂等性 | MAJOR |
| 15 | 灰度回写覆盖 (`ROLLING_UPGRADE_OVERWRITE`) | 滚动发布或灰度混跑期间，旧版本进程读取并回写包含新字段的数据，静默丢弃新字段或回退状态 | 核查“新读旧”默认值与“旧写新”保留策略、客户端能力兼容与发布窗口约束，必要时制定双写或兼容迁移方案 | MAJOR |
| 16 | 日志不可追溯 (`UNTRACEABLE_LOGGING`) | 静默吞异常、仅记录无上下文错误码、漏传异常对象丢失堆栈，或关键状态流转无审计痕迹 | 核查每个 `catch` 至少 `warn`/`error` 并传异常对象，日志携带玩家/活动/配置/操作/关键状态且脱敏敏感字段 | MINOR / MAJOR |
| 17 | 自然稳定假设 (`NATURAL_STABILIZATION_FALLACY`) | 对已知异常窗口、历史脏数据或发布不一致缺乏修复手段，仅以“发版后/次日自然恢复”替代补偿与恢复方案 | 确认存在可执行的止损、补偿或数据修复步骤与验证证据，禁止用口头假设跳过恢复设计 | MAJOR / MINOR |

---

## 典型错误与修正形态（审查参考伪代码）

> 下列示例为语言与框架无关的审查用伪代码，不绑定任何特定宿主类库。

### 1. `LIMIT_STATE_POISONING`（限购/周期计数污染）

```text
错误：
  state.count = state.count + 1
  state.cycleDay = clock.currentBusinessDay()

正确：
  today = clock.currentBusinessDay()
  if (state.cycleDay != today):
      state.count = 0
      state.cycleDay = today
      persistence.markDirty(state)
  assert state.count < config.dailyLimit
  executeCostAndRewardClosure(...)
  state.count = state.count + 1
  persistence.markDirty(state)
```

先覆写新周期或未重置就累加会把旧周期计数固化到新周期。写入口必须复用与查询入口一致的时间口径独立自愈，不能假设客户端一定先调用过查询接口。必测路径：`旧周期已达上限 → 跨越周期后不调查询直接调写接口 → 再次查询/写入 → 保存后冷读重登`。

### 2. `LAZY_RESET_UNPERSISTED` / `IN_MEMORY_TEST_MIRAGE`（懒重置未落库与内存测试幻觉）

```text
错误：
  // 生产查询接口
  if (state.cycleDay != today):
      state.count = 0
      state.cycleDay = today
      // 遗漏脏标记或独立表写入
  return buildView(state)

  // 测试断言
  resp = invokeQuery(player)
  assert resp.count == 0
  assert player.getState().count == 0   // 仅验证同一内存对象，未验证落库

正确：
  // 生产查询接口
  if (state.cycleDay != today):
      state.count = 0
      state.cycleDay = today
      persistence.markDirtyOrSave(state)
  return buildView(state)

  // 测试断言
  invokeQuery(player)
  persistence.flushAndWait(player)
  reloadedPlayer = persistence.coldLoadNewInstance(player.id)
  assert reloadedPlayer.getState().cycleDay == today
  assert reloadedPlayer.getState().count == 0
```

托管保存架构不因此强制在每个查询里同步落库，但必须确认字段被纳入真实保存链且在冷重载测试中验证；独立表实体必须严格遵循宿主显式写入契约。

### 3. `NON_ATOMIC_CRITICAL_SIDE_EFFECT`（重复发放与批量部分失败）

```text
错误：
  grantRewards(player, rewardList)
  if (state.claimed):
      throw ALREADY_CLAIMED
  // 或者逐项循环扣除多项消耗：
  for (cost in costList):
      deductSingle(player, cost)   // 前项扣除成功，后项余额不足抛出异常

正确：
  assert !state.claimed
  assert isAllCostsEnough(player, costList)
  deductCostsAtomicallyOrWithRollback(player, costList)
  actualRewards = grantRewards(player, rewardList)
  state.claimed = true
  persistence.markDirtyOrSave(state)
  return buildResponse(actualRewards)
```

“加锁”或“写在同一个方法里”本身不构成事务证明。必须枚举扣费后、发奖后、持久化前和回包失败时的重试行为，验证不会双发或静默吞资源。

### 4. `CONCURRENT_REENTRANCY` / `STALE_SNAPSHOT_ACROSS_LOCK`（异步重入与过期快照）

```text
错误：
  snapshot = loadState(playerId)
  if (snapshot.canClaim()):
      remoteRpc.verifyAsync(playerId).thenAccept(ok -> {
          // 直接在回调线程使用挂起前快照修改并保存
          snapshot.claimed = true
          saveState(snapshot)
      })

正确：
  if (!state.canClaim() || state.inFlight):
      return reject()
  state.inFlight = true
  remoteRpc.verifyAsync(playerId).whenComplete((ok, err) -> {
      playerQueue.execute(playerId, () -> {
          try {
              latest = loadLatestState(playerId)
              if (err != null || !ok || !latest.canClaim()):
                  log.warn("远程校验未通过或状态已变更，放弃领奖 playerId={}", playerId, err)
                  return
              applyClaimAndPersist(latest)
          } finally {
              clearInFlightFlag(playerId)
          }
      })
  })
```

---

## 审计严重度分级与报告格式

| 级别 | 判定标准 |
|---|---|
| `BLOCKER` | 可导致跨账号越权、必然数据错乱/丢失、重复发放关键资源、扣费不发奖或静默绕过核心校验链的严重缺陷 |
| `MAJOR` | 高风险状态机错误、持久化/冷读恢复不一致、跨周期边界错乱、并发竞态或缺乏必要恢复方案 |
| `MINOR` | 已定位但影响面受限的边界风险、可观测性不足或局部代码异味 |
| `INFO` | 有源码/配置证据支撑的架构观察或渐进改进建议 |

每条审计发现必须包含：
1. **模式名 / 标准标识**（引用本目录 17 项之一或宿主补充条目）；
2. **文件与精确位置**（文件路径 + 类/方法/行号）；
3. **触发前提与状态轨迹**（输入序列、并发/跨天/重登路径）；
4. **实际后果**（对资产、持久化状态或一致性的具体影响）；
5. **修正建议与验证方法**（给出可执行回归或冷读验证方式）；
6. **未验证范围声明**（如某项跨服/集成检查未实际运行，必须显式标明，严禁伪称已验证）。
