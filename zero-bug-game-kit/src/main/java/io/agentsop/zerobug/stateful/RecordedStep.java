package io.agentsop.zerobug.stateful;

import java.util.ArrayList;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 单步已执行动作轨迹记录，用于故障反例报告与确定性重放诊断。
 */
public final class RecordedStep {

	private final int stepNumber;
	private final String actionName;
	private final ActionKind actionKind;
	private final String actionDescription;
	private final String outcomeSummary;
	private final Map<String, Object> modelSnapshotAfter;

	public RecordedStep(int stepNumber, String actionName, ActionKind actionKind,
			String actionDescription, String outcomeSummary,
			Map<String, Object> modelSnapshotAfter) {
		this.stepNumber = stepNumber;
		this.actionName = actionName != null ? actionName : "";
		this.actionKind = actionKind != null ? actionKind : ActionKind.BUSINESS;
		this.actionDescription = actionDescription != null ? actionDescription : "";
		this.outcomeSummary = outcomeSummary != null ? outcomeSummary : "";
		this.modelSnapshotAfter = modelSnapshotAfter != null
				? deepCopyUnmodifiableMap(modelSnapshotAfter)
				: Collections.emptyMap();
	}

	public int getStepNumber() {
		return stepNumber;
	}

	public String getActionName() {
		return actionName;
	}

	public ActionKind getActionKind() {
		return actionKind;
	}

	public String getActionDescription() {
		return actionDescription;
	}

	public String getOutcomeSummary() {
		return outcomeSummary;
	}

	public Map<String, Object> getModelSnapshotAfter() {
		return modelSnapshotAfter;
	}

	public String formatLine() {
		return String.format("[%02d][%s] %s -> %s", stepNumber, actionKind.name(), actionDescription, outcomeSummary);
	}

	/**
	 * 通用防环不可变深拷贝映射，供 {@link RecordedStep} 与 {@link ActionOutcome} 共用。
	 */
	public static Map<String, Object> deepCopyUnmodifiableMap(Map<String, Object> source) {
		if (source == null || source.isEmpty()) {
			return Collections.emptyMap();
		}
		return copyMapInternal(source, new IdentityHashMap<>());
	}

	@SuppressWarnings("unchecked")
	private static Map<String, Object> copyMapInternal(Map<?, ?> source, IdentityHashMap<Object, Object> visited) {
		if (visited.containsKey(source)) {
			return Collections.singletonMap("<cycle>", "<cycle>");
		}
		Map<String, Object> copy = new LinkedHashMap<>(source.size());
		visited.put(source, copy);
		for (Map.Entry<?, ?> entry : source.entrySet()) {
			String key = entry.getKey() == null ? null : String.valueOf(entry.getKey());
			copy.put(key, copyValueInternal(entry.getValue(), visited));
		}
		return Collections.unmodifiableMap(copy);
	}

	private static Object copyValueInternal(Object val, IdentityHashMap<Object, Object> visited) {
		if (val == null) {
			return null;
		}
		if (val instanceof Map<?, ?> m) {
			return copyMapInternal(m, visited);
		}
		if (val instanceof List<?> l) {
			if (visited.containsKey(l)) {
				return List.of("<cycle>");
			}
			List<Object> out = new ArrayList<>(l.size());
			visited.put(l, out);
			for (Object elem : l) {
				out.add(copyValueInternal(elem, visited));
			}
			return Collections.unmodifiableList(out);
		}
		if (val instanceof Set<?> s) {
			if (visited.containsKey(s)) {
				return Set.of("<cycle>");
			}
			Set<Object> out = new LinkedHashSet<>(s.size());
			visited.put(s, out);
			for (Object elem : s) {
				out.add(copyValueInternal(elem, visited));
			}
			return Collections.unmodifiableSet(out);
		}
		return val;
	}
}
