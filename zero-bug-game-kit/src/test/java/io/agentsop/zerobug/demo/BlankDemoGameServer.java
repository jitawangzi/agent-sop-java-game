package io.agentsop.zerobug.demo;

import java.lang.annotation.Retention;
import java.lang.annotation.RetentionPolicy;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.google.protobuf.DescriptorProtos;
import com.google.protobuf.Descriptors;
import com.google.protobuf.DynamicMessage;
import com.google.protobuf.Message;

import io.agentsop.zerobug.core.QualityInvariantError;
import io.agentsop.zerobug.exploit.ExploitLedgerSnapshot;
import io.agentsop.zerobug.spi.ActorScopeSpi;
import io.agentsop.zerobug.spi.ClockAndRngSpi;
import io.agentsop.zerobug.spi.InjectedCutPointFaultException;
import io.agentsop.zerobug.spi.PersistenceAndFaultSpi;
import io.agentsop.zerobug.spi.ProtocolAndViewSpi;
import io.agentsop.zerobug.spi.ProtocolDispatchResult;
import io.agentsop.zerobug.spi.SwarmConfigSpi;

/**
 * 极简空白 Demo 游戏服（~250 行）。
 * 仅实现 5 大标准 {@code HostQualitySpi}，用于证明 {@code zero-bug-game-kit} 在零宿主业务代码依赖下，
 * 可完整跑通静态守卫、双盲净室、内存热变异、有状态 PBT + Swarm、三态视图全等、红队 EXP-01~08、
 * 第 k 切点穷举故障、Actor 驱逐对撞与历史快照兼容性验证。
 */
public final class BlankDemoGameServer implements
		ClockAndRngSpi,
		ActorScopeSpi,
		ProtocolAndViewSpi<BlankDemoGameServer.DemoClientView>,
		PersistenceAndFaultSpi,
		SwarmConfigSpi {

	public static final int MSG_BUY = 0x1001;
	public static final int MSG_BATCH_CLAIM = 0x1002;
	public static final int MSG_STEP_INIT = 0x1003;
	public static final int MSG_STEP_SETTLE = 0x1004;

	private static final ObjectMapper MAPPER = new ObjectMapper();
	private static final Descriptors.FileDescriptor PROTO_FILE = buildDemoProtoFile();
	public static final Descriptors.Descriptor BUY_REQ_DESC = PROTO_FILE.findMessageTypeByName("DemoBuyReq");
	public static final Descriptors.Descriptor BUY_RESP_DESC = PROTO_FILE.findMessageTypeByName("DemoBuyResp");
	public static final Descriptors.Descriptor BATCH_CLAIM_REQ_DESC = PROTO_FILE.findMessageTypeByName("DemoBatchClaimReq");

	/** 规范化客户端视图（供 View A == View B == View C 全等对比） */
	public record DemoClientView(
			long gold,
			int itemCount,
			int dailyBuyCount,
			long mailOverflowCount,
			boolean stepInitialized) {
	}

	/** 玩家内存与持久化状态 */
	public static final class DemoPlayerState {
		public long gold = 1000L;
		public int itemCount = 0;
		public int itemCap = 100;
		public int dailyBuyCount = 0;
		public long lastResetDay = 0L;
		public long mailOverflowCount = 0L;
		public boolean stepInitialized = false;
		public Set<Integer> claimedBatchIds = new LinkedHashSet<>();

		public DemoPlayerState copy() {
			DemoPlayerState c = new DemoPlayerState();
			c.gold = this.gold;
			c.itemCount = this.itemCount;
			c.itemCap = this.itemCap;
			c.dailyBuyCount = this.dailyBuyCount;
			c.lastResetDay = this.lastResetDay;
			c.mailOverflowCount = this.mailOverflowCount;
			c.stepInitialized = this.stepInitialized;
			c.claimedBatchIds = new LinkedHashSet<>(this.claimedBatchIds);
			return c;
		}
	}

	private final AtomicLong clockMillis = new AtomicLong(1_780_000_000_000L);
	private volatile Long fixedClockMillis = null;
	private long rngSeed = 42L;
	private final Map<Long, DemoPlayerState> onlineStates = new LinkedHashMap<>();
	private final Map<Long, byte[]> persistedSnapshots = new LinkedHashMap<>();
	private final Object actorLock = new Object();

	// Swarm 可控限购上限与单价配置
	private volatile int maxDailyBuyLimit = 5;
	private volatile int unitPrice = 100;

	// 可切换故障注入开关（用于自测负例校准）
	public volatile boolean faultDropPushOnBuy = false;
	public volatile boolean faultDropPersistDailyBuy = false;
	public volatile boolean faultAllowOverflowPrice = false;
	public volatile boolean faultAllowDuplicateBatch = false;
	public volatile boolean faultAllowCrossTableSpoof = false;
	public volatile boolean faultAllowOutOfOrderSettle = false;
	public volatile boolean faultAllowLossyCapTruncation = false;
	public volatile boolean faultAllowConcurrentRace = false;

	// 第 k 切点故障录制/注入状态
	private boolean recordingCutPoints = false;
	private int activeCutPointCursor = 0;
	private int targetFaultCutPoint = -1;
	private String targetFaultKind = null;
	private final List<String> recordedLabels = new ArrayList<>();

	public DemoPlayerState ensurePlayer(long entityId) {
		synchronized (actorLock) {
			DemoPlayerState state = onlineStates.computeIfAbsent(entityId, id -> new DemoPlayerState());
			if (!persistedSnapshots.containsKey(entityId)) {
				persistedSnapshots.put(entityId, serializeState(state));
			}
			return state;
		}
	}

	public int getMaxDailyBuyLimit() {
		return maxDailyBuyLimit;
	}

	public ExploitLedgerSnapshot sampleLedger(long entityId) {
		synchronized (actorLock) {
			DemoPlayerState s = ensurePlayer(entityId);
			Map<String, Long> balances = new TreeMap<>();
			balances.put("gold", s.gold);
			balances.put("item", (long) s.itemCount);
			Map<String, Long> counters = new TreeMap<>();
			counters.put("dailyBuyCount", (long) s.dailyBuyCount);
			counters.put("claimedBatchSize", (long) s.claimedBatchIds.size());
			return new ExploitLedgerSnapshot(balances, counters, s.mailOverflowCount);
		}
	}

	// ---- ClockAndRngSpi ----

	@Override
	public long nowMillis() {
		Long fixed = fixedClockMillis;
		return fixed != null ? fixed : clockMillis.get();
	}

	@Override
	public void advanceMillis(long deltaMillis) {
		if (fixedClockMillis != null) {
			fixedClockMillis = fixedClockMillis + deltaMillis;
		} else {
			clockMillis.addAndGet(deltaMillis);
		}
	}

	@Override
	public void setFixedTimeMillis(long epochMillis) {
		fixedClockMillis = epochMillis;
	}

	@Override
	public void clearFixedTime() {
		fixedClockMillis = null;
	}

	@Override
	public void resetSeed(long seed) {
		this.rngSeed = seed;
	}

	public long currentSeed() {
		return rngSeed;
	}

	// ---- ActorScopeSpi ----

	@Override
	public <T> T callInEntityScope(long entityId, Callable<T> action) throws Exception {
		synchronized (actorLock) {
			return action.call();
		}
	}

	@Override
	public void evictEntity(long entityId) {
		synchronized (actorLock) {
			DemoPlayerState removed = onlineStates.remove(entityId);
			if (removed != null) {
				persistedSnapshots.put(entityId, serializeState(removed));
			}
		}
	}

	// ---- ProtocolAndViewSpi ----

	@Override
	public ProtocolDispatchResult sendProtocol(long entityId, int msgId, Message request) {
		if (faultAllowConcurrentRace) {
			return dispatchInternal(entityId, msgId, request);
		}
		synchronized (actorLock) {
			return dispatchInternal(entityId, msgId, request);
		}
	}

	@Override
	public List<ProtocolDispatchResult> sendProtocolConcurrent(long entityId, int msgId, Message request, int concurrency) {
		ExecutorService pool = Executors.newVirtualThreadPerTaskExecutor();
		CountDownLatch ready = new CountDownLatch(concurrency);
		CountDownLatch go = new CountDownLatch(1);
		List<Future<ProtocolDispatchResult>> futures = new ArrayList<>(concurrency);
		try {
			for (int i = 0; i < concurrency; i++) {
				futures.add(pool.submit(() -> {
					ready.countDown();
					go.await();
					return sendProtocol(entityId, msgId, request);
				}));
			}
			ready.await();
			go.countDown();
			List<ProtocolDispatchResult> results = new ArrayList<>(concurrency);
			for (Future<ProtocolDispatchResult> f : futures) {
				results.add(f.get());
			}
			return results;
		} catch (Exception e) {
			throw new IllegalStateException("并发协议分发失败", e);
		} finally {
			pool.shutdownNow();
		}
	}

	@Override
	public DemoClientView captureReloginFullView(long entityId) {
		synchronized (actorLock) {
			DemoPlayerState s = ensurePlayer(entityId);
			return toView(s);
		}
	}

	@Override
	public DemoClientView coldReloadAndCaptureFullView(long entityId) {
		synchronized (actorLock) {
			byte[] raw = persistedSnapshots.get(entityId);
			if (raw == null) {
				raw = encodeSnapshot(entityId);
			}
			DemoPlayerState reloaded = deserializeState(raw);
			onlineStates.put(entityId, reloaded);
			return toView(reloaded);
		}
	}

	@Override
	public void assertEntityInvariants(long entityId) {
		synchronized (actorLock) {
			DemoPlayerState s = ensurePlayer(entityId);
			if (s.gold < 0L) {
				throw new QualityInvariantError(
						QualityInvariantError.CODE_MODULE_INVARIANT_VIOLATION,
						entityId,
						"金币出现负值 gold=" + s.gold);
			}
			if (s.itemCount < 0 || s.itemCount > s.itemCap) {
				throw new QualityInvariantError(
						QualityInvariantError.CODE_MODULE_INVARIANT_VIOLATION,
						entityId,
						"道具数量越界 itemCount=" + s.itemCount + ", cap=" + s.itemCap);
			}
			if (s.dailyBuyCount < 0) {
				throw new QualityInvariantError(
						QualityInvariantError.CODE_MODULE_INVARIANT_VIOLATION,
						entityId,
						"每日购买次数非法 dailyBuyCount=" + s.dailyBuyCount);
			}
		}
	}

	// ---- PersistenceAndFaultSpi ----

	@Override
	public byte[] encodeSnapshot(long entityId) {
		synchronized (actorLock) {
			DemoPlayerState s = ensurePlayer(entityId);
			byte[] bytes = serializeState(s);
			persistedSnapshots.put(entityId, bytes);
			return bytes;
		}
	}

	@Override
	public void decodeAndVerifySnapshot(long entityId, byte[] rawBytes) {
		DemoPlayerState decoded = deserializeState(rawBytes);
		if (decoded.gold < 0L || decoded.itemCount < 0 || decoded.dailyBuyCount < 0) {
			throw new QualityInvariantError(
					QualityInvariantError.CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN,
					entityId,
					"快照字段语义非法 gold=" + decoded.gold + ", itemCount=" + decoded.itemCount);
		}
	}

	@Override
	public int recordFaultCutPoints(Runnable scenario) {
		Objects.requireNonNull(scenario, "scenario 不允许为 null");
		recordingCutPoints = true;
		activeCutPointCursor = 0;
		targetFaultCutPoint = -1;
		targetFaultKind = null;
		recordedLabels.clear();
		try {
			scenario.run();
			return activeCutPointCursor;
		} finally {
			recordingCutPoints = false;
		}
	}

	@Override
	public void runWithFaultAt(int cutPointIndex, String faultKind, Runnable scenario) {
		Objects.requireNonNull(scenario, "scenario 不允许为 null");
		recordingCutPoints = false;
		activeCutPointCursor = 0;
		targetFaultCutPoint = cutPointIndex;
		targetFaultKind = faultKind;
		try {
			scenario.run();
		} finally {
			targetFaultCutPoint = -1;
			targetFaultKind = null;
		}
	}

	@Override
	public List<String> lastRecordedCutPointLabels() {
		return List.copyOf(recordedLabels);
	}

	/**
	 * 供演示场景在关键持久化/RPC 切点调用：录制期计数，狙击期在第 k 切点抛出受控注入故障。
	 *
	 * @param label 切点名称
	 * @param sideEffect 副作用写入动作
	 */
	public void executeAtCutPoint(String label, Runnable sideEffect) {
		int idx = ++activeCutPointCursor;
		if (recordingCutPoints) {
			recordedLabels.add(label);
			sideEffect.run();
			return;
		}
		if (idx == targetFaultCutPoint) {
			if ("COMMITTED_BUT_TIMEOUT".equals(targetFaultKind)) {
				sideEffect.run();
			}
			throw new InjectedCutPointFaultException(idx, label, targetFaultKind);
		}
		sideEffect.run();
	}

	// ---- SwarmConfigSpi ----

	@Override
	public AutoCloseable applyMinimalLimits(long seed, Map<String, Integer> overrides) {
		int savedLimit = this.maxDailyBuyLimit;
		int nextLimit = (overrides != null && overrides.containsKey("maxDailyBuyLimit"))
				? overrides.get("maxDailyBuyLimit")
				: Math.max(1, (int) (Math.floorMod(seed, 3L) + 1));
		this.maxDailyBuyLimit = nextLimit;
		return () -> this.maxDailyBuyLimit = savedLimit;
	}

	// ---- 协议分发实现 ----

	private ProtocolDispatchResult dispatchInternal(long entityId, int msgId, Message request) {
		DemoPlayerState s = ensurePlayer(entityId);
		maybeResetDaily(s);

		if (msgId == MSG_BUY) {
			int shopId = (Integer) request.getField(BUY_REQ_DESC.findFieldByName("shop_id"));
			int itemId = (Integer) request.getField(BUY_REQ_DESC.findFieldByName("item_id"));
			int count = (Integer) request.getField(BUY_REQ_DESC.findFieldByName("count"));

			// EXP-03 跨表归属校验：shop_id=1 只允许买 100..199，shop_id=2 允许买 200..299
			if (!faultAllowCrossTableSpoof && (itemId / 100) != shopId) {
				return new ProtocolDispatchResult(msgId, 403, null, List.of());
			}
			if (count <= 0) {
				return new ProtocolDispatchResult(msgId, 400, null, List.of());
			}
			if (!faultAllowConcurrentRace && !faultAllowOverflowPrice && s.dailyBuyCount + count > maxDailyBuyLimit) {
				return new ProtocolDispatchResult(msgId, 409, null, List.of());
			}
			if (faultAllowConcurrentRace) {
				// 刻意模拟 TOCTOU 竞态窗口
				int observed = s.dailyBuyCount;
				if (observed + count > maxDailyBuyLimit) {
					return new ProtocolDispatchResult(msgId, 409, null, List.of());
				}
				Thread.yield();
			}

			long totalCost;
			if (faultAllowOverflowPrice) {
				// 刻意模拟经典 int 乘法溢出变负且漏判 totalCost < 0 导致反加钱漏洞
				totalCost = (long) (count * unitPrice);
				if (s.gold < totalCost) {
					return new ProtocolDispatchResult(msgId, 402, null, List.of());
				}
			} else {
				try {
					totalCost = Math.multiplyExact((long) count, (long) unitPrice);
				} catch (ArithmeticException overflow) {
					return new ProtocolDispatchResult(msgId, 400, null, List.of());
				}
				if (totalCost < 0L || s.gold < totalCost) {
					return new ProtocolDispatchResult(msgId, 402, null, List.of());
				}
			}

			s.gold -= totalCost;
			s.dailyBuyCount += count;
			int freeSpace = s.itemCap - s.itemCount;
			if (count <= freeSpace) {
				s.itemCount += count;
			} else if (faultAllowLossyCapTruncation) {
				s.itemCount = s.itemCap;
			} else {
				s.itemCount = s.itemCap;
				s.mailOverflowCount += (count - freeSpace);
			}
			persistPlayer(entityId, s);

			DynamicMessage resp = DynamicMessage.newBuilder(BUY_RESP_DESC)
					.setField(BUY_RESP_DESC.findFieldByName("gold"), s.gold)
					.setField(BUY_RESP_DESC.findFieldByName("item_count"), s.itemCount)
					.setField(BUY_RESP_DESC.findFieldByName("daily_buy_count"), faultDropPushOnBuy ? 0 : s.dailyBuyCount)
					.setField(BUY_RESP_DESC.findFieldByName("mail_overflow_count"), s.mailOverflowCount)
					.build();
			return new ProtocolDispatchResult(msgId, 0, resp, List.of());
		}

		if (msgId == MSG_BATCH_CLAIM) {
			Descriptors.FieldDescriptor idsField = BATCH_CLAIM_REQ_DESC.findFieldByName("reward_ids");
			int n = request.getRepeatedFieldCount(idsField);
			if (n <= 0) {
				return new ProtocolDispatchResult(msgId, 400, null, List.of());
			}
			List<Integer> ids = new ArrayList<>(n);
			for (int i = 0; i < n; i++) {
				ids.add((Integer) request.getRepeatedField(idsField, i));
			}
			if (!faultAllowDuplicateBatch) {
				Set<Integer> distinct = new LinkedHashSet<>(ids);
				if (distinct.size() != ids.size()) {
					return new ProtocolDispatchResult(msgId, 400, null, List.of());
				}
			}
			for (int id : ids) {
				if (s.claimedBatchIds.contains(id)) {
					return new ProtocolDispatchResult(msgId, 409, null, List.of());
				}
			}
			for (int id : ids) {
				s.claimedBatchIds.add(id);
				s.itemCount += 1;
			}
			persistPlayer(entityId, s);
			return new ProtocolDispatchResult(msgId, 0, null, List.of());
		}

		if (msgId == MSG_STEP_INIT) {
			s.stepInitialized = true;
			persistPlayer(entityId, s);
			return new ProtocolDispatchResult(msgId, 0, null, List.of());
		}

		if (msgId == MSG_STEP_SETTLE) {
			if (!faultAllowOutOfOrderSettle && !s.stepInitialized) {
				return new ProtocolDispatchResult(msgId, 412, null, List.of());
			}
			s.stepInitialized = false;
			s.itemCount += 1;
			persistPlayer(entityId, s);
			return new ProtocolDispatchResult(msgId, 0, null, List.of());
		}

		return new ProtocolDispatchResult(msgId, 404, null, List.of());
	}

	private void maybeResetDaily(DemoPlayerState s) {
		long fiveAmShiftedDay = Math.floorDiv(nowMillis() - 5L * 3600_000L, 24L * 3600_000L);
		if (s.lastResetDay == 0L) {
			s.lastResetDay = fiveAmShiftedDay;
		} else if (fiveAmShiftedDay > s.lastResetDay) {
			s.lastResetDay = fiveAmShiftedDay;
			s.dailyBuyCount = 0;
		}
	}

	private void persistPlayer(long entityId, DemoPlayerState s) {
		DemoPlayerState toSave = s.copy();
		if (faultDropPersistDailyBuy) {
			toSave.dailyBuyCount = 0;
		}
		persistedSnapshots.put(entityId, serializeState(toSave));
	}

	private static byte[] serializeState(DemoPlayerState s) {
		try {
			return MAPPER.writeValueAsBytes(s);
		} catch (Exception e) {
			throw new IllegalStateException("序列化 DemoPlayerState 失败", e);
		}
	}

	private static DemoPlayerState deserializeState(byte[] raw) {
		try {
			return MAPPER.readValue(new String(raw, StandardCharsets.UTF_8), DemoPlayerState.class);
		} catch (Exception e) {
			throw new IllegalStateException("反序列化 DemoPlayerState 失败", e);
		}
	}

	private static DemoClientView toView(DemoPlayerState s) {
		return new DemoClientView(s.gold, s.itemCount, s.dailyBuyCount, s.mailOverflowCount, s.stepInitialized);
	}

	public static DynamicMessage buildBuyReq(int shopId, int itemId, int count) {
		return DynamicMessage.newBuilder(BUY_REQ_DESC)
				.setField(BUY_REQ_DESC.findFieldByName("shop_id"), shopId)
				.setField(BUY_REQ_DESC.findFieldByName("item_id"), itemId)
				.setField(BUY_REQ_DESC.findFieldByName("count"), count)
				.build();
	}

	public static DynamicMessage buildBatchClaimReq(List<Integer> rewardIds) {
		DynamicMessage.Builder b = DynamicMessage.newBuilder(BATCH_CLAIM_REQ_DESC);
		Descriptors.FieldDescriptor field = BATCH_CLAIM_REQ_DESC.findFieldByName("reward_ids");
		for (int id : rewardIds) {
			b.addRepeatedField(field, id);
		}
		return b.build();
	}

	private static Descriptors.FileDescriptor buildDemoProtoFile() {
		try {
			DescriptorProtos.DescriptorProto buyReq = DescriptorProtos.DescriptorProto.newBuilder()
					.setName("DemoBuyReq")
					.addField(intField("shop_id", 1, false))
					.addField(intField("item_id", 2, false))
					.addField(intField("count", 3, false))
					.build();
			DescriptorProtos.DescriptorProto buyResp = DescriptorProtos.DescriptorProto.newBuilder()
					.setName("DemoBuyResp")
					.addField(longField("gold", 1))
					.addField(intField("item_count", 2, false))
					.addField(intField("daily_buy_count", 3, false))
					.addField(longField("mail_overflow_count", 4))
					.build();
			DescriptorProtos.DescriptorProto batchReq = DescriptorProtos.DescriptorProto.newBuilder()
					.setName("DemoBatchClaimReq")
					.addField(intField("reward_ids", 1, true))
					.build();
			DescriptorProtos.FileDescriptorProto fileProto = DescriptorProtos.FileDescriptorProto.newBuilder()
					.setName("demo_shop.proto")
					.setPackage("demo.shop")
					.setSyntax("proto3")
					.addMessageType(buyReq)
					.addMessageType(buyResp)
					.addMessageType(batchReq)
					.build();
			return Descriptors.FileDescriptor.buildFrom(fileProto, new Descriptors.FileDescriptor[0]);
		} catch (Descriptors.DescriptorValidationException e) {
			throw new IllegalStateException("构建 Demo Protobuf 描述符失败", e);
		}
	}

	private static DescriptorProtos.FieldDescriptorProto intField(String name, int number, boolean repeated) {
		return DescriptorProtos.FieldDescriptorProto.newBuilder()
				.setName(name)
				.setNumber(number)
				.setType(DescriptorProtos.FieldDescriptorProto.Type.TYPE_INT32)
				.setLabel(repeated
						? DescriptorProtos.FieldDescriptorProto.Label.LABEL_REPEATED
						: DescriptorProtos.FieldDescriptorProto.Label.LABEL_OPTIONAL)
				.build();
	}

	private static DescriptorProtos.FieldDescriptorProto longField(String name, int number) {
		return DescriptorProtos.FieldDescriptorProto.newBuilder()
				.setName(name)
				.setNumber(number)
				.setType(DescriptorProtos.FieldDescriptorProto.Type.TYPE_INT64)
				.setLabel(DescriptorProtos.FieldDescriptorProto.Label.LABEL_OPTIONAL)
				.build();
	}

	// ---- 供静态守卫与热变异自测使用的极简示例类型 ----

	@Retention(RetentionPolicy.RUNTIME)
	public @interface DemoGuardExempt {
	}

	public interface DemoStandaloneEntity {
	}

	public static class DemoModuleBase {
	}

	public static class DemoHandlerBase {
	}

	public static class AllowedClockHelper {
		public static long now() {
			return System.currentTimeMillis();
		}
	}

	public static class AllowedThreadHelper {
		public static Thread create(Runnable r) {
			return new Thread(r);
		}
	}

	public static class ViolatingBusinessService {
		public long badClock() {
			return System.currentTimeMillis();
		}

		public Thread badThread() {
			return new Thread(() -> {});
		}
	}

	@DemoGuardExempt
	public static class ExemptedBusinessService {
		public long exemptClock() {
			return System.currentTimeMillis();
		}
	}

	public static class DemoResourceLedger {
		private int gold = 500;
		private final AtomicInteger dirtyMarks = new AtomicInteger(0);

		public void deductGold(int cost) {
			this.gold -= cost;
		}

		public void markDirty() {
			dirtyMarks.incrementAndGet();
		}

		public int gold() {
			return gold;
		}

		public int dirtyMarks() {
			return dirtyMarks.get();
		}
	}

	/** 供 InJvmMutationEngine 演示边界/条件/算术/语义调用移除四大算子的极简计算器 */
	public static class DemoQuotaCalculator {
		public boolean tryPurchase(DemoResourceLedger ledger, int used, int limit, int cost) {
			if (used >= limit) {
				return false;
			}
			if (cost == 0) {
				return false;
			}
			int remaining = ledger.gold() - cost;
			if (remaining < 0) {
				return false;
			}
			ledger.deductGold(cost);
			ledger.markDirty();
			return true;
		}
	}
}
