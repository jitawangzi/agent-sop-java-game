package io.agentsop.zerobug.stateful;

import java.lang.reflect.Array;
import java.util.ArrayList;
import java.util.BitSet;
import java.util.Calendar;
import java.util.Collection;
import java.util.Collections;
import java.util.Date;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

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
	 * 通用防环不可变深拷贝映射，隔离嵌套集合、数组与常见可变 JDK 对象（Date/Calendar/BitSet/Atomic* 等）。
	 */
	public static Map<String, Object> deepCopyUnmodifiableMap(Map<String, Object> source) {
		if (source == null || source.isEmpty()) {
			return Collections.emptyMap();
		}
		return copyMapInternal(source, new IdentityHashMap<>());
	}

	private static Map<String, Object> copyMapInternal(Map<?, ?> source, IdentityHashMap<Object, Object> visited) {
		Object existing = visited.get(source);
		if (existing != null) {
			@SuppressWarnings("unchecked")
			Map<String, Object> cyclic = (Map<String, Object>) existing;
			return cyclic;
		}
		Map<String, Object> copy = new LinkedHashMap<>(source.size());
		Map<String, Object> unmodifiable = Collections.unmodifiableMap(copy);
		visited.put(source, unmodifiable);
		for (Map.Entry<?, ?> entry : source.entrySet()) {
			String key = entry.getKey() == null ? null : String.valueOf(entry.getKey());
			copy.put(key, copyValueInternal(entry.getValue(), visited));
		}
		return unmodifiable;
	}

	private static Object copyValueInternal(Object val, IdentityHashMap<Object, Object> visited) {
		if (val == null) {
			return null;
		}
		Object existing = visited.get(val);
		if (existing != null) {
			return existing;
		}
		if (val instanceof Map<?, ?> m) {
			return copyMapInternal(m, visited);
		}
		if (val instanceof Set<?> s) {
			Set<Object> copy = new LinkedHashSet<>(s.size());
			Set<Object> unmodifiable = Collections.unmodifiableSet(copy);
			visited.put(s, unmodifiable);
			for (Object elem : s) {
				copy.add(copyValueInternal(elem, visited));
			}
			return unmodifiable;
		}
		if (val instanceof Collection<?> col) {
			List<Object> copy = new ArrayList<>(col.size());
			List<Object> unmodifiable = Collections.unmodifiableList(copy);
			visited.put(col, unmodifiable);
			for (Object elem : col) {
				copy.add(copyValueInternal(elem, visited));
			}
			return unmodifiable;
		}
		if (val instanceof Date date) {
			return new Date(date.getTime());
		}
		if (val instanceof Calendar cal) {
			return cal.clone();
		}
		if (val instanceof BitSet bs) {
			return bs.clone();
		}
		if (val instanceof AtomicInteger ai) {
			return new AtomicInteger(ai.get());
		}
		if (val instanceof AtomicLong al) {
			return new AtomicLong(al.get());
		}
		if (val instanceof AtomicBoolean ab) {
			return new AtomicBoolean(ab.get());
		}
		if (val instanceof StringBuilder sb) {
			return new StringBuilder(sb);
		}
		if (val instanceof StringBuffer sb) {
			return new StringBuffer(sb);
		}
		Class<?> cls = val.getClass();
		if (cls.isArray()) {
			int len = Array.getLength(val);
			Object arrCopy = Array.newInstance(cls.getComponentType(), len);
			visited.put(val, arrCopy);
			for (int i = 0; i < len; i++) {
				Array.set(arrCopy, i, copyValueInternal(Array.get(val, i), visited));
			}
			return arrCopy;
		}
		return val;
	}
}
