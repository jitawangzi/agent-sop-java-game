package io.agentsop.zerobug.stateful;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Objects;
import java.util.Set;

/**
 * 四阶段确定性自动路径坍缩器（Delta-Debugging Sequence Shrinker）。
 * 支持前缀截断、ddmin 分块删除、逆向逐项精简与第 4 阶段动作参数坍缩。
 */
public final class SequenceShrinker {

	public static final class ReplayResult {
		private final boolean failed;
		private final StatefulFailureReport.FailurePhase failurePhase;
		private final String failureKey;
		private final String failureMessage;
		private final List<RecordedStep> recordedSteps;
		private final Throwable rootCause;
		private final int lastCandidateIndex;

		private ReplayResult(boolean failed, StatefulFailureReport.FailurePhase failurePhase, String failureKey,
				String failureMessage, List<RecordedStep> recordedSteps, Throwable rootCause,
				int lastCandidateIndex) {
			this.failed = failed;
			this.failurePhase = failurePhase;
			this.failureKey = failureKey;
			this.failureMessage = failureMessage;
			this.recordedSteps = recordedSteps;
			this.rootCause = rootCause;
			this.lastCandidateIndex = lastCandidateIndex;
		}

		public static ReplayResult passed(List<RecordedStep> recordedSteps) {
			return new ReplayResult(false, null, null, "", recordedSteps, null, -1);
		}

		public static ReplayResult failed(StatefulFailureReport.FailurePhase failurePhase, String failureKey,
				String failureMessage, List<RecordedStep> recordedSteps, Throwable rootCause) {
			return new ReplayResult(true, failurePhase, failureKey, failureMessage, recordedSteps, rootCause, -1);
		}

		public static ReplayResult failed(StatefulFailureReport.FailurePhase failurePhase, String failureKey,
				String failureMessage, List<RecordedStep> recordedSteps, Throwable rootCause,
				int lastCandidateIndex) {
			return new ReplayResult(true, failurePhase, failureKey, failureMessage, recordedSteps, rootCause, lastCandidateIndex);
		}

		public ReplayResult withLastCandidateIndex(int index) {
			return new ReplayResult(failed, failurePhase, failureKey, failureMessage, recordedSteps, rootCause, index);
		}

		public boolean isFailed() {
			return failed;
		}

		public StatefulFailureReport.FailurePhase getFailurePhase() {
			return failurePhase;
		}

		public String getFailureKey() {
			return failureKey;
		}

		public String getFailureMessage() {
			return failureMessage;
		}

		public List<RecordedStep> getRecordedSteps() {
			return recordedSteps;
		}

		public Throwable getRootCause() {
			return rootCause;
		}

		public int getLastCandidateIndex() {
			return lastCandidateIndex;
		}

		public boolean matchesFailureClass(ReplayResult baseline) {
			if (!this.failed || baseline == null || !baseline.failed) {
				return false;
			}
			if (this.failurePhase != baseline.failurePhase) {
				return false;
			}
			if (!Objects.equals(this.failureKey, baseline.failureKey)) {
				return false;
			}
			Class<?> thisCauseClass = this.rootCause != null ? this.rootCause.getClass() : null;
			Class<?> baseCauseClass = baseline.rootCause != null ? baseline.rootCause.getClass() : null;
			if (!Objects.equals(thisCauseClass, baseCauseClass)) {
				return false;
			}
			if (this.failurePhase == StatefulFailureReport.FailurePhase.SUT_EXECUTION
					&& this.rootCause != null && baseline.rootCause != null) {
				String thisSite = extractThrowSiteSignature(this.rootCause);
				String baseSite = extractThrowSiteSignature(baseline.rootCause);
				if (thisSite != null && baseSite != null && !thisSite.equals(baseSite)) {
					return false;
				}
			}
			return true;
		}

		private static String extractThrowSiteSignature(Throwable t) {
			StackTraceElement[] frames = t.getStackTrace();
			if (frames == null || frames.length == 0) {
				return null;
			}
			StackTraceElement chosen = frames[0];
			for (StackTraceElement frame : frames) {
				String cls = frame.getClassName();
				if (cls != null
						&& !cls.startsWith("java.")
						&& !cls.startsWith("javax.")
						&& !cls.startsWith("jdk.")
						&& !cls.startsWith("sun.")
						&& !cls.startsWith("org.junit.")) {
					chosen = frame;
					break;
				}
			}
			return chosen.getClassName() + "#" + chosen.getMethodName() + ":" + chosen.getLineNumber();
		}
	}

	@FunctionalInterface
	public interface CandidateEvaluator<S, M> {
		ReplayResult evaluate(List<StatefulAction<S, M>> candidateActions);
	}

	public static final class ShrinkResult<S, M> {
		private final List<StatefulAction<S, M>> minimalActions;
		private final ReplayResult confirmedFailure;
		private final int evaluations;

		public ShrinkResult(List<StatefulAction<S, M>> minimalActions, ReplayResult confirmedFailure, int evaluations) {
			this.minimalActions = minimalActions;
			this.confirmedFailure = confirmedFailure;
			this.evaluations = evaluations;
		}

		public List<StatefulAction<S, M>> getMinimalActions() {
			return minimalActions;
		}

		public ReplayResult getConfirmedFailure() {
			return confirmedFailure;
		}

		public int getEvaluations() {
			return evaluations;
		}
	}

	private SequenceShrinker() {
	}

	public static <S, M> ShrinkResult<S, M> shrink(List<StatefulAction<S, M>> failingPrefix,
			ReplayResult initialFailure,
			int maxAttempts,
			CandidateEvaluator<S, M> evaluator) {
		Objects.requireNonNull(failingPrefix, "failingPrefix");
		Objects.requireNonNull(initialFailure, "initialFailure");
		Objects.requireNonNull(evaluator, "evaluator");

		List<StatefulAction<S, M>> initialActions = new ArrayList<>(failingPrefix);
		ReplayResult bestFailure = initialFailure;
		int evaluations = 0;

		if (maxAttempts <= 0 || initialActions.isEmpty()) {
			return new ShrinkResult<>(initialActions, bestFailure, evaluations);
		}

		List<Integer> bestIndices = new ArrayList<>(initialActions.size());
		for (int i = 0; i < initialActions.size(); i++) {
			bestIndices.add(i);
		}
		Set<List<Integer>> evaluatedIndices = new HashSet<>();

		if (evaluations < maxAttempts) {
			evaluatedIndices.add(List.copyOf(bestIndices));
			ReplayResult replayed = evaluator.evaluate(materialize(initialActions, bestIndices));
			evaluations++;
			if (replayed.matchesFailureClass(initialFailure)) {
				bestFailure = replayed;
				bestIndices = trimIndicesToActualSteps(bestIndices, replayed);
				evaluatedIndices.add(List.copyOf(bestIndices));
			} else {
				return new ShrinkResult<>(initialActions, bestFailure, evaluations);
			}
		}

		int granularity = 2;
		while (bestIndices.size() > 1 && evaluations < maxAttempts) {
			int n = bestIndices.size();
			int chunkSize = Math.max(1, (n + granularity - 1) / granularity);
			boolean reduced = false;

			for (int start = 0; start < n && evaluations < maxAttempts; start += chunkSize) {
				int end = Math.min(n, start + chunkSize);
				if (end - start == n) {
					continue;
				}
				List<Integer> sliceIdx = new ArrayList<>(bestIndices.subList(start, end));
				if (!evaluatedIndices.add(List.copyOf(sliceIdx))) {
					continue;
				}
				ReplayResult r = evaluator.evaluate(materialize(initialActions, sliceIdx));
				evaluations++;
				if (r.matchesFailureClass(initialFailure)) {
					bestIndices = trimIndicesToActualSteps(sliceIdx, r);
					evaluatedIndices.add(List.copyOf(bestIndices));
					bestFailure = r;
					granularity = 2;
					reduced = true;
					break;
				}
			}
			if (reduced) {
				continue;
			}

			if (granularity > 2) {
				for (int start = 0; start < n && evaluations < maxAttempts; start += chunkSize) {
					int end = Math.min(n, start + chunkSize);
					if (start == 0 && end == n) {
						continue;
					}
					List<Integer> compIdx = new ArrayList<>(n - (end - start));
					compIdx.addAll(bestIndices.subList(0, start));
					compIdx.addAll(bestIndices.subList(end, n));
					if (compIdx.isEmpty() || !evaluatedIndices.add(List.copyOf(compIdx))) {
						continue;
					}
					ReplayResult r = evaluator.evaluate(materialize(initialActions, compIdx));
					evaluations++;
					if (r.matchesFailureClass(initialFailure)) {
						bestIndices = trimIndicesToActualSteps(compIdx, r);
						evaluatedIndices.add(List.copyOf(bestIndices));
						bestFailure = r;
						granularity = Math.max(2, granularity - 1);
						reduced = true;
						break;
					}
				}
				if (reduced) {
					continue;
				}
			}

			if (granularity >= n) {
				break;
			}
			granularity = Math.min(n, granularity * 2);
		}

		boolean improved = true;
		while (improved && bestIndices.size() > 1 && evaluations < maxAttempts) {
			improved = false;
			for (int i = bestIndices.size() - 1; i >= 0 && evaluations < maxAttempts; i--) {
				List<Integer> withoutOneIdx = new ArrayList<>(bestIndices.size() - 1);
				withoutOneIdx.addAll(bestIndices.subList(0, i));
				withoutOneIdx.addAll(bestIndices.subList(i + 1, bestIndices.size()));
				if (withoutOneIdx.isEmpty() || !evaluatedIndices.add(List.copyOf(withoutOneIdx))) {
					continue;
				}
				ReplayResult r = evaluator.evaluate(materialize(initialActions, withoutOneIdx));
				evaluations++;
				if (r.matchesFailureClass(initialFailure)) {
					bestIndices = trimIndicesToActualSteps(withoutOneIdx, r);
					evaluatedIndices.add(List.copyOf(bestIndices));
					bestFailure = r;
					improved = true;
					break;
				}
			}
		}

		List<StatefulAction<S, M>> bestActions = materialize(initialActions, bestIndices);

		Set<List<Object>> stage4Evaluated = new HashSet<>(evaluatedIndices.size() + 16);
		for (List<Integer> priorIndices : evaluatedIndices) {
			stage4Evaluated.add(stage4Signature(materialize(initialActions, priorIndices)));
		}
		stage4Evaluated.add(stage4Signature(bestActions));
		boolean stage4Shortened = false;
		for (int i = 0; i < bestActions.size() && evaluations < maxAttempts; i++) {
			StatefulAction<S, M> initialAtPos = bestActions.get(i);
			List<StatefulAction<S, M>> simplerCandidates = initialAtPos.shrinkCandidates();
			if (simplerCandidates == null || simplerCandidates.isEmpty()) {
				continue;
			}
			for (StatefulAction<S, M> simpler : simplerCandidates) {
				if (evaluations >= maxAttempts || i >= bestActions.size()) {
					break;
				}
				StatefulAction<S, M> currentAtPos = bestActions.get(i);
				if (simpler == null || simpler == currentAtPos || actionSignature(simpler).equals(actionSignature(currentAtPos))) {
					continue;
				}
				List<StatefulAction<S, M>> mutated = new ArrayList<>(bestActions);
				mutated.set(i, simpler);
				if (!stage4Evaluated.add(stage4Signature(mutated))) {
					continue;
				}
				ReplayResult r = evaluator.evaluate(mutated);
				evaluations++;
				if (r.matchesFailureClass(initialFailure)) {
					int prevSize = bestActions.size();
					bestActions = trimToActualSteps(mutated, r);
					stage4Evaluated.add(stage4Signature(bestActions));
					bestFailure = r;
					if (bestActions.size() < prevSize) {
						stage4Shortened = true;
					}
				}
			}
		}

		if (stage4Shortened && bestActions.size() > 1 && evaluations < maxAttempts) {
			boolean postImproved = true;
			while (postImproved && bestActions.size() > 1 && evaluations < maxAttempts) {
				postImproved = false;
				for (int i = bestActions.size() - 1; i >= 0 && evaluations < maxAttempts; i--) {
					List<StatefulAction<S, M>> withoutOne = new ArrayList<>(bestActions.size() - 1);
					withoutOne.addAll(bestActions.subList(0, i));
					withoutOne.addAll(bestActions.subList(i + 1, bestActions.size()));
					if (withoutOne.isEmpty() || !stage4Evaluated.add(stage4Signature(withoutOne))) {
						continue;
					}
					ReplayResult r = evaluator.evaluate(withoutOne);
					evaluations++;
					if (r.matchesFailureClass(initialFailure)) {
						bestActions = trimToActualSteps(withoutOne, r);
						stage4Evaluated.add(stage4Signature(bestActions));
						bestFailure = r;
						postImproved = true;
						break;
					}
				}
			}
		}

		return new ShrinkResult<>(bestActions, bestFailure, evaluations);
	}

	private static final ClassValue<Boolean> HAS_CUSTOM_EQUALS = new ClassValue<>() {
		@Override
		protected Boolean computeValue(Class<?> type) {
			try {
				return type.getMethod("equals", Object.class).getDeclaringClass() != Object.class;
			} catch (NoSuchMethodException e) {
				return Boolean.FALSE;
			}
		}
	};

	private static <S, M> List<Object> stage4Signature(List<StatefulAction<S, M>> actions) {
		List<Object> sig = new ArrayList<>(actions.size());
		for (StatefulAction<S, M> action : actions) {
			sig.add(actionSignature(action));
		}
		return Collections.unmodifiableList(sig);
	}

	private static Object actionSignature(StatefulAction<?, ?> action) {
		if (action == null) {
			return null;
		}
		if (Boolean.TRUE.equals(HAS_CUSTOM_EQUALS.get(action.getClass()))) {
			return action;
		}
		return new ActionValueSignature(action.getClass(), action.name(), action.kind(), action.describe());
	}

	private record ActionValueSignature(Class<?> actionClass, String name, ActionKind kind, String describe) {
	}

	private static <S, M> List<StatefulAction<S, M>> materialize(List<StatefulAction<S, M>> source, List<Integer> indices) {
		List<StatefulAction<S, M>> result = new ArrayList<>(indices.size());
		for (Integer idx : indices) {
			result.add(source.get(idx));
		}
		return result;
	}

	private static List<Integer> trimIndicesToActualSteps(List<Integer> candidateIndices, ReplayResult r) {
		int lastIdx = r.getLastCandidateIndex();
		if (lastIdx >= 0 && lastIdx + 1 < candidateIndices.size()) {
			return new ArrayList<>(candidateIndices.subList(0, lastIdx + 1));
		}
		return candidateIndices;
	}

	private static <S, M> List<StatefulAction<S, M>> trimToActualSteps(List<StatefulAction<S, M>> candidate, ReplayResult r) {
		int lastIdx = r.getLastCandidateIndex();
		if (lastIdx >= 0 && lastIdx + 1 < candidate.size()) {
			return new ArrayList<>(candidate.subList(0, lastIdx + 1));
		}
		return candidate;
	}
}
