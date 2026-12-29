package io.agentsop.zerobug.stateful;

import java.util.Collections;
import java.util.EnumMap;
import java.util.LinkedHashMap;
import java.util.Map;

/**
 * 有状态属性测试全量通过统计报告。
 */
public final class StatefulPropertyReport {

	private final long masterSeed;
	private final int triesExecuted;
	private final int totalStepsExecuted;
	private final long elapsedMillis;
	private final Map<ActionKind, Integer> actionKindCounts;
	private final Map<String, Integer> actionNameCounts;

	public StatefulPropertyReport(long masterSeed, int triesExecuted, int totalStepsExecuted, long elapsedMillis,
			Map<ActionKind, Integer> actionKindCounts, Map<String, Integer> actionNameCounts) {
		this.masterSeed = masterSeed;
		this.triesExecuted = triesExecuted;
		this.totalStepsExecuted = totalStepsExecuted;
		this.elapsedMillis = elapsedMillis;
		EnumMap<ActionKind, Integer> kindCopy = new EnumMap<>(ActionKind.class);
		if (actionKindCounts != null) {
			kindCopy.putAll(actionKindCounts);
		}
		this.actionKindCounts = Collections.unmodifiableMap(kindCopy);
		this.actionNameCounts = actionNameCounts != null
				? Collections.unmodifiableMap(new LinkedHashMap<>(actionNameCounts))
				: Collections.emptyMap();
	}

	public long getMasterSeed() {
		return masterSeed;
	}

	public int getTriesExecuted() {
		return triesExecuted;
	}

	public int getTotalStepsExecuted() {
		return totalStepsExecuted;
	}

	public long getElapsedMillis() {
		return elapsedMillis;
	}

	public Map<ActionKind, Integer> getActionKindCounts() {
		return actionKindCounts;
	}

	public Map<String, Integer> getActionNameCounts() {
		return actionNameCounts;
	}

	public String formatSummary() {
		return "[STATEFUL_PBT_PASS] masterSeed=" + masterSeed
				+ " tries=" + triesExecuted
				+ " totalSteps=" + totalStepsExecuted
				+ " elapsedMs=" + elapsedMillis
				+ " kinds=" + actionKindCounts;
	}
}
