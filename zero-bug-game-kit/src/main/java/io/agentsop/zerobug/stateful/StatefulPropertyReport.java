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
	private final int trialsExecuted;
	private final int totalStepsExecuted;
	private final long elapsedMs;
	private final Map<ActionKind, Integer> actionKindCounts;
	private final Map<String, Integer> actionNameCounts;

	public StatefulPropertyReport(long masterSeed, int trialsExecuted, int totalStepsExecuted, long elapsedMs,
			Map<ActionKind, Integer> actionKindCounts, Map<String, Integer> actionNameCounts) {
		this.masterSeed = masterSeed;
		this.trialsExecuted = trialsExecuted;
		this.totalStepsExecuted = totalStepsExecuted;
		this.elapsedMs = elapsedMs;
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

	public int getTrialsExecuted() {
		return trialsExecuted;
	}

	public int getTriesExecuted() {
		return trialsExecuted;
	}

	public int getTotalStepsExecuted() {
		return totalStepsExecuted;
	}

	public long getElapsedMs() {
		return elapsedMs;
	}

	public long getElapsedMillis() {
		return elapsedMs;
	}

	public Map<ActionKind, Integer> getActionKindCounts() {
		return actionKindCounts;
	}

	public Map<String, Integer> getActionNameCounts() {
		return actionNameCounts;
	}

	public int getKindCount(ActionKind kind) {
		return actionKindCounts.getOrDefault(kind, 0);
	}

	public int getActionCount(String actionName) {
		return actionNameCounts.getOrDefault(actionName, 0);
	}

	public String formatSummary() {
		return String.format("[STATEFUL_PBT_PASS] masterSeed=%d trials=%d totalSteps=%d elapsedMs=%d kinds=%s",
				masterSeed, trialsExecuted, totalStepsExecuted, elapsedMs, actionKindCounts);
	}
}
