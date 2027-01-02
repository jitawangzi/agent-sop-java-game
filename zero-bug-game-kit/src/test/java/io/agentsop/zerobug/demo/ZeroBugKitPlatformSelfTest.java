package io.agentsop.zerobug.demo;

import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.stream.Stream;

import org.junit.jupiter.api.Assertions;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import io.agentsop.zerobug.arch.ArchViolation;
import io.agentsop.zerobug.arch.ConfigurableBytecodeGuardScanner;
import io.agentsop.zerobug.arch.FrozenBaselineStore;
import io.agentsop.zerobug.arch.GuardRuleId;
import io.agentsop.zerobug.cleanroom.CleanRoomIsolationPolicy;
import io.agentsop.zerobug.cleanroom.CleanRoomIsolationVerifier;
import io.agentsop.zerobug.cleanroom.CleanRoomViolation;
import io.agentsop.zerobug.cleanroom.CleanRoomViolationKind;
import io.agentsop.zerobug.core.QualityInvariantError;
import io.agentsop.zerobug.dst.ActorEvictionCollisionHarness;
import io.agentsop.zerobug.dst.DeterministicEventScheduler;
import io.agentsop.zerobug.dst.ExhaustiveFaultCampaign;
import io.agentsop.zerobug.dst.SnapshotCompatVerifier;
import io.agentsop.zerobug.exploit.ExploitBreachReport;
import io.agentsop.zerobug.exploit.ExploitInvariantPredicate;
import io.agentsop.zerobug.exploit.ExploitLedgerSnapshot;
import io.agentsop.zerobug.exploit.ProtocolExploitFuzzer;
import io.agentsop.zerobug.mutation.InJvmMutationEngine;
import io.agentsop.zerobug.mutation.MutationGateConfig;
import io.agentsop.zerobug.mutation.MutationGateReport;
import io.agentsop.zerobug.mutation.VerificationProbe;
import io.agentsop.zerobug.spi.DomainBytecodeSemantics;
import io.agentsop.zerobug.spi.ProtocolDispatchResult;
import io.agentsop.zerobug.stateful.ActionKind;
import io.agentsop.zerobug.stateful.ActionOutcome;
import io.agentsop.zerobug.stateful.ShadowInvariant;
import io.agentsop.zerobug.stateful.ShadowModel;
import io.agentsop.zerobug.stateful.StatefulAction;
import io.agentsop.zerobug.stateful.StatefulActionFactory;
import io.agentsop.zerobug.stateful.StatefulPropertyAssertionError;
import io.agentsop.zerobug.stateful.StatefulPropertyEngine;
import io.agentsop.zerobug.stateful.StatefulPropertyReport;
import io.agentsop.zerobug.stateful.StatefulRunConfig;
import io.agentsop.zerobug.stateful.SwarmConfigMutator;
import io.agentsop.zerobug.view.ClientViewEquivalenceOracle;
import io.agentsop.zerobug.view.TriStateComparisonReport;

/**
 * {@code zero-bug-game-kit} 跨项目零宿主耦合全平台自测套件。
 * 使用空白 Demo 游戏服验证全部 4 阶段能力与 S1~S8 零缺陷引擎端到端可用。
 */
public class ZeroBugKitPlatformSelfTest {

	@Test
	void testZeroHostCouplingAcrossMainSources() throws Exception {
		Path mainSrc = Path.of("src/main/java");
		Assertions.assertTrue(Files.isDirectory(mainSrc), "src/main/java 必须存在");
		List<String> forbiddenTokens = List.of(
				"io.vertx", "org.springframework", "org.mybatis", "org.redisson");
		int fileCount = 0;
		try (Stream<Path> walk = Files.walk(mainSrc)) {
			List<Path> javaFiles = walk.filter(p -> p.toString().endsWith(".java")).toList();
			fileCount = javaFiles.size();
			for (Path file : javaFiles) {
				String text = Files.readString(file, StandardCharsets.UTF_8);
				for (String forbidden : forbiddenTokens) {
					Assertions.assertFalse(text.contains(forbidden),
							"zero-bug-game-kit src/main 禁止耦合特定宿主框架 " + forbidden + " in " + file);
				}
			}
		}
		Assertions.assertTrue(fileCount >= 30, "核心引擎源码数量应至少 30 个，实际=" + fileCount);
	}

	@Test
	void testConfigurableBytecodeGuardWithJsonSemanticsAndRatchet() throws Exception {
		DomainBytecodeSemantics semantics = loadDemoSemantics();
		ConfigurableBytecodeGuardScanner scanner = new ConfigurableBytecodeGuardScanner(semantics);

		byte[] violatingBytes = readTestClassBytes(BlankDemoGameServer.ViolatingBusinessService.class);
		List<ArchViolation> violations = scanner.scanSingleClass(violatingBytes);
		Assertions.assertTrue(violations.stream().anyMatch(v -> v.ruleId() == GuardRuleId.FORBIDDEN_RAW_CLOCK));
		Assertions.assertTrue(violations.stream().anyMatch(v -> v.ruleId() == GuardRuleId.FORBIDDEN_WILD_THREAD));

		byte[] allowedClockBytes = readTestClassBytes(BlankDemoGameServer.AllowedClockHelper.class);
		Assertions.assertTrue(scanner.scanSingleClass(allowedClockBytes).isEmpty());

		byte[] allowedThreadBytes = readTestClassBytes(BlankDemoGameServer.AllowedThreadHelper.class);
		Assertions.assertTrue(scanner.scanSingleClass(allowedThreadBytes).isEmpty());

		byte[] exemptBytes = readTestClassBytes(BlankDemoGameServer.ExemptedBusinessService.class);
		Assertions.assertTrue(scanner.scanSingleClass(exemptBytes).isEmpty());

		// 棘轮基线：登记已有违规后 0 新增，移除其中一项后新增即被拦截
		Set<String> baselineSet = Set.of(violations.get(0).fingerprint());
		FrozenBaselineStore store = new FrozenBaselineStore(baselineSet);
		List<ArchViolation> fresh = store.findNewViolations(violations);
		Assertions.assertEquals(violations.size() - 1, fresh.size());
	}

	@Test
	void testCleanRoomIsolationVerifierPositiveAndNegative() {
		CleanRoomIsolationVerifier verifier = new CleanRoomIsolationVerifier();
		CleanRoomIsolationPolicy policy = new CleanRoomIsolationPolicy(
				List.of("com.demo.game.impl."),
				List.of("com.demo.game.api."),
				null);

		String cleanSource = """
				package com.demo.test;
				import org.junit.jupiter.api.Assertions;
				import org.junit.jupiter.api.Test;
				import com.demo.game.api.ShopApi;
				class CleanContractTest {
				    @Test
				    void testBuy() {
				        Assertions.assertEquals(1, 1);
				    }
				}
				""";
		Assertions.assertTrue(verifier.verifySource("CleanContractTest.java", cleanSource, policy).isEmpty());

		String dirtySource = """
				package com.demo.test;
				import org.junit.jupiter.api.Test;
				import com.demo.game.impl.SecretShopService;
				import java.lang.reflect.Field;
				class DirtyContractTest {
				    @Test
				    void testFake() {
				        try {
				            Class.forName("com.demo.game.impl.SecretShopService");
				        } catch (Throwable ignored) {
				        }
				    }
				}
				""";
		List<CleanRoomViolation> violations = verifier.verifySource("DirtyContractTest.java", dirtySource, policy);
		Assertions.assertTrue(violations.stream().anyMatch(v -> v.kind() == CleanRoomViolationKind.FORBIDDEN_WHITEBOX_IMPORT));
		Assertions.assertTrue(violations.stream().anyMatch(v -> v.kind() == CleanRoomViolationKind.FORBIDDEN_REFLECTION_OR_BACKDOOR));
		Assertions.assertTrue(violations.stream().anyMatch(v -> v.kind() == CleanRoomViolationKind.EMPTY_OR_SHELL_TEST));
		Assertions.assertTrue(violations.stream().anyMatch(v -> v.kind() == CleanRoomViolationKind.SWALLOWED_ASSERTION_ERROR));
	}

	@Test
	void testInJvmHotMutationEngineWithDemoSemantics() throws Exception {
		DomainBytecodeSemantics semantics = loadDemoSemantics();
		VerificationProbe probe = () -> {
			try {
				BlankDemoGameServer.DemoQuotaCalculator calc = new BlankDemoGameServer.DemoQuotaCalculator();
				BlankDemoGameServer.DemoResourceLedger ledger = new BlankDemoGameServer.DemoResourceLedger();

				Assertions.assertFalse(calc.tryPurchase(ledger, 5, 5, 100), "达到上限应拒绝");
				Assertions.assertFalse(calc.tryPurchase(ledger, 0, 5, 0), "0 成本应拒绝");
				Assertions.assertFalse(calc.tryPurchase(ledger, 0, 5, 600), "余额不足应拒绝");
				Assertions.assertTrue(calc.tryPurchase(ledger, 4, 5, 500), "边界恰好满足应放行");
				Assertions.assertEquals(0, ledger.gold(), "应真实扣减金币");
				Assertions.assertEquals(1, ledger.dirtyMarks(), "应触发持久化脏标记");
				return VerificationProbe.ProbeExecutionResult.passed(6);
			} catch (AssertionError ae) {
				return VerificationProbe.ProbeExecutionResult.failed(6, "demoQuotaProbe", ae);
			}
		};

		MutationGateConfig cfg = MutationGateConfig.builder()
				.targetClasses(List.of(BlankDemoGameServer.DemoQuotaCalculator.class))
				.allowedTargetMethods(Set.of("tryPurchase"))
				.semantics(semantics)
				.minKillRatio(0.80)
				.probe(probe)
				.build();

		MutationGateReport report = InJvmMutationEngine.execute(cfg);
		Assertions.assertTrue(report.totalMutants() >= 5, "应发现 >= 5 个字节码变异点，实际=" + report.totalMutants());
		Assertions.assertTrue(report.meetsThreshold(),
				"热变异杀死率应 >= 80%，实际=" + report.killRatio() + ", outcomes=" + report.outcomes());
		Assertions.assertTrue(report.restoredCleanly(), "目标类原始字节码必须 100% 还原");
	}

	@Test
	void testTriStateClientViewEquivalenceOraclePositiveAndNegative() {
		BlankDemoGameServer server = new BlankDemoGameServer();
		long playerId = 10001L;
		server.ensurePlayer(playerId);

		ClientViewEquivalenceOracle<BlankDemoGameServer.DemoClientView> oracle =
				new ClientViewEquivalenceOracle<>(server, this::foldDemoView);
		oracle.initializeFromRelogin(playerId);

		// 正例：多步购买后 View A == View B == View C
		ProtocolDispatchResult r1 = oracle.dispatchAndVerify(
				BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 2));
		Assertions.assertEquals(0, r1.errorCode());
		TriStateComparisonReport<BlankDemoGameServer.DemoClientView> verified = oracle.verifyTriStateEquivalence();
		Assertions.assertEquals(800L, verified.viewC().gold());
		Assertions.assertEquals(2, verified.viewC().dailyBuyCount());

		// 反例 1：破坏增量响应回传 -> 捕获 VIEW_A_VS_B_MISMATCH
		server.faultDropPushOnBuy = true;
		QualityInvariantError errAB = Assertions.assertThrows(QualityInvariantError.class, () ->
				oracle.dispatchAndVerify(BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1)));
		Assertions.assertEquals(QualityInvariantError.CODE_CLIENT_VIEW_TRI_STATE_MISMATCH, errAB.getInvariantCode());
		Assertions.assertTrue(errAB.getContextSummary().contains(ClientViewEquivalenceOracle.MISMATCH_A_VS_B));
		server.faultDropPushOnBuy = false;

		// 反例 2：破坏持久化落库字段 -> 捕获 VIEW_B_VS_C_MISMATCH
		BlankDemoGameServer server2 = new BlankDemoGameServer();
		server2.ensurePlayer(playerId);
		server2.faultDropPersistDailyBuy = true;
		ClientViewEquivalenceOracle<BlankDemoGameServer.DemoClientView> oracle2 =
				new ClientViewEquivalenceOracle<>(server2, this::foldDemoView);
		oracle2.initializeFromRelogin(playerId);
		QualityInvariantError errBC = Assertions.assertThrows(QualityInvariantError.class, () ->
				oracle2.dispatchAndVerify(BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1)));
		Assertions.assertEquals(QualityInvariantError.CODE_CLIENT_VIEW_TRI_STATE_MISMATCH, errBC.getInvariantCode());
		Assertions.assertTrue(errBC.getContextSummary().contains(ClientViewEquivalenceOracle.MISMATCH_B_VS_C));
	}

	@Test
	void testProtocolExploitFuzzerAllEightVectorsOnDemoServer() {
		long playerId = 20001L;
		BlankDemoGameServer server = new BlankDemoGameServer();
		server.ensurePlayer(playerId);

		ClientViewEquivalenceOracle<BlankDemoGameServer.DemoClientView> oracle =
				new ClientViewEquivalenceOracle<>(server, this::foldDemoView);
		oracle.initializeFromRelogin(playerId);
		ProtocolExploitFuzzer<BlankDemoGameServer.DemoClientView> fuzzer = new ProtocolExploitFuzzer<>(
				server, server, oracle, () -> server.sampleLedger(playerId), true);

		// EXP-01 整数乘法溢出：安全实现 0 攻破
		Assertions.assertTrue(fuzzer.attackIntegerOverflow(
				playerId, BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1),
				"count", 100L, ExploitInvariantPredicate.noFreeGainOrNegativeCost("gold", "item", 100L)).isEmpty());

		// EXP-01 反例：放开 int 溢出 -> 必捕 EXPLOIT_INVARIANT_BREACHED
		BlankDemoGameServer vulnOverflow = new BlankDemoGameServer();
		vulnOverflow.faultAllowOverflowPrice = true;
		vulnOverflow.ensurePlayer(playerId);
		ProtocolExploitFuzzer<BlankDemoGameServer.DemoClientView> vulnFuzzer1 = new ProtocolExploitFuzzer<>(
				vulnOverflow, vulnOverflow, null, () -> vulnOverflow.sampleLedger(playerId), true);
		QualityInvariantError exp01Err = Assertions.assertThrows(QualityInvariantError.class, () ->
				vulnFuzzer1.attackIntegerOverflow(
						playerId, BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1),
						"count", 100L, ExploitInvariantPredicate.noFreeGainOrNegativeCost("gold", "item", 100L)));
		Assertions.assertEquals(QualityInvariantError.CODE_EXPLOIT_INVARIANT_BREACHED, exp01Err.getInvariantCode());

		// EXP-02 批量数组重复键折叠：安全实现 0 攻破
		Assertions.assertTrue(fuzzer.attackDuplicateArrayFolding(
				playerId, BlankDemoGameServer.MSG_BATCH_CLAIM, BlankDemoGameServer.buildBatchClaimReq(List.of(10)),
				"reward_ids", 3, ExploitInvariantPredicate.boundedSuccessAndReward(1, "item", 1L)).isEmpty());

		// EXP-03 跨表父子 ID 越权：安全实现 0 攻破
		Assertions.assertTrue(fuzzer.attackCrossTableIdSpoofing(
				playerId,
				new ProtocolExploitFuzzer.CrossTableSpec(
						"cross-shop", BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1),
						"shop_id", 1L, "item_id", 205L),
				null).isEmpty());

		// EXP-04 状态机跳步乱序：安全实现 0 攻破
		List<ProtocolExploitFuzzer.ProtocolStep> steps = List.of(
				new ProtocolExploitFuzzer.ProtocolStep("Init", BlankDemoGameServer.MSG_STEP_INIT, BlankDemoGameServer.buildBuyReq(1, 101, 1)),
				new ProtocolExploitFuzzer.ProtocolStep("Settle", BlankDemoGameServer.MSG_STEP_SETTLE, BlankDemoGameServer.buildBuyReq(1, 101, 1)));
		Assertions.assertTrue(fuzzer.attackStateMachineOutOfOrder(
				playerId, steps, () -> server.ensurePlayer(playerId).stepInitialized = false,
				4, ExploitInvariantPredicate.boundedSuccessAndReward(1, "item", 1L)).isEmpty());

		// EXP-05 同帧虚拟线程并发洪泛：安全实现 0 攻破（上限 5，并发 20，最多成功 5 次）
		BlankDemoGameServer concSafe = new BlankDemoGameServer();
		concSafe.ensurePlayer(playerId).gold = 100_000L;
		ProtocolExploitFuzzer<BlankDemoGameServer.DemoClientView> concFuzzer = new ProtocolExploitFuzzer<>(
				concSafe, concSafe, null, () -> concSafe.sampleLedger(playerId), true);
		Assertions.assertTrue(concFuzzer.attackSameFrameConcurrentFlood(
				playerId, BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1),
				20, 1_780_000_000_000L, ExploitInvariantPredicate.boundedSuccessAndReward(5, "item", 5L)).isEmpty());

		// EXP-06 跨周期毫秒级卡点狙击（23:59:59.999 / 00:00:00.000 / 04:59:59.999 / 05:00:00.000）
		BlankDemoGameServer cycleServer = new BlankDemoGameServer();
		cycleServer.ensurePlayer(playerId).gold = 100_000L;
		ProtocolExploitFuzzer<BlankDemoGameServer.DemoClientView> cycleFuzzer = new ProtocolExploitFuzzer<>(
				cycleServer, cycleServer, null, () -> cycleServer.sampleLedger(playerId), true);
		Assertions.assertTrue(cycleFuzzer.attackCycleBoundarySnipe(
				playerId,
				new ProtocolExploitFuzzer.CycleBoundarySpec(
						"daily-5am-reset", BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1),
						1_780_012_800_000L, 0L, null),
				ExploitInvariantPredicate.noFreeGainOrNegativeCost("gold", "item", 100L)).isEmpty());

		// EXP-07 满容量上限截断损益对称：安全实现溢出转邮件 0 攻破；吞资产漏洞实现必捕
		BlankDemoGameServer capSafe = new BlankDemoGameServer();
		capSafe.ensurePlayer(playerId).itemCount = 99;
		ProtocolExploitFuzzer<BlankDemoGameServer.DemoClientView> capFuzzer = new ProtocolExploitFuzzer<>(
				capSafe, capSafe, null, () -> capSafe.sampleLedger(playerId), true);
		Assertions.assertTrue(capFuzzer.attackCapTruncationAsymmetry(
				playerId,
				new ProtocolExploitFuzzer.CapTruncationSpec(
						"cap-99-buy-3", BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 3),
						"gold", 300L, "item", 3L),
				null).isEmpty());

		BlankDemoGameServer capVuln = new BlankDemoGameServer();
		capVuln.faultAllowLossyCapTruncation = true;
		capVuln.ensurePlayer(playerId).itemCount = 99;
		ProtocolExploitFuzzer<BlankDemoGameServer.DemoClientView> capVulnFuzzer = new ProtocolExploitFuzzer<>(
				capVuln, capVuln, null, () -> capVuln.sampleLedger(playerId), false);
		List<ExploitBreachReport> capBreaches = capVulnFuzzer.attackCapTruncationAsymmetry(
				playerId,
				new ProtocolExploitFuzzer.CapTruncationSpec(
						"cap-99-buy-3", BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 3),
						"gold", 300L, "item", 3L),
				null);
		Assertions.assertEquals(1, capBreaches.size());

		// EXP-08 写后强制冷重载三态视图对账
		BlankDemoGameServer exp08Server = new BlankDemoGameServer();
		exp08Server.ensurePlayer(playerId);
		ClientViewEquivalenceOracle<BlankDemoGameServer.DemoClientView> exp08Oracle =
				new ClientViewEquivalenceOracle<>(exp08Server, this::foldDemoView);
		exp08Oracle.initializeFromRelogin(playerId);
		ProtocolExploitFuzzer<BlankDemoGameServer.DemoClientView> exp08Fuzzer = new ProtocolExploitFuzzer<>(
				exp08Server, exp08Server, exp08Oracle, () -> exp08Server.sampleLedger(playerId), true);
		Assertions.assertTrue(exp08Fuzzer.attackPostWriteColdReloadReconcile(
				playerId, "buy-reconcile", BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1)).isEmpty());
	}

	@Test
	void testStatefulPbtSwarmAndShrinkOnDemoServer() {
		BlankDemoGameServer swarmHost = new BlankDemoGameServer();
		int originalLimit = swarmHost.getMaxDailyBuyLimit();
		SwarmConfigMutator mutator = new SwarmConfigMutator(swarmHost);

		mutator.runWithMinimalLimits(2026L, Map.of("maxDailyBuyLimit", 2), () -> {
			Assertions.assertEquals(2, swarmHost.getMaxDailyBuyLimit());

			StatefulActionFactory.ActionRegistry<DemoPbtSut, DemoShadowModel> registry =
					new StatefulActionFactory.ActionRegistry<>();
			registry.register("BuyItem", 3.0, (rng, model) -> new DemoBuyAction(rng.nextIntInclusive(1, 2)));
			registry.register("NextDay", 1.0, (rng, model) -> new DemoNextDayAction());

			StatefulPropertyEngine<DemoPbtSut, DemoShadowModel> engine = new StatefulPropertyEngine<>(
					StatefulRunConfig.builder()
							.tries(12)
							.stepRange(8, 16)
							.masterSeed(998877L)
							.honorSystemPropertyOverrides(false)
							.build(),
					new DemoTrialHarness(false, 2),
					registry,
					List.of(ShadowInvariant.of("INV-GOLD", "金币非负", (sut, m) -> {
						if (sut.server.ensurePlayer(1L).gold < 0L) {
							throw new AssertionError("negative gold");
						}
					})));

			StatefulPropertyReport report = engine.run();
			Assertions.assertEquals(12, report.getTriesExecuted());
			Assertions.assertTrue(report.getTotalStepsExecuted() >= 96);
		});
		Assertions.assertEquals(originalLimit, swarmHost.getMaxDailyBuyLimit(), "Swarm 退出后必须还原原配置上限");

		// 反例坍缩测试：注入持久化丢字段 Bug，验证自动坍缩到 <= 2 步最短必现反例
		StatefulActionFactory.ActionRegistry<DemoPbtSut, DemoShadowModel> buggyReg =
				new StatefulActionFactory.ActionRegistry<>();
		buggyReg.register("BuyItem", 3.0, (rng, model) -> new DemoBuyAction(1));
		buggyReg.register("NextDay", 1.0, (rng, model) -> new DemoNextDayAction());
		StatefulPropertyEngine<DemoPbtSut, DemoShadowModel> buggyEngine = new StatefulPropertyEngine<>(
				StatefulRunConfig.builder()
						.tries(5)
						.stepRange(10, 15)
						.masterSeed(12345L)
						.honorSystemPropertyOverrides(false)
						.build(),
				new DemoTrialHarness(true, 5),
				buggyReg,
				List.of());
		StatefulPropertyAssertionError shrunkErr = Assertions.assertThrows(
				StatefulPropertyAssertionError.class, buggyEngine::run);
		Assertions.assertTrue(shrunkErr.getReport().getShrunkStepCount() <= 2,
				"坍缩步数应压缩至 <= 2，实际=" + shrunkErr.getReport().getShrunkStepCount());
	}

	@Test
	void testExhaustiveFaultCampaignActorEvictionAndSnapshotCompat(@TempDir Path tempDir) throws Exception {
		// 1. SQLite 式第 k 切点穷举故障循环（3 个切点：LOCK -> DEDUCT -> GRANT）
		BlankDemoGameServer faultServer = new BlankDemoGameServer();
		ExhaustiveFaultCampaign campaign = new ExhaustiveFaultCampaign(faultServer);
		long[] senderGold = new long[1];
		long[] receiverGold = new long[1];
		Set<String> appliedTx = new java.util.LinkedHashSet<>();

		Runnable idempotentTransfer = () -> {
			String txId = "TX-1001";
			faultServer.executeAtCutPoint("ACQUIRE_LOCK", () -> {});
			faultServer.executeAtCutPoint("DEBIT_SENDER", () -> {
				if (appliedTx.add(txId + ":DEBIT")) {
					senderGold[0] -= 100L;
				}
			});
			faultServer.executeAtCutPoint("CREDIT_RECEIVER", () -> {
				if (appliedTx.add(txId + ":CREDIT")) {
					receiverGold[0] += 100L;
				}
			});
		};

		for (String kind : List.of("TIMEOUT", "COMMITTED_BUT_TIMEOUT", "POWER_LOSS")) {
			ExhaustiveFaultCampaign.CampaignSummary summary = campaign.runExhaustive(
					777L, 1L, kind,
					pass -> {
						senderGold[0] = 500L;
						receiverGold[0] = 500L;
						appliedTx.clear();
					},
					idempotentTransfer,
					idempotentTransfer,
					() -> {
						Assertions.assertEquals(1000L, senderGold[0] + receiverGold[0], "跨服转账总账守恒");
						Assertions.assertEquals(400L, senderGold[0]);
						Assertions.assertEquals(600L, receiverGold[0]);
					});
			Assertions.assertEquals(3, summary.totalCutPoints());
			Assertions.assertEquals(3, summary.executedPasses());
		}

		// 非幂等转账在 COMMITTED_BUT_TIMEOUT 必触发 EXHAUSTIVE_FAULT_RECONCILIATION_FAILED
		AtomicInteger nonIdempotentRuns = new AtomicInteger();
		Runnable nonIdempotentTransfer = () -> {
			faultServer.executeAtCutPoint("DEBIT_NON_IDEM", () -> senderGold[0] -= 100L);
			faultServer.executeAtCutPoint("CREDIT_NON_IDEM", () -> {
				receiverGold[0] += 100L;
				nonIdempotentRuns.incrementAndGet();
			});
		};
		QualityInvariantError faultErr = Assertions.assertThrows(QualityInvariantError.class, () ->
				campaign.runExhaustive(
						777L, 1L, "COMMITTED_BUT_TIMEOUT",
						pass -> {
							senderGold[0] = 500L;
							receiverGold[0] = 500L;
						},
						nonIdempotentTransfer,
						nonIdempotentTransfer,
						() -> Assertions.assertEquals(400L, senderGold[0])));
		Assertions.assertEquals(ExhaustiveFaultCampaign.CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
				faultErr.getInvariantCode());

		// 2. 虚拟 Actor 离线驱逐与在途异步回调对撞
		ActorEvictionCollisionHarness evictionHarness = new ActorEvictionCollisionHarness();
		DeterministicEventScheduler sched1 = new DeterministicEventScheduler(101L, 1_780_000_000_000L);
		ActorEvictionCollisionHarness.EvictionCollisionResult safeCross =
				evictionHarness.runEvictionInFlightCollision(sched1, 3001L, 500L, 200L, 100L, true);
		Assertions.assertEquals(600L, safeCross.actualPersistedGold());
		Assertions.assertFalse(safeCross.staleCallbackApplied());

		DeterministicEventScheduler sched2 = new DeterministicEventScheduler(102L, 1_780_000_000_000L);
		QualityInvariantError evictionErr = Assertions.assertThrows(QualityInvariantError.class, () ->
				evictionHarness.runEvictionInFlightCollision(sched2, 3001L, 500L, 200L, 100L, false));
		Assertions.assertEquals(ActorEvictionCollisionHarness.CODE_ACTOR_EVICTION_INFLIGHT_CORRUPTION,
				evictionErr.getInvariantCode());

		DeterministicEventScheduler sched3 = new DeterministicEventScheduler(103L, 1_780_000_000_000L);
		ActorEvictionCollisionHarness.EvictionCollisionResult safeOffline =
				evictionHarness.runPureOfflineEvictionInFlightCollision(sched3, 3002L, 500L, 200L, true);
		Assertions.assertEquals(500L, safeOffline.actualPersistedGold());

		// 3. 历史存档快照语料库兼容性校验
		BlankDemoGameServer snapServer = new BlankDemoGameServer();
		snapServer.ensurePlayer(4001L);
		byte[] validSnapshot = snapServer.encodeSnapshot(4001L);
		Files.write(tempDir.resolve("v1_demo.json"), validSnapshot);
		SnapshotCompatVerifier compatVerifier = new SnapshotCompatVerifier(snapServer);
		SnapshotCompatVerifier.CorpusVerificationReport compatReport =
				compatVerifier.verifyCorpusDirectory(4001L, tempDir, ".json");
		Assertions.assertEquals(1, compatReport.totalSamples());

		Files.writeString(tempDir.resolve("v2_corrupted.json"), "{broken-json", StandardCharsets.UTF_8);
		QualityInvariantError compatErr = Assertions.assertThrows(QualityInvariantError.class, () ->
				compatVerifier.verifyCorpusDirectory(4001L, tempDir, ".json"));
		Assertions.assertEquals(SnapshotCompatVerifier.CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN,
				compatErr.getInvariantCode());
	}

	private BlankDemoGameServer.DemoClientView foldDemoView(
			BlankDemoGameServer.DemoClientView cur,
			int msgId,
			com.google.protobuf.Message req,
			ProtocolDispatchResult res) {
		if (res.errorCode() != 0 || res.response() == null) {
			return cur;
		}
		if (msgId == BlankDemoGameServer.MSG_BUY) {
			long gold = (Long) res.response().getField(BlankDemoGameServer.BUY_RESP_DESC.findFieldByName("gold"));
			int items = (Integer) res.response().getField(BlankDemoGameServer.BUY_RESP_DESC.findFieldByName("item_count"));
			int daily = (Integer) res.response().getField(BlankDemoGameServer.BUY_RESP_DESC.findFieldByName("daily_buy_count"));
			long mail = (Long) res.response().getField(BlankDemoGameServer.BUY_RESP_DESC.findFieldByName("mail_overflow_count"));
			return new BlankDemoGameServer.DemoClientView(gold, items, daily, mail, cur.stepInitialized());
		}
		return cur;
	}

	private static DomainBytecodeSemantics loadDemoSemantics() throws Exception {
		try (InputStream is = ZeroBugKitPlatformSelfTest.class.getResourceAsStream("/demo-host-semantics.json")) {
			Assertions.assertNotNull(is, "demo-host-semantics.json 必须位于测试类路径");
			return DomainBytecodeSemantics.loadFromStream(is);
		}
	}

	private static byte[] readTestClassBytes(Class<?> clazz) throws Exception {
		String res = "/" + clazz.getName().replace('.', '/') + ".class";
		try (InputStream is = clazz.getResourceAsStream(res)) {
			Assertions.assertNotNull(is, "找不到类字节码资源: " + res);
			return is.readAllBytes();
		}
	}

	// ---- Stateful PBT 示例上下文与影子模型 ----

	private static final class DemoPbtSut implements AutoCloseable {
		final BlankDemoGameServer server;
		final AutoCloseable swarmRestore;

		DemoPbtSut(boolean injectPersistBug, int dailyLimit) {
			this.server = new BlankDemoGameServer();
			this.server.faultDropPersistDailyBuy = injectPersistBug;
			this.swarmRestore = this.server.applyMinimalLimits(1L, Map.of("maxDailyBuyLimit", dailyLimit));
			this.server.ensurePlayer(1L).gold = 10_000L;
		}

		@Override
		public void close() throws Exception {
			swarmRestore.close();
		}
	}

	private static final class DemoShadowModel implements ShadowModel {
		long gold = 10_000L;
		int itemCount = 0;
		int dailyBuyCount = 0;
		final int dailyLimit;

		DemoShadowModel(int dailyLimit) {
			this.dailyLimit = dailyLimit;
		}

		@Override
		public Map<String, Object> snapshotState() {
			Map<String, Object> map = new LinkedHashMap<>();
			map.put("gold", gold);
			map.put("itemCount", itemCount);
			map.put("dailyBuyCount", dailyBuyCount);
			return map;
		}
	}

	private static final class DemoTrialHarness implements StatefulPropertyEngine.TrialHarness<DemoPbtSut, DemoShadowModel> {
		private final boolean injectPersistBug;
		private final int dailyLimit;

		DemoTrialHarness(boolean injectPersistBug, int dailyLimit) {
			this.injectPersistBug = injectPersistBug;
			this.dailyLimit = dailyLimit;
		}

		@Override
		public DemoPbtSut createSut(long trialSeed, StatefulRunConfig config) {
			return new DemoPbtSut(injectPersistBug, dailyLimit);
		}

		@Override
		public DemoShadowModel createInitialModel(DemoPbtSut sut) {
			return new DemoShadowModel(dailyLimit);
		}

		@Override
		public Map<String, Object> extractSutState(DemoPbtSut sut) {
			BlankDemoGameServer.DemoPlayerState s = sut.server.ensurePlayer(1L);
			Map<String, Object> map = new LinkedHashMap<>();
			map.put("gold", s.gold);
			map.put("itemCount", s.itemCount);
			map.put("dailyBuyCount", s.dailyBuyCount);
			return map;
		}

		@Override
		public void performFinalColdReload(DemoPbtSut sut, DemoShadowModel model) {
			sut.server.coldReloadAndCaptureFullView(1L);
		}
	}

	private record DemoBuyAction(int count) implements StatefulAction<DemoPbtSut, DemoShadowModel> {
		@Override
		public String name() {
			return "BuyItem";
		}

		@Override
		public ActionKind kind() {
			return ActionKind.BUSINESS;
		}

		@Override
		public String describe() {
			return "buy(count=" + count + ")";
		}

		@Override
		public ActionOutcome applyToSut(DemoPbtSut sut) {
			ProtocolDispatchResult r = sut.server.sendProtocol(
					1L, BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, count));
			return ActionOutcome.ofErrorCode(r.errorCode(), "buy(" + count + ")=>err=" + r.errorCode());
		}

		@Override
		public void applyToModelAndVerifyOutcome(DemoShadowModel model, ActionOutcome sutOutcome) {
			boolean allowed = model.dailyBuyCount + count <= model.dailyLimit && model.gold >= count * 100L;
			if (allowed) {
				if (!sutOutcome.isSuccess()) {
					throw new AssertionError("预期成功但返回 err=" + sutOutcome.getErrorCode());
				}
				model.gold -= count * 100L;
				model.itemCount += count;
				model.dailyBuyCount += count;
			} else if (sutOutcome.isSuccess()) {
				throw new AssertionError("预期超限拒绝但放行");
			}
		}

		@Override
		public List<StatefulAction<DemoPbtSut, DemoShadowModel>> shrinkCandidates() {
			return count > 1 ? List.of(new DemoBuyAction(1)) : List.of();
		}
	}

	private record DemoNextDayAction() implements StatefulAction<DemoPbtSut, DemoShadowModel> {
		@Override
		public String name() {
			return "NextDay";
		}

		@Override
		public ActionKind kind() {
			return ActionKind.EVIL_ADVANCE_DAY5;
		}

		@Override
		public String describe() {
			return "advanceDay(+24h)";
		}

		@Override
		public ActionOutcome applyToSut(DemoPbtSut sut) {
			sut.server.advanceMillis(24L * 3600_000L);
			// 触发一次探查以刷新跨日状态
			sut.server.sendProtocol(1L, BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 0));
			return ActionOutcome.ok("nextDay");
		}

		@Override
		public void applyToModelAndVerifyOutcome(DemoShadowModel model, ActionOutcome sutOutcome) {
			model.dailyBuyCount = 0;
		}
	}

	@Test
	void testRound3StatefulMasterSeedDoesNotClampTriesAndExploitFuzzerFixes() {
		// 1. D5-CRIT-01: stateful.pbt.masterSeed sets masterSeed without clamping tries to 1
		String prevMaster = System.getProperty(StatefulRunConfig.PROP_MASTER_SEED);
		String prevSeed = System.getProperty(StatefulRunConfig.PROP_SEED);
		String prevTries = System.getProperty(StatefulRunConfig.PROP_TRIES);
		try {
			System.clearProperty(StatefulRunConfig.PROP_SEED);
			System.setProperty(StatefulRunConfig.PROP_MASTER_SEED, "7777");
			System.setProperty(StatefulRunConfig.PROP_TRIES, "25");
			StatefulRunConfig cfg = StatefulRunConfig.builder().tries(5).masterSeed(1L).build();
			Assertions.assertEquals(7777L, cfg.getMasterSeed());
			Assertions.assertNull(cfg.getExplicitTrialSeed());
			Assertions.assertEquals(25, cfg.getTries());

			System.setProperty(StatefulRunConfig.PROP_SEED, "9999");
			StatefulRunConfig exactCfg = StatefulRunConfig.builder().tries(25).build();
			Assertions.assertEquals(9999L, exactCfg.getExplicitTrialSeed());
			Assertions.assertEquals(1, exactCfg.getTries());
		} finally {
			restoreProp(StatefulRunConfig.PROP_MASTER_SEED, prevMaster);
			restoreProp(StatefulRunConfig.PROP_SEED, prevSeed);
			restoreProp(StatefulRunConfig.PROP_TRIES, prevTries);
		}

		// 2. D3-HIGH-01: power-of-2 positive-wrap (+64) must breach noFreeGainOrNegativeCost & noFreeGainOrUnderpricedPurchase
		ExploitLedgerSnapshot before = new ExploitLedgerSnapshot(Map.of("gold", 10_000L, "gem", 0L), Map.of(), 0L);
		ExploitLedgerSnapshot afterWrap = new ExploitLedgerSnapshot(Map.of("gold", 9_936L, "gem", 671_088_650L), Map.of(), 0L);
		ExploitInvariantPredicate.ExploitObservation wrapObs = new ExploitInvariantPredicate.ExploitObservation(
				io.agentsop.zerobug.exploit.ExploitVector.EXP_01,
				List.of(new ProtocolDispatchResult(BlankDemoGameServer.MSG_BUY, 0, null, List.of())),
				before,
				afterWrap,
				afterWrap.deltaFrom(before),
				67_108_865L);
		Assertions.assertTrue(
				ExploitInvariantPredicate.noFreeGainOrNegativeCost("gold", "gem", 64L).evaluate(wrapObs).isPresent(),
				"32-bit power-of-2 positive wrap paying 64 for 67,108,865 units must breach noFreeGainOrNegativeCost");
		Assertions.assertTrue(
				ExploitInvariantPredicate.noFreeGainOrUnderpricedPurchase("gold", "gem", 64L, 10L).evaluate(wrapObs).isPresent(),
				"32-bit power-of-2 positive wrap must breach noFreeGainOrUnderpricedPurchase");

		// 3. D3-MEDIUM-01: mailOverflowDelta must be caught by noPositiveGainWhenAllRejected & boundedSuccessAndReward
		ExploitLedgerSnapshot afterMailOnly = new ExploitLedgerSnapshot(Map.of("gold", 10_000L, "gem", 0L), Map.of(), 5L);
		ExploitInvariantPredicate.ExploitObservation rejectedMailObs = new ExploitInvariantPredicate.ExploitObservation(
				io.agentsop.zerobug.exploit.ExploitVector.EXP_02,
				List.of(new ProtocolDispatchResult(BlankDemoGameServer.MSG_BUY, 1001, null, List.of())),
				before,
				afterMailOnly,
				afterMailOnly.deltaFrom(before));
		Assertions.assertTrue(
				ExploitInvariantPredicate.noPositiveGainWhenAllRejected().evaluate(rejectedMailObs).isPresent(),
				"Rejected request with positive mailOverflowDelta must fail noPositiveGainWhenAllRejected");

		ExploitLedgerSnapshot afterCapMail = new ExploitLedgerSnapshot(Map.of("gold", 9_900L, "gem", 10L), Map.of(), 20L);
		ExploitInvariantPredicate.ExploitObservation capMailObs = new ExploitInvariantPredicate.ExploitObservation(
				io.agentsop.zerobug.exploit.ExploitVector.EXP_02,
				List.of(new ProtocolDispatchResult(BlankDemoGameServer.MSG_BUY, 0, null, List.of())),
				before,
				afterCapMail,
				afterCapMail.deltaFrom(before));
		Assertions.assertTrue(
				ExploitInvariantPredicate.boundedSuccessAndReward(1, "gem", 10L).evaluate(capMailObs).isPresent(),
				"balanceDelta(10)+mailOverflow(20)=30 > 10 must breach boundedSuccessAndReward");

		// 4. D3-MEDIUM-06: EXP-08 no-oracle structural diff handles record containing arrays without false-positive
		record ArrayView(int[] counts) {
		}
		io.agentsop.zerobug.spi.ProtocolAndViewSpi<ArrayView> arraySpi = new io.agentsop.zerobug.spi.ProtocolAndViewSpi<>() {
			@Override
			public ProtocolDispatchResult sendProtocol(long entityId, int msgId, com.google.protobuf.Message request) {
				return new ProtocolDispatchResult(msgId, 0, null, List.of());
			}

			@Override
			public List<ProtocolDispatchResult> sendProtocolConcurrent(long entityId, int msgId, com.google.protobuf.Message request, int concurrency) {
				return List.of();
			}

			@Override
			public ArrayView captureReloginFullView(long entityId) {
				return new ArrayView(new int[] { 1, 2, 3 });
			}

			@Override
			public ArrayView coldReloadAndCaptureFullView(long entityId) {
				return new ArrayView(new int[] { 1, 2, 3 });
			}

			@Override
			public void assertEntityInvariants(long entityId) {
			}
		};
		ProtocolExploitFuzzer<ArrayView> arrayFuzzer = new ProtocolExploitFuzzer<>(
				arraySpi,
				new BlankDemoGameServer(),
				null,
				() -> before,
				true);
		Assertions.assertTrue(
				arrayFuzzer.attackPostWriteColdReloadReconcile(1L, "arrayView", BlankDemoGameServer.MSG_BUY, BlankDemoGameServer.buildBuyReq(1, 101, 1)).isEmpty(),
				"Structurally equal array records must not produce false-positive EXP-08 mismatch");
	}

	@Test
	void testCrossEntityConcurrentFloodSpiDefaultAndOverride() {
		ExploitLedgerSnapshot empty = new ExploitLedgerSnapshot(Map.of(), Map.of(), 0L);
		io.agentsop.zerobug.spi.ProtocolAndViewSpi<String> defaultSpi = new io.agentsop.zerobug.spi.ProtocolAndViewSpi<>() {
			@Override
			public ProtocolDispatchResult sendProtocol(long entityId, int msgId, com.google.protobuf.Message request) {
				return new ProtocolDispatchResult(msgId, 0, null, List.of());
			}

			@Override
			public List<ProtocolDispatchResult> sendProtocolConcurrent(long entityId, int msgId, com.google.protobuf.Message request, int concurrency) {
				return List.of();
			}

			@Override
			public String captureReloginFullView(long entityId) {
				return "";
			}

			@Override
			public String coldReloadAndCaptureFullView(long entityId) {
				return "";
			}

			@Override
			public void assertEntityInvariants(long entityId) {
			}
		};
		Assertions.assertFalse(defaultSpi.supportsCrossEntityConcurrentDispatch());
		ProtocolExploitFuzzer<String> defaultFuzzer = new ProtocolExploitFuzzer<>(
				defaultSpi, new BlankDemoGameServer(), null, () -> empty, false);
		Assertions.assertThrows(UnsupportedOperationException.class, () ->
				defaultFuzzer.attackCrossEntityConcurrentFlood(
						List.of(101L, 102L),
						BlankDemoGameServer.MSG_BUY,
						BlankDemoGameServer.buildBuyReq(1, 101, 1),
						1_700_000_000_000L,
						ExploitInvariantPredicate.boundedSuccessAndReward(1, "gold", 0L)));

		java.util.Set<Long> invariantChecked = new java.util.LinkedHashSet<>();
		io.agentsop.zerobug.spi.ProtocolAndViewSpi<String> crossSpi = new io.agentsop.zerobug.spi.ProtocolAndViewSpi<>() {
			@Override
			public ProtocolDispatchResult sendProtocol(long entityId, int msgId, com.google.protobuf.Message request) {
				return new ProtocolDispatchResult(msgId, 0, null, List.of());
			}

			@Override
			public List<ProtocolDispatchResult> sendProtocolConcurrent(long entityId, int msgId, com.google.protobuf.Message request, int concurrency) {
				return List.of();
			}

			@Override
			public boolean supportsCrossEntityConcurrentDispatch() {
				return true;
			}

			@Override
			public List<ProtocolDispatchResult> sendProtocolConcurrentAcrossEntities(List<Long> entityIds, int msgId, com.google.protobuf.Message request) {
				return List.of(
						new ProtocolDispatchResult(msgId, 0, null, List.of()),
						new ProtocolDispatchResult(msgId, 0, null, List.of()));
			}

			@Override
			public String captureReloginFullView(long entityId) {
				return "";
			}

			@Override
			public String coldReloadAndCaptureFullView(long entityId) {
				return "";
			}

			@Override
			public void assertEntityInvariants(long entityId) {
				invariantChecked.add(entityId);
			}
		};
		Assertions.assertTrue(crossSpi.supportsCrossEntityConcurrentDispatch());
		ProtocolExploitFuzzer<String> crossFuzzer = new ProtocolExploitFuzzer<>(
				crossSpi, new BlankDemoGameServer(), null, () -> empty, false);
		List<ExploitBreachReport> breaches = crossFuzzer.attackCrossEntityConcurrentFlood(
				List.of(101L, 102L),
				BlankDemoGameServer.MSG_BUY,
				BlankDemoGameServer.buildBuyReq(1, 101, 1),
				1_700_000_000_000L,
				ExploitInvariantPredicate.boundedSuccessAndReward(1, "gold", 0L));
		Assertions.assertEquals(1, breaches.size(), "Cross-entity double success over maxSuccess=1 must be caught as EXP-05 breach");
		Assertions.assertEquals(java.util.Set.of(101L, 102L), invariantChecked, "All distinct entities must have invariants verified");
	}

	@Test
	void testRound4FixesExhaustiveRecoveryVmeSnapshotModeShrinkerAndTruncation(@org.junit.jupiter.api.io.TempDir java.nio.file.Path tmp) throws Exception {
		// 1. D3-HIGH-02 / D4-HIGH-02: ExhaustiveFaultCampaign rethrows VirtualMachineError & QualityInvariantError from recoveryAndRetry verbatim
		io.agentsop.zerobug.spi.PersistenceAndFaultSpi faultSpi = new io.agentsop.zerobug.spi.PersistenceAndFaultSpi() {
			@Override public byte[] encodeSnapshot(long entityId) { return new byte[] { 1 }; }
			@Override public void decodeAndVerifySnapshot(long entityId, byte[] rawBytes) {}
			@Override public int recordFaultCutPoints(Runnable scenario) { return 1; }
			@Override public void runWithFaultAt(int cutPointIndex, String faultKind, Runnable scenario) {
				throw new io.agentsop.zerobug.spi.InjectedCutPointFaultException(cutPointIndex, "CUT_" + cutPointIndex, faultKind);
			}
		};
		io.agentsop.zerobug.dst.ExhaustiveFaultCampaign campaign = new io.agentsop.zerobug.dst.ExhaustiveFaultCampaign(faultSpi);
		Assertions.assertThrows(StackOverflowError.class, () ->
				campaign.runExhaustive(1L, 1L, "CRASH", pass -> {}, () -> {}, () -> { throw new StackOverflowError("synthetic-vme"); }, () -> {}));
		io.agentsop.zerobug.core.QualityInvariantError innerInv = Assertions.assertThrows(io.agentsop.zerobug.core.QualityInvariantError.class, () ->
				campaign.runExhaustive(1L, 1L, "CRASH", pass -> {}, () -> {}, () -> {
					throw new io.agentsop.zerobug.core.QualityInvariantError("CUSTOM_REC_INV", 1L, "rec");
				}, () -> {}));
		Assertions.assertEquals("CUSTOM_REC_INV", innerInv.getInvariantCode());

		// 2. D3-HIGH-02: SnapshotCompatVerifier rethrows HOST_GUARD_MODE_FORBIDDEN without wrapping as SNAPSHOT_BACKWARD_COMPAT_BROKEN
		java.nio.file.Files.write(tmp.resolve("sample.bin"), new byte[] { 1, 2, 3 });
		io.agentsop.zerobug.spi.PersistenceAndFaultSpi forbiddenSpi = new io.agentsop.zerobug.spi.PersistenceAndFaultSpi() {
			@Override public byte[] encodeSnapshot(long entityId) { return new byte[0]; }
			@Override public void decodeAndVerifySnapshot(long entityId, byte[] rawBytes) {
				throw new IllegalStateException("HOST_GUARD_MODE_FORBIDDEN: prod");
			}
			@Override public int recordFaultCutPoints(Runnable scenario) { return 0; }
			@Override public void runWithFaultAt(int cutPointIndex, String faultKind, Runnable scenario) {}
		};
		IllegalStateException modeErr = Assertions.assertThrows(IllegalStateException.class, () ->
				new io.agentsop.zerobug.dst.SnapshotCompatVerifier(forbiddenSpi).verifyCorpusDirectory(1L, tmp, ".bin"));
		Assertions.assertTrue(modeErr.getMessage().contains("HOST_GUARD_MODE_FORBIDDEN"));

		// 3. D3-LOW-03: noLossyCapTruncation scales expectedGrant by obs.successCount()
		ExploitInvariantPredicate pred = ExploitInvariantPredicate.noLossyCapTruncation("gold", 10L, "item", 5L);
		ExploitLedgerSnapshot before = new ExploitLedgerSnapshot(Map.of("gold", 100L, "item", 0L), Map.of(), 0L);
		ExploitLedgerSnapshot after = new ExploitLedgerSnapshot(Map.of("gold", 80L, "item", 5L), Map.of(), 0L);
		ExploitInvariantPredicate.ExploitObservation twoSuccessOneTruncated = new ExploitInvariantPredicate.ExploitObservation(
				io.agentsop.zerobug.exploit.ExploitVector.EXP_05,
				List.of(new ProtocolDispatchResult(1, 0, null, List.of()), new ProtocolDispatchResult(1, 0, null, List.of())),
				before,
				after,
				after.deltaFrom(before));
		Assertions.assertTrue(pred.evaluate(twoSuccessOneTruncated).isPresent(),
				"2 successful calls delivering only 1x expectedGrant (5 < 10) must be flagged as lossy truncation");
	}

	private static void restoreProp(String key, String value) {
		if (value == null) {
			System.clearProperty(key);
		} else {
			System.setProperty(key, value);
		}
	}
}
