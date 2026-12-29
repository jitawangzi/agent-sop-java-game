package io.agentsop.zerobug.stateful;

import java.lang.reflect.Array;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.Collection;
import java.util.EnumMap;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.TreeSet;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import io.agentsop.zerobug.core.QualityGuardModeGuard;
import io.agentsop.zerobug.core.QualityInvariantError;

/**
 * 零宿主耦合 JDK 25 有状态属性测试核心引擎（Stateful PBT Engine）。
 * 支持多轮确定性长序列随机动作、逐步 Differential Oracle 状态差分、不变量守恒核验、
 * 终态冷重载验证与失败自动 Delta-Debugging 坍缩。
 *
 * @param <S> 被测系统上下文类型（实现 {@link AutoCloseable}）
 * @param <M> 极简影子参考模型类型
 */
public final class StatefulPropertyEngine<S extends AutoCloseable, M extends ShadowModel> {

	private static final Logger log = LoggerFactory.getLogger(StatefulPropertyEngine.class);
	private static final int MAX_GENERATION_ATTEMPTS_PER_STEP = 16;
	private static final String SUT_CLEANUP_KEY = "SUT_CLEANUP";
	private static final String SUT_BOOTSTRAP_KEY = "SUT_BOOTSTRAP";

	public interface TrialHarness<S extends AutoCloseable, M extends ShadowModel> {
		S createSut(long trialSeed, StatefulRunConfig config) throws Exception;

		M createInitialModel(S sut) throws Exception;

		Map<String, Object> extractSutState(S sut);

		default void performFinalColdReload(S sut, M model) throws Exception {
		}

		default void afterActionExecuted(S sut, StatefulAction<S, M> action, ActionOutcome outcome) {
		}
	}

	private final StatefulRunConfig config;
	private final TrialHarness<S, M> harness;
	private final StatefulActionFactory.ActionRegistry<S, M> registry;
	private final List<ShadowInvariant<S, M>> invariants;
	private final QualityGuardModeGuard modeGuard;

	public StatefulPropertyEngine(StatefulRunConfig config,
			TrialHarness<S, M> harness,
			StatefulActionFactory.ActionRegistry<S, M> registry,
			List<ShadowInvariant<S, M>> invariants) {
		this(config, harness, registry, invariants, QualityGuardModeGuard.defaultSystemPropertyGuard());
	}

	public StatefulPropertyEngine(StatefulRunConfig config,
			TrialHarness<S, M> harness,
			StatefulActionFactory.ActionRegistry<S, M> registry,
			List<ShadowInvariant<S, M>> invariants,
			QualityGuardModeGuard modeGuard) {
		this.config = Objects.requireNonNull(config, "config");
		this.harness = Objects.requireNonNull(harness, "harness");
		this.registry = Objects.requireNonNull(registry, "registry");
		this.invariants = invariants != null ? List.copyOf(invariants) : List.of();
		this.modeGuard = modeGuard != null ? modeGuard : QualityGuardModeGuard.defaultSystemPropertyGuard();
	}

	public StatefulPropertyReport run() {
		modeGuard.assertExecutionAllowed();
		if (registry.isEmpty()) {
			throw new IllegalStateException("EMPTY_ACTION_REGISTRY: 必须至少注册一个业务动作工厂，禁止 0 动作空转假绿灯");
		}

		long startNs = System.nanoTime();
		DeterministicRng masterRng = new DeterministicRng(config.getMasterSeed());
		EnumMap<ActionKind, Integer> kindCounts = new EnumMap<>(ActionKind.class);
		Map<String, Integer> nameCounts = new LinkedHashMap<>();
		int totalSteps = 0;

		for (int trialIdx = 0; trialIdx < config.getTries(); trialIdx++) {
			long trialSeed = config.getExplicitTrialSeed() != null
					? config.getExplicitTrialSeed()
					: masterRng.nextLong();
			TrialExecutionResult<S, M> trialResult = runSingleTrial(trialSeed, kindCounts, nameCounts);
			if (trialResult.failure != null) {
				SequenceShrinker.ReplayResult confirmed;
				int shrunkSteps;
				int shrinkEvaluations;
				if (trialResult.skipShrink) {
					confirmed = trialResult.failure;
					shrunkSteps = confirmed.getRecordedSteps().size();
					shrinkEvaluations = 0;
				} else {
					SequenceShrinker.ShrinkResult<S, M> shrunk = SequenceShrinker.shrink(
							trialResult.executedActions,
							trialResult.failure,
							config.getMaxShrinkAttempts(),
							candidate -> replayCandidate(trialSeed, candidate, trialResult.failedOnFinalColdReload));
					confirmed = shrunk.getConfirmedFailure();
					shrunkSteps = confirmed.getRecordedSteps().size();
					shrinkEvaluations = shrunk.getEvaluations();
				}

				StatefulFailureReport report = new StatefulFailureReport(
						config.getMasterSeed(),
						trialSeed,
						trialIdx,
						trialResult.executedActions.size(),
						shrunkSteps,
						shrinkEvaluations,
						confirmed.getFailurePhase(),
						confirmed.getFailureKey(),
						confirmed.getFailureMessage(),
						confirmed.getRecordedSteps(),
						confirmed.getRootCause(),
						config.getBaseClockEpochMillis(),
						ZoneId.systemDefault().getId(),
						config.getMaxSteps(),
						config.getMaxShrinkAttempts());
				log.error(report.formatReport());
				throw new StatefulPropertyAssertionError(report);
			}
			if (trialResult.effectiveSteps == 0) {
				throw new IllegalStateException(
						"ZERO_STEPS_EXECUTED: trial #" + trialIdx + " (seed=" + trialSeed + ") 实际执行有效步数为 0");
			}
			totalSteps += trialResult.effectiveSteps;
		}

		long elapsedMs = Math.max(0L, (System.nanoTime() - startNs) / 1_000_000L);
		StatefulPropertyReport report = new StatefulPropertyReport(
				config.getMasterSeed(), config.getTries(), totalSteps, elapsedMs, kindCounts, nameCounts);
		log.info(report.formatSummary());
		return report;
	}

	private TrialExecutionResult<S, M> runSingleTrial(long trialSeed,
			EnumMap<ActionKind, Integer> kindCounts,
			Map<String, Integer> nameCounts) {
		DeterministicRng trialRng = new DeterministicRng(trialSeed);
		int plannedSteps = trialRng.nextIntInclusive(config.getMinSteps(), config.getMaxSteps());
		List<StatefulAction<S, M>> executedActions = new ArrayList<>(plannedSteps);
		List<RecordedStep> recordedSteps = new ArrayList<>(plannedSteps);
		List<StatefulActionFactory.WeightedEntry<S, M>> entries = registry.getEntries();
		int effectiveSteps = 0;

		TrialExecutionResult<S, M> result = null;
		S sut = null;
		try {
			sut = harness.createSut(trialSeed, config);
			M model = harness.createInitialModel(sut);
			verifyParityAndInvariants(sut, model, recordedSteps, true);

			for (int stepIdx = 0; stepIdx < plannedSteps; stepIdx++) {
				StatefulAction<S, M> chosen = sampleApplicableAction(entries, trialRng, model);
				if (chosen == null) {
					break;
				}
				StepExecutionOutcome stepOutcome = executeAndVerifyOneStep(
						sut, model, chosen, executedActions.size() + 1, recordedSteps);
				if (stepOutcome.skipped) {
					continue;
				}
				executedActions.add(chosen);
				effectiveSteps++;
				kindCounts.merge(chosen.kind(), 1, Integer::sum);
				nameCounts.merge(chosen.name(), 1, Integer::sum);
				if (stepOutcome.failure != null) {
					result = new TrialExecutionResult<>(executedActions, effectiveSteps,
							stepOutcome.failure.withLastCandidateIndex(executedActions.size() - 1), false, false);
					break;
				}
			}

			if (result == null && config.isVerifyFinalColdReload() && effectiveSteps > 0) {
				SequenceShrinker.ReplayResult finalFailure = runFinalColdReloadCheck(sut, model, recordedSteps);
				if (finalFailure != null) {
					result = new TrialExecutionResult<>(executedActions, effectiveSteps,
							finalFailure.withLastCandidateIndex(executedActions.size() - 1), true, false);
				}
			}
			if (result == null) {
				result = new TrialExecutionResult<>(executedActions, effectiveSteps, null, false, false);
			}
		} catch (FactoryGenerationException fge) {
			SequenceShrinker.ReplayResult failure = classifyThrowable(
					StatefulFailureReport.FailurePhase.SUT_EXECUTION,
					"FACTORY_GENERATE:" + fge.factoryName,
					fge.getCause(),
					recordedSteps);
			result = new TrialExecutionResult<>(executedActions, effectiveSteps, failure, false, true);
		} catch (StepVerificationException sve) {
			SequenceShrinker.ReplayResult failure = SequenceShrinker.ReplayResult.failed(
					sve.phase, sve.key, sve.getMessage(), new ArrayList<>(recordedSteps), sve.getCause());
			result = new TrialExecutionResult<>(executedActions, effectiveSteps, failure, false, false);
		} catch (VirtualMachineError vme) {
			if (sut != null) {
				closeSutIgnoringNonFatal(sut, vme);
				sut = null;
			}
			throw vme;
		} catch (Throwable t) {
			SequenceShrinker.ReplayResult failure = classifyThrowable(
					StatefulFailureReport.FailurePhase.SUT_EXECUTION, SUT_BOOTSTRAP_KEY, t, recordedSteps);
			result = new TrialExecutionResult<>(executedActions, effectiveSteps, failure, false, false);
		} finally {
			if (sut != null && result != null) {
				result = closeSutAndMergeTrialResult(sut, result, recordedSteps);
			}
		}
		return result;
	}

	private SequenceShrinker.ReplayResult replayCandidate(long trialSeed,
			List<StatefulAction<S, M>> actions,
			boolean includeFinalColdReload) {
		List<RecordedStep> recordedSteps = new ArrayList<>(actions.size());
		int effectiveSteps = 0;
		SequenceShrinker.ReplayResult result = null;
		S sut = null;
		try {
			sut = harness.createSut(trialSeed, config);
			M model = harness.createInitialModel(sut);
			verifyParityAndInvariants(sut, model, recordedSteps, true);
			for (int idx = 0; idx < actions.size(); idx++) {
				StatefulAction<S, M> action = actions.get(idx);
				if (!action.canApply(model)) {
					result = SequenceShrinker.ReplayResult.passed(recordedSteps);
					break;
				}
				StepExecutionOutcome stepOutcome = executeAndVerifyOneStep(
						sut, model, action, recordedSteps.size() + 1, recordedSteps);
				if (stepOutcome.skipped) {
					continue;
				}
				effectiveSteps++;
				if (stepOutcome.failure != null) {
					result = stepOutcome.failure.withLastCandidateIndex(idx);
					break;
				}
			}
			if (result == null && includeFinalColdReload && effectiveSteps > 0) {
				SequenceShrinker.ReplayResult finalFailure = runFinalColdReloadCheck(sut, model, recordedSteps);
				if (finalFailure != null) {
					result = finalFailure.withLastCandidateIndex(actions.size() - 1);
				}
			}
			if (result == null) {
				result = SequenceShrinker.ReplayResult.passed(recordedSteps);
			}
		} catch (StepVerificationException sve) {
			result = SequenceShrinker.ReplayResult.failed(
					sve.phase, sve.key, sve.getMessage(), new ArrayList<>(recordedSteps), sve.getCause());
		} catch (VirtualMachineError vme) {
			if (sut != null) {
				closeSutIgnoringNonFatal(sut, vme);
				sut = null;
			}
			throw vme;
		} catch (Throwable t) {
			result = classifyThrowable(StatefulFailureReport.FailurePhase.SUT_EXECUTION, SUT_BOOTSTRAP_KEY, t, recordedSteps);
		} finally {
			if (sut != null && result != null) {
				result = closeSutAndMergeReplayResult(sut, result, recordedSteps, actions.size());
			}
		}
		return result;
	}

	private void closeSutIgnoringNonFatal(S sut, VirtualMachineError vme) {
		try {
			sut.close();
		} catch (Throwable closeErr) {
			if (closeErr != vme) {
				vme.addSuppressed(closeErr);
			}
		}
	}

	private TrialExecutionResult<S, M> closeSutAndMergeTrialResult(S sut,
			TrialExecutionResult<S, M> primary,
			List<RecordedStep> recordedSteps) {
		try {
			sut.close();
			return primary;
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable closeErr) {
			SequenceShrinker.ReplayResult merged = mergeCloseFailure(
					primary.failure, SUT_CLEANUP_KEY, closeErr, recordedSteps,
					primary.executedActions.isEmpty() ? -1 : primary.executedActions.size() - 1);
			if (merged == primary.failure) {
				return primary;
			}
			return new TrialExecutionResult<>(
					primary.executedActions, primary.effectiveSteps, merged, primary.failedOnFinalColdReload, primary.skipShrink);
		}
	}

	private SequenceShrinker.ReplayResult closeSutAndMergeReplayResult(S sut,
			SequenceShrinker.ReplayResult primary,
			List<RecordedStep> recordedSteps,
			int candidateSize) {
		try {
			sut.close();
			return primary;
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable closeErr) {
			return mergeCloseFailure(
					primary.isFailed() ? primary : null, SUT_CLEANUP_KEY, closeErr, recordedSteps,
					candidateSize > 0 ? candidateSize - 1 : -1);
		}
	}

	private static SequenceShrinker.ReplayResult mergeCloseFailure(SequenceShrinker.ReplayResult primaryFailure,
			String cleanupKey,
			Throwable closeErr,
			List<RecordedStep> recordedSteps,
			int lastIdx) {
		QualityInvariantError.InvariantErrorInfo closeArch = QualityInvariantError.findAnyInvariantInChain(closeErr);
		if (primaryFailure == null) {
			return classifyThrowable(StatefulFailureReport.FailurePhase.SUT_EXECUTION, cleanupKey, closeErr, recordedSteps)
					.withLastCandidateIndex(lastIdx);
		}
		if (closeArch != null && primaryFailure.getFailurePhase() != StatefulFailureReport.FailurePhase.ARCH_GUARD_ERROR) {
			if (primaryFailure.getRootCause() != null && primaryFailure.getRootCause() != closeArch.original()) {
				closeArch.original().addSuppressed(primaryFailure.getRootCause());
			}
			return SequenceShrinker.ReplayResult.failed(
					StatefulFailureReport.FailurePhase.ARCH_GUARD_ERROR,
					closeArch.invariantCode(),
					closeArch.original().getMessage(),
					new ArrayList<>(recordedSteps),
					closeArch.original(),
					primaryFailure.getLastCandidateIndex());
		}
		if (primaryFailure.getRootCause() != null && primaryFailure.getRootCause() != closeErr) {
			primaryFailure.getRootCause().addSuppressed(closeErr);
		}
		return primaryFailure;
	}

	private StatefulAction<S, M> sampleApplicableAction(List<StatefulActionFactory.WeightedEntry<S, M>> entries,
			DeterministicRng rng, M model) {
		for (int attempt = 0; attempt < MAX_GENERATION_ATTEMPTS_PER_STEP; attempt++) {
			StatefulActionFactory.WeightedEntry<S, M> picked = rng.weightedPick(
					entries, StatefulActionFactory.WeightedEntry::getWeight);
			StatefulAction<S, M> action = generateSafely(picked, rng, model);
			if (action != null && action.canApply(model)) {
				return action;
			}
		}
		for (StatefulActionFactory.WeightedEntry<S, M> entry : entries) {
			StatefulAction<S, M> action = generateSafely(entry, rng, model);
			if (action != null && action.canApply(model)) {
				return action;
			}
		}
		return null;
	}

	private StatefulAction<S, M> generateSafely(StatefulActionFactory.WeightedEntry<S, M> entry,
			DeterministicRng rng, M model) {
		try {
			return entry.getFactory().generate(rng, model);
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable t) {
			throw new FactoryGenerationException(entry.getName(), t);
		}
	}

	private StepExecutionOutcome executeAndVerifyOneStep(S sut, M model,
			StatefulAction<S, M> action,
			int stepNumber,
			List<RecordedStep> recordedSteps) {
		ActionOutcome outcome;
		try {
			outcome = action.applyToSut(sut);
			if (outcome == null) {
				throw new IllegalStateException("NULL_ACTION_OUTCOME: action=" + action.name());
			}
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable t) {
			recordedSteps.add(new RecordedStep(stepNumber, action.name(), action.kind(),
					action.describe(), "THREW " + t.getClass().getSimpleName(), safeModelSnapshot(model)));
			return StepExecutionOutcome.failed(
					classifyThrowable(StatefulFailureReport.FailurePhase.SUT_EXECUTION, action.name(), t, recordedSteps));
		}

		if (outcome.isSkipped()) {
			return StepExecutionOutcome.SKIPPED;
		}

		try {
			action.applyToModelAndVerifyOutcome(model, outcome);
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable t) {
			recordedSteps.add(new RecordedStep(stepNumber, action.name(), action.kind(),
					action.describe(), outcome.getSummary(), safeModelSnapshot(model)));
			return StepExecutionOutcome.failed(
					classifyThrowable(StatefulFailureReport.FailurePhase.OUTCOME_MISMATCH, action.name(), t, recordedSteps));
		}

		try {
			harness.afterActionExecuted(sut, action, outcome);
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable t) {
			recordedSteps.add(new RecordedStep(stepNumber, action.name(), action.kind(),
					action.describe(), outcome.getSummary(), safeModelSnapshot(model)));
			return StepExecutionOutcome.failed(
					classifyThrowable(StatefulFailureReport.FailurePhase.SUT_EXECUTION,
							action.name() + ":afterActionExecuted", t, recordedSteps));
		}

		recordedSteps.add(new RecordedStep(stepNumber, action.name(), action.kind(),
				action.describe(), outcome.getSummary(), safeModelSnapshot(model)));

		try {
			verifyParityAndInvariants(sut, model, recordedSteps, false);
		} catch (StepVerificationException sve) {
			return StepExecutionOutcome.failed(SequenceShrinker.ReplayResult.failed(
					sve.phase, sve.key, sve.getMessage(), new ArrayList<>(recordedSteps), sve.getCause()));
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable t) {
			return StepExecutionOutcome.failed(
					classifyThrowable(StatefulFailureReport.FailurePhase.STATE_PARITY, action.name(), t, recordedSteps));
		}
		return StepExecutionOutcome.PASSED;
	}

	private void verifyParityAndInvariants(S sut, M model, List<RecordedStep> recordedSteps, boolean initial) {
		if (config.isVerifyStateParityEveryStep() || initial) {
			String[] diffKeyHolder = new String[] { "STATE_PARITY" };
			try {
				Map<String, Object> expected = model.snapshotState();
				Map<String, Object> actual = harness.extractSutState(sut);
				assertStateMapsEqualSinglePass("STATE_PARITY", expected, actual,
						(initial ? "初始状态" : "步骤 #" + recordedSteps.size()) + " 真实系统状态与极简影子参考模型不一致",
						diffKeyHolder);
			} catch (VirtualMachineError vme) {
				throw vme;
			} catch (Throwable t) {
				QualityInvariantError.InvariantErrorInfo archErr = QualityInvariantError.findAnyInvariantInChain(t);
				if (archErr != null) {
					throw new StepVerificationException(
							StatefulFailureReport.FailurePhase.ARCH_GUARD_ERROR,
							archErr.invariantCode(),
							archErr.original().getMessage(),
							archErr.original());
				}
				throw new StepVerificationException(
						StatefulFailureReport.FailurePhase.STATE_PARITY,
						diffKeyHolder[0],
						t.getMessage(),
						t);
			}
		}

		if (config.isVerifyInvariantsEveryStep() || initial) {
			for (ShadowInvariant<S, M> invariant : invariants) {
				try {
					invariant.verify(sut, model);
				} catch (VirtualMachineError vme) {
					throw vme;
				} catch (Throwable t) {
					QualityInvariantError.InvariantErrorInfo archErr = QualityInvariantError.findAnyInvariantInChain(t);
					if (archErr != null) {
						throw new StepVerificationException(
								StatefulFailureReport.FailurePhase.ARCH_GUARD_ERROR,
								archErr.invariantCode(),
								archErr.original().getMessage(),
								archErr.original());
					}
					throw new StepVerificationException(
							StatefulFailureReport.FailurePhase.INVARIANT_VIOLATION,
							invariant.getId(),
							"不变量 [" + invariant.getId() + " " + invariant.getDescription() + "] 被破坏: " + t.getMessage(),
							t);
				}
			}
		}
	}

	private SequenceShrinker.ReplayResult runFinalColdReloadCheck(S sut, M model, List<RecordedStep> recordedSteps) {
		try {
			harness.performFinalColdReload(sut, model);
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable t) {
			return classifyThrowable(StatefulFailureReport.FailurePhase.FINAL_COLD_RELOAD,
					"FINAL_COLD_RELOAD:RELOAD", t, recordedSteps);
		}

		String[] finalDiffKeyHolder = new String[] { "FINAL_COLD_RELOAD:STATE_PARITY" };
		try {
			Map<String, Object> expected = model.snapshotState();
			Map<String, Object> actual = harness.extractSutState(sut);
			assertStateMapsEqualSinglePass("FINAL_COLD_RELOAD:STATE_PARITY", expected, actual,
					"试验收尾冷重载后真实系统状态与极简影子参考模型不一致",
					finalDiffKeyHolder);
		} catch (VirtualMachineError vme) {
			throw vme;
		} catch (Throwable t) {
			return classifyThrowable(StatefulFailureReport.FailurePhase.FINAL_COLD_RELOAD,
					finalDiffKeyHolder[0], t, recordedSteps);
		}

		for (ShadowInvariant<S, M> invariant : invariants) {
			try {
				invariant.verify(sut, model);
			} catch (VirtualMachineError vme) {
				throw vme;
			} catch (Throwable t) {
				return classifyThrowable(StatefulFailureReport.FailurePhase.FINAL_COLD_RELOAD,
						"FINAL_COLD_RELOAD:" + invariant.getId(), t, recordedSteps);
			}
		}
		return null;
	}

	private static void assertStateMapsEqualSinglePass(String prefix,
			Map<String, Object> expected,
			Map<String, Object> actual,
			String contextMessage,
			String[] diffKeyHolder) {
		if (expected == null || actual == null) {
			diffKeyHolder[0] = prefix + ":NULL_SNAPSHOT";
			throw new AssertionError(contextMessage + "（快照返回 null）");
		}
		Set<String> diffKeys = new TreeSet<>();
		IdentityHashMap<Object, IdentityHashMap<Object, Integer>> activeDepths = new IdentityHashMap<>();
		IdentityHashMap<Object, IdentityHashMap<Object, Boolean>> knownEqual = new IdentityHashMap<>();
		for (Map.Entry<String, Object> e : expected.entrySet()) {
			String k = e.getKey();
			int[] rootMinBackEdge = new int[] { Integer.MAX_VALUE };
			if (!safeContainsKey(actual, k)
					|| !deepValuesEqual(e.getValue(), safeGet(actual, k), 0, activeDepths, knownEqual, rootMinBackEdge)) {
				diffKeys.add(escapeDiffKey(k));
			}
		}
		for (String k : actual.keySet()) {
			if (!safeContainsKey(expected, k)) {
				diffKeys.add(escapeDiffKey(k));
			}
		}
		if (diffKeys.isEmpty()) {
			return;
		}
		diffKeyHolder[0] = prefix + ":" + String.join(",", diffKeys);
		throw new AssertionError(contextMessage
				+ " ==> expected: <" + formatValue(expected, new IdentityHashMap<>())
				+ "> but was: <" + formatValue(actual, new IdentityHashMap<>()) + ">");
	}

	private static boolean safeContainsKey(Map<?, ?> map, Object key) {
		try {
			return map.containsKey(key);
		} catch (NullPointerException | ClassCastException ignored) {
			return false;
		}
	}

	private static Object safeGet(Map<?, ?> map, Object key) {
		try {
			return map.get(key);
		} catch (NullPointerException | ClassCastException ignored) {
			return null;
		}
	}

	private static String escapeDiffKey(String key) {
		if (key == null) {
			return "<null>";
		}
		return key.replace("\\", "\\\\").replace(",", "\\,").replace("<", "\\<");
	}

	private static boolean deepValuesEqual(
			Object a,
			Object b,
			int depth,
			IdentityHashMap<Object, IdentityHashMap<Object, Integer>> activeDepths,
			IdentityHashMap<Object, IdentityHashMap<Object, Boolean>> knownEqual,
			int[] minBackEdgeDepth) {
		if (a == b) {
			return true;
		}
		if (a == null || b == null) {
			return false;
		}
		boolean containerA = a.getClass().isArray() || a instanceof Map<?, ?> || a instanceof List<?>;
		boolean containerB = b.getClass().isArray() || b instanceof Map<?, ?> || b instanceof List<?>;
		if (!containerA || !containerB) {
			if (containerA || containerB) {
				return false;
			}
			return Objects.equals(a, b);
		}

		IdentityHashMap<Object, Boolean> memo = knownEqual.get(a);
		if (memo != null && Boolean.TRUE.equals(memo.get(b))) {
			return true;
		}

		IdentityHashMap<Object, Integer> active = activeDepths.get(a);
		Integer existingDepth = active != null ? active.get(b) : null;
		if (existingDepth != null) {
			if (existingDepth < minBackEdgeDepth[0]) {
				minBackEdgeDepth[0] = existingDepth;
			}
			return true;
		}
		if (active == null) {
			active = new IdentityHashMap<>();
			activeDepths.put(a, active);
		}
		active.put(b, depth);
		int[] childMinBackEdge = new int[] { Integer.MAX_VALUE };
		boolean equal = false;
		try {
			if (a.getClass().isArray() && b.getClass().isArray()) {
				if (a.getClass().getComponentType() != b.getClass().getComponentType()) {
					return false;
				}
				int len = Array.getLength(a);
				if (len != Array.getLength(b)) {
					return false;
				}
				for (int i = 0; i < len; i++) {
					if (!deepValuesEqual(Array.get(a, i), Array.get(b, i),
							depth + 1, activeDepths, knownEqual, childMinBackEdge)) {
						return false;
					}
				}
				equal = true;
				return true;
			}
			if (a instanceof Map<?, ?> ma && b instanceof Map<?, ?> mb) {
				if (ma.size() != mb.size()) {
					return false;
				}
				for (Map.Entry<?, ?> e : ma.entrySet()) {
					Object k = e.getKey();
					if (!safeContainsKey(mb, k)
							|| !deepValuesEqual(e.getValue(), safeGet(mb, k),
									depth + 1, activeDepths, knownEqual, childMinBackEdge)) {
						return false;
					}
				}
				equal = true;
				return true;
			}
			if (a instanceof List<?> la && b instanceof List<?> lb) {
				if (la.size() != lb.size()) {
					return false;
				}
				for (int i = 0; i < la.size(); i++) {
					if (!deepValuesEqual(la.get(i), lb.get(i),
							depth + 1, activeDepths, knownEqual, childMinBackEdge)) {
						return false;
					}
				}
				equal = true;
				return true;
			}
			return false;
		} finally {
			active.remove(b);
			if (active.isEmpty()) {
				activeDepths.remove(a);
			}
			if (equal) {
				if (childMinBackEdge[0] >= depth) {
					knownEqual.computeIfAbsent(a, k -> new IdentityHashMap<>()).put(b, Boolean.TRUE);
				} else if (childMinBackEdge[0] < minBackEdgeDepth[0]) {
					minBackEdgeDepth[0] = childMinBackEdge[0];
				}
			}
		}
	}

	private static String formatValue(Object v, IdentityHashMap<Object, Boolean> visiting) {
		if (v == null) {
			return "null";
		}
		boolean isContainer = v.getClass().isArray() || v instanceof Map<?, ?> || v instanceof Collection<?>;
		if (!isContainer) {
			return String.valueOf(v);
		}
		if (visiting.containsKey(v)) {
			return "<cycle>";
		}
		visiting.put(v, Boolean.TRUE);
		try {
			if (v.getClass().isArray()) {
				int len = Array.getLength(v);
				StringBuilder sb = new StringBuilder("[");
				for (int i = 0; i < len; i++) {
					if (i > 0) {
						sb.append(", ");
					}
					sb.append(formatValue(Array.get(v, i), visiting));
				}
				return sb.append(']').toString();
			}
			if (v instanceof Map<?, ?> m) {
				StringBuilder sb = new StringBuilder("{");
				boolean first = true;
				for (Map.Entry<?, ?> e : m.entrySet()) {
					if (!first) {
						sb.append(", ");
					}
					first = false;
					sb.append(formatValue(e.getKey(), visiting))
							.append('=')
							.append(formatValue(e.getValue(), visiting));
				}
				return sb.append('}').toString();
			}
			if (v instanceof Collection<?> col) {
				StringBuilder sb = new StringBuilder("[");
				boolean first = true;
				for (Object elem : col) {
					if (!first) {
						sb.append(", ");
					}
					first = false;
					sb.append(formatValue(elem, visiting));
				}
				return sb.append(']').toString();
			}
			return String.valueOf(v);
		} finally {
			visiting.remove(v);
		}
	}

	private static SequenceShrinker.ReplayResult classifyThrowable(
			StatefulFailureReport.FailurePhase defaultPhase,
			String defaultKey,
			Throwable t,
			List<RecordedStep> recordedSteps) {
		QualityInvariantError.InvariantErrorInfo archErr = QualityInvariantError.findAnyInvariantInChain(t);
		if (archErr != null) {
			return SequenceShrinker.ReplayResult.failed(
					StatefulFailureReport.FailurePhase.ARCH_GUARD_ERROR,
					archErr.invariantCode(),
					archErr.original().getMessage(),
					new ArrayList<>(recordedSteps),
					archErr.original());
		}
		return SequenceShrinker.ReplayResult.failed(
				defaultPhase,
				defaultKey,
				t.getMessage() != null ? t.getMessage() : t.getClass().getSimpleName(),
				new ArrayList<>(recordedSteps),
				t);
	}

	private static Map<String, Object> safeModelSnapshot(ShadowModel model) {
		try {
			return model.snapshotState();
		} catch (Throwable t) {
			return Map.of("<snapshot-error>", String.valueOf(t.getMessage()));
		}
	}

	private static final class TrialExecutionResult<S, M> {
		final List<StatefulAction<S, M>> executedActions;
		final int effectiveSteps;
		final SequenceShrinker.ReplayResult failure;
		final boolean failedOnFinalColdReload;
		final boolean skipShrink;

		TrialExecutionResult(List<StatefulAction<S, M>> executedActions, int effectiveSteps,
				SequenceShrinker.ReplayResult failure, boolean failedOnFinalColdReload, boolean skipShrink) {
			this.executedActions = executedActions;
			this.effectiveSteps = effectiveSteps;
			this.failure = failure;
			this.failedOnFinalColdReload = failedOnFinalColdReload;
			this.skipShrink = skipShrink;
		}
	}

	private static final class StepExecutionOutcome {
		static final StepExecutionOutcome PASSED = new StepExecutionOutcome(false, null);
		static final StepExecutionOutcome SKIPPED = new StepExecutionOutcome(true, null);

		final boolean skipped;
		final SequenceShrinker.ReplayResult failure;

		StepExecutionOutcome(boolean skipped, SequenceShrinker.ReplayResult failure) {
			this.skipped = skipped;
			this.failure = failure;
		}

		static StepExecutionOutcome failed(SequenceShrinker.ReplayResult failure) {
			return new StepExecutionOutcome(false, failure);
		}
	}

	private static final class StepVerificationException extends RuntimeException {
		private static final long serialVersionUID = 1L;
		final StatefulFailureReport.FailurePhase phase;
		final String key;

		StepVerificationException(StatefulFailureReport.FailurePhase phase, String key, String message, Throwable cause) {
			super(message, cause);
			this.phase = phase;
			this.key = key;
		}
	}

	private static final class FactoryGenerationException extends RuntimeException {
		private static final long serialVersionUID = 1L;
		final String factoryName;

		FactoryGenerationException(String factoryName, Throwable cause) {
			super("Factory " + factoryName + " threw exception", cause);
			this.factoryName = factoryName;
		}
	}
}
