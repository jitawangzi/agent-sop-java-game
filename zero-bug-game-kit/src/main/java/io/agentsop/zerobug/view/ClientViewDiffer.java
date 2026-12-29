package io.agentsop.zerobug.view;

import java.lang.reflect.Array;
import java.lang.reflect.Method;
import java.lang.reflect.RecordComponent;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.Set;

import com.google.protobuf.Descriptors;
import com.google.protobuf.Message;

/**
 * 客户端视图结构化差分比较器接口。
 * 对比两份规范化客户端视图并产出可读的确定性路径差异清单；空列表表示两份视图在语义上完全等价。
 *
 * @param <TView> 规范化客户端视图类型
 */
@FunctionalInterface
public interface ClientViewDiffer<TView> {

	/**
	 * 计算预期视图与实际视图之间的结构化差异列表。
	 *
	 * @param expected 预期视图
	 * @param actual 实际视图
	 * @return 确定性排序的差异描述列表；完全一致时返回空列表
	 */
	List<String> diff(TView expected, TView actual);

	/**
	 * 获取内置通用结构化视图差分器实例。
	 *
	 * @param <T> 视图类型
	 * @return 默认结构化差分器
	 */
	static <T> ClientViewDiffer<T> structuralDefault() {
		return new DefaultStructuralViewDiffer<>();
	}

	/**
	 * 内置默认结构化视图差分器。
	 * 支持 Java {@code record}、{@link Map}、{@link List}、{@link Set}、数组与标准 Protobuf {@link Message}，
	 * 并具备祖先链环检测与最大比较深度熔断保护。
	 *
	 * @param <TView> 视图类型
	 */
	final class DefaultStructuralViewDiffer<TView> implements ClientViewDiffer<TView> {

		private static final System.Logger SYSTEM_LOG =
				System.getLogger(DefaultStructuralViewDiffer.class.getName());
		/** 结构递归比较允许的最大嵌套深度，防止极端嵌套结构引发栈溢出 */
		public static final int MAX_DIFF_DEPTH = 32;

		@Override
		public List<String> diff(TView expected, TView actual) {
			List<String> diffs = new ArrayList<>();
			IdentityHashMap<Object, Integer> expectedAncestors = new IdentityHashMap<>();
			IdentityHashMap<Object, Integer> actualAncestors = new IdentityHashMap<>();
			diffNode("", expected, actual, 0, expectedAncestors, actualAncestors, diffs);
			return diffs;
		}

		private static void diffNode(
				String path,
				Object expected,
				Object actual,
				int depth,
				IdentityHashMap<Object, Integer> expectedAncestors,
				IdentityHashMap<Object, Integer> actualAncestors,
				List<String> diffs) {
			if (expected == actual) {
				return;
			}
			String displayPath = path.isEmpty() ? "<root>" : path;
			if (expected == null || actual == null) {
				diffs.add(displayPath + ": expected=" + summarizeValue(expected)
						+ ", actual=" + summarizeValue(actual));
				return;
			}
			if (depth > MAX_DIFF_DEPTH) {
				diffs.add(displayPath + ".<maxDepth>: 达到最大比较深度 " + MAX_DIFF_DEPTH);
				return;
			}

			if (expected instanceof Map<?, ?> expMap && actual instanceof Map<?, ?> actMap) {
				if (recordCycleIfPresent(displayPath, expected, actual, expectedAncestors, actualAncestors, diffs)) {
					return;
				}
				expectedAncestors.put(expected, depth);
				actualAncestors.put(actual, depth);
				try {
					diffMaps(path, expMap, actMap, depth, expectedAncestors, actualAncestors, diffs);
				} finally {
					expectedAncestors.remove(expected);
					actualAncestors.remove(actual);
				}
				return;
			}

			if (expected instanceof List<?> expList && actual instanceof List<?> actList) {
				if (recordCycleIfPresent(displayPath, expected, actual, expectedAncestors, actualAncestors, diffs)) {
					return;
				}
				expectedAncestors.put(expected, depth);
				actualAncestors.put(actual, depth);
				try {
					diffLists(path, expList, actList, depth, expectedAncestors, actualAncestors, diffs);
				} finally {
					expectedAncestors.remove(expected);
					actualAncestors.remove(actual);
				}
				return;
			}

			if (expected instanceof Set<?> expSet && actual instanceof Set<?> actSet) {
				if (recordCycleIfPresent(displayPath, expected, actual, expectedAncestors, actualAncestors, diffs)) {
					return;
				}
				expectedAncestors.put(expected, depth);
				actualAncestors.put(actual, depth);
				try {
					diffSets(path, expSet, actSet, diffs);
				} finally {
					expectedAncestors.remove(expected);
					actualAncestors.remove(actual);
				}
				return;
			}

			if (expected instanceof Message expMsg && actual instanceof Message actMsg) {
				if (recordCycleIfPresent(displayPath, expected, actual, expectedAncestors, actualAncestors, diffs)) {
					return;
				}
				expectedAncestors.put(expected, depth);
				actualAncestors.put(actual, depth);
				try {
					diffMessages(path, expMsg, actMsg, depth, expectedAncestors, actualAncestors, diffs);
				} finally {
					expectedAncestors.remove(expected);
					actualAncestors.remove(actual);
				}
				return;
			}

			if (expected.getClass().isArray() && actual.getClass().isArray()) {
				if (!expected.getClass().getComponentType().equals(actual.getClass().getComponentType())) {
					diffs.add(displayPath + ": expectedArrayType=" + expected.getClass().getComponentType().getName()
							+ "[], actualArrayType=" + actual.getClass().getComponentType().getName() + "[]");
					return;
				}
				if (recordCycleIfPresent(displayPath, expected, actual, expectedAncestors, actualAncestors, diffs)) {
					return;
				}
				expectedAncestors.put(expected, depth);
				actualAncestors.put(actual, depth);
				try {
					diffArrays(path, expected, actual, depth, expectedAncestors, actualAncestors, diffs);
				} finally {
					expectedAncestors.remove(expected);
					actualAncestors.remove(actual);
				}
				return;
			}

			if (expected.getClass().isRecord() && expected.getClass().equals(actual.getClass())) {
				if (recordCycleIfPresent(displayPath, expected, actual, expectedAncestors, actualAncestors, diffs)) {
					return;
				}
				expectedAncestors.put(expected, depth);
				actualAncestors.put(actual, depth);
				try {
					diffRecords(path, expected, actual, depth, expectedAncestors, actualAncestors, diffs);
				} finally {
					expectedAncestors.remove(expected);
					actualAncestors.remove(actual);
				}
				return;
			}

			if (!Objects.equals(expected, actual)) {
				diffs.add(displayPath + ": expected=" + summarizeValue(expected)
						+ ", actual=" + summarizeValue(actual));
			}
		}

		private static boolean recordCycleIfPresent(
				String displayPath,
				Object expected,
				Object actual,
				IdentityHashMap<Object, Integer> expectedAncestors,
				IdentityHashMap<Object, Integer> actualAncestors,
				List<String> diffs) {
			Integer expDepth = expectedAncestors.get(expected);
			Integer actDepth = actualAncestors.get(actual);
			if (expDepth == null && actDepth == null) {
				return false;
			}
			if (!Objects.equals(expDepth, actDepth)) {
				diffs.add(displayPath + ": <circular> expectedCycleDepth=" + expDepth
						+ ", actualCycleDepth=" + actDepth);
			}
			return true;
		}

		private static void diffMaps(
				String path,
				Map<?, ?> expMap,
				Map<?, ?> actMap,
				int depth,
				IdentityHashMap<Object, Integer> expectedAncestors,
				IdentityHashMap<Object, Integer> actualAncestors,
				List<String> diffs) {
			Map<Object, Object> safeExp = copyToSafeMap(expMap);
			Map<Object, Object> safeAct = copyToSafeMap(actMap);

			Set<Object> unionKeys = new LinkedHashSet<>();
			unionKeys.addAll(safeExp.keySet());
			unionKeys.addAll(safeAct.keySet());
			List<Object> sortedKeys = new ArrayList<>(unionKeys);
			sortedKeys.sort(Comparator.comparing(DefaultStructuralViewDiffer::typedSortKey));

			for (Object key : sortedKeys) {
				String keyPath = appendBracketPath(path, formatTypedKey(key));
				boolean inExp = safeExp.containsKey(key);
				boolean inAct = safeAct.containsKey(key);
				if (!inExp) {
					diffs.add(keyPath + ": expected=<absent>, actual=" + summarizeValue(safeAct.get(key)));
				} else if (!inAct) {
					diffs.add(keyPath + ": expected=" + summarizeValue(safeExp.get(key)) + ", actual=<absent>");
				} else {
					diffNode(keyPath, safeExp.get(key), safeAct.get(key), depth + 1,
							expectedAncestors, actualAncestors, diffs);
				}
			}
		}

		private static Map<Object, Object> copyToSafeMap(Map<?, ?> source) {
			Map<Object, Object> copy = new LinkedHashMap<>(source.size());
			for (Map.Entry<?, ?> entry : source.entrySet()) {
				copy.put(entry.getKey(), entry.getValue());
			}
			return copy;
		}

		private static void diffLists(
				String path,
				List<?> expList,
				List<?> actList,
				int depth,
				IdentityHashMap<Object, Integer> expectedAncestors,
				IdentityHashMap<Object, Integer> actualAncestors,
				List<String> diffs) {
			int maxSize = Math.max(expList.size(), actList.size());
			for (int i = 0; i < maxSize; i++) {
				String idxPath = appendBracketPath(path, String.valueOf(i));
				if (i >= expList.size()) {
					diffs.add(idxPath + ": expected=<absent>, actual=" + summarizeValue(actList.get(i)));
				} else if (i >= actList.size()) {
					diffs.add(idxPath + ": expected=" + summarizeValue(expList.get(i)) + ", actual=<absent>");
				} else {
					diffNode(idxPath, expList.get(i), actList.get(i), depth + 1,
							expectedAncestors, actualAncestors, diffs);
				}
			}
		}

		private static void diffSets(String path, Set<?> expSet, Set<?> actSet, List<String> diffs) {
			Set<Object> safeExp = new HashSet<>(expSet);
			Set<Object> safeAct = new HashSet<>(actSet);

			List<Object> missing = new ArrayList<>();
			for (Object item : safeExp) {
				if (!safeAct.contains(item)) {
					missing.add(item);
				}
			}
			List<Object> extra = new ArrayList<>();
			for (Object item : safeAct) {
				if (!safeExp.contains(item)) {
					extra.add(item);
				}
			}
			missing.sort(Comparator.comparing(DefaultStructuralViewDiffer::typedSortKey));
			extra.sort(Comparator.comparing(DefaultStructuralViewDiffer::typedSortKey));

			for (Object item : missing) {
				diffs.add(appendBracketPath(path, formatTypedKey(item)) + ": expected=<present>, actual=<absent>");
			}
			for (Object item : extra) {
				diffs.add(appendBracketPath(path, formatTypedKey(item)) + ": expected=<absent>, actual=<present>");
			}
		}

		private static void diffArrays(
				String path,
				Object expArray,
				Object actArray,
				int depth,
				IdentityHashMap<Object, Integer> expectedAncestors,
				IdentityHashMap<Object, Integer> actualAncestors,
				List<String> diffs) {
			int expLen = Array.getLength(expArray);
			int actLen = Array.getLength(actArray);
			int maxLen = Math.max(expLen, actLen);
			for (int i = 0; i < maxLen; i++) {
				String idxPath = appendBracketPath(path, String.valueOf(i));
				if (i >= expLen) {
					diffs.add(idxPath + ": expected=<absent>, actual=" + summarizeValue(Array.get(actArray, i)));
				} else if (i >= actLen) {
					diffs.add(idxPath + ": expected=" + summarizeValue(Array.get(expArray, i)) + ", actual=<absent>");
				} else {
					diffNode(idxPath, Array.get(expArray, i), Array.get(actArray, i), depth + 1,
							expectedAncestors, actualAncestors, diffs);
				}
			}
		}

		private static void diffRecords(
				String path,
				Object expRecord,
				Object actRecord,
				int depth,
				IdentityHashMap<Object, Integer> expectedAncestors,
				IdentityHashMap<Object, Integer> actualAncestors,
				List<String> diffs) {
			RecordComponent[] components = expRecord.getClass().getRecordComponents();
			for (RecordComponent component : components) {
				String fieldPath = joinFieldPath(path, component.getName());
				Object expVal = readRecordComponent(expRecord, component);
				Object actVal = readRecordComponent(actRecord, component);
				diffNode(fieldPath, expVal, actVal, depth + 1, expectedAncestors, actualAncestors, diffs);
			}
		}

		private static Object readRecordComponent(Object target, RecordComponent component) {
			Method accessor = component.getAccessor();
			accessor.trySetAccessible();
			try {
				return accessor.invoke(target);
			} catch (ReflectiveOperationException e) {
				String message = "读取 record 视图组件失败: " + target.getClass().getName() + "#" + component.getName();
				SYSTEM_LOG.log(System.Logger.Level.WARNING, message, e);
				throw new IllegalStateException(message, e);
			}
		}

		private static void diffMessages(
				String path,
				Message expMsg,
				Message actMsg,
				int depth,
				IdentityHashMap<Object, Integer> expectedAncestors,
				IdentityHashMap<Object, Integer> actualAncestors,
				List<String> diffs) {
			Descriptors.Descriptor expDesc = expMsg.getDescriptorForType();
			Descriptors.Descriptor actDesc = actMsg.getDescriptorForType();
			if (!expDesc.getFullName().equals(actDesc.getFullName())) {
				String displayPath = path.isEmpty() ? "<root>" : path;
				diffs.add(displayPath + ": expectedMessage=" + expDesc.getFullName()
						+ ", actualMessage=" + actDesc.getFullName());
				return;
			}

			for (Descriptors.FieldDescriptor field : expDesc.getFields()) {
				String fieldPath = joinFieldPath(path, field.getName());
				if (field.isMapField()) {
					Map<Object, Object> expProtoMap = extractProtoMap(expMsg, field);
					Map<Object, Object> actProtoMap = extractProtoMap(actMsg, field);
					if (expProtoMap.isEmpty() && actProtoMap.isEmpty()) {
						continue;
					}
					if (depth >= MAX_DIFF_DEPTH) {
						diffs.add(fieldPath + ".<maxDepth>: 达到最大比较深度 " + MAX_DIFF_DEPTH);
						continue;
					}
					diffMaps(fieldPath, expProtoMap, actProtoMap, depth,
							expectedAncestors, actualAncestors, diffs);
				} else if (field.isRepeated()) {
					List<Object> expList = extractProtoRepeated(expMsg, field);
					List<Object> actList = extractProtoRepeated(actMsg, field);
					if (expList.isEmpty() && actList.isEmpty()) {
						continue;
					}
					if (depth >= MAX_DIFF_DEPTH) {
						diffs.add(fieldPath + ".<maxDepth>: 达到最大比较深度 " + MAX_DIFF_DEPTH);
						continue;
					}
					diffLists(fieldPath, expList, actList, depth,
							expectedAncestors, actualAncestors, diffs);
				} else if (field.getJavaType() == Descriptors.FieldDescriptor.JavaType.MESSAGE) {
					boolean expHas = expMsg.hasField(field);
					boolean actHas = actMsg.hasField(field);
					if (!expHas && !actHas) {
						continue;
					}
					if (!expHas) {
						diffs.add(fieldPath + ": expected=<absent>, actual=" + summarizeValue(actMsg.getField(field)));
					} else if (!actHas) {
						diffs.add(fieldPath + ": expected=" + summarizeValue(expMsg.getField(field)) + ", actual=<absent>");
					} else {
						diffNode(fieldPath, expMsg.getField(field), actMsg.getField(field), depth + 1,
								expectedAncestors, actualAncestors, diffs);
					}
				} else {
					if (hasExplicitScalarPresence(field) && expMsg.hasField(field) != actMsg.hasField(field)) {
						String expDisplay = expMsg.hasField(field) ? summarizeValue(expMsg.getField(field)) : "<absent>";
						String actDisplay = actMsg.hasField(field) ? summarizeValue(actMsg.getField(field)) : "<absent>";
						diffs.add(fieldPath + ": expected=" + expDisplay + ", actual=" + actDisplay);
						continue;
					}
					Object expVal = expMsg.getField(field);
					Object actVal = actMsg.getField(field);
					if (!Objects.equals(expVal, actVal)) {
						diffs.add(fieldPath + ": expected=" + summarizeValue(expVal)
								+ ", actual=" + summarizeValue(actVal));
					}
				}
			}
		}

		private static boolean hasExplicitScalarPresence(Descriptors.FieldDescriptor field) {
			return field.getContainingOneof() != null
					|| field.getFile().getSyntax() == Descriptors.FileDescriptor.Syntax.PROTO2;
		}

		private static Map<Object, Object> extractProtoMap(Message msg, Descriptors.FieldDescriptor mapField) {
			Descriptors.Descriptor entryDesc = mapField.getMessageType();
			Descriptors.FieldDescriptor keyField = entryDesc.findFieldByName("key");
			Descriptors.FieldDescriptor valField = entryDesc.findFieldByName("value");
			int count = msg.getRepeatedFieldCount(mapField);
			Map<Object, Object> result = new LinkedHashMap<>(count);
			for (int i = 0; i < count; i++) {
				Message entry = (Message) msg.getRepeatedField(mapField, i);
				result.put(entry.getField(keyField), entry.getField(valField));
			}
			return result;
		}

		private static List<Object> extractProtoRepeated(Message msg, Descriptors.FieldDescriptor field) {
			int count = msg.getRepeatedFieldCount(field);
			List<Object> list = new ArrayList<>(count);
			for (int i = 0; i < count; i++) {
				list.add(msg.getRepeatedField(field, i));
			}
			return list;
		}

		private static String typedSortKey(Object key) {
			return key == null ? "<null>" : key.getClass().getName() + ":" + safeScalarString(key);
		}

		private static String formatTypedKey(Object key) {
			return key == null ? "<null>" : key.getClass().getSimpleName() + ":" + safeScalarString(key);
		}

		private static String joinFieldPath(String parent, String fieldName) {
			return parent.isEmpty() ? fieldName : parent + "." + fieldName;
		}

		private static String appendBracketPath(String parent, String bracketInner) {
			return parent + "[" + bracketInner + "]";
		}

		private static String safeScalarString(Object value) {
			if (value instanceof Map<?, ?> map) {
				return "Map(size=" + map.size() + ",identity=" + System.identityHashCode(map) + ")";
			}
			if (value instanceof Collection<?> col) {
				return value.getClass().getSimpleName() + "(size=" + col.size()
						+ ",identity=" + System.identityHashCode(col) + ")";
			}
			if (value instanceof Message msg) {
				return msg.getDescriptorForType().getName() + "@" + System.identityHashCode(msg);
			}
			return String.valueOf(value);
		}

		private static String summarizeValue(Object value) {
			if (value == null) {
				return "null";
			}
			if (value instanceof Map<?, ?> map) {
				return "Map(size=" + map.size() + ")";
			}
			if (value instanceof List<?> list) {
				return "List(size=" + list.size() + ")";
			}
			if (value instanceof Set<?> set) {
				return "Set(size=" + set.size() + ")";
			}
			if (value instanceof Message msg) {
				return msg.getDescriptorForType().getName() + "(fields=" + msg.getAllFields().size() + ")";
			}
			if (value.getClass().isArray()) {
				return value.getClass().getComponentType().getSimpleName() + "[" + Array.getLength(value) + "]";
			}
			return String.valueOf(value);
		}
	}
}
