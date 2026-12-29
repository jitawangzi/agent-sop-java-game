package io.agentsop.zerobug.core;

import java.util.ArrayDeque;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.Function;

/**
 * 零缺陷质量保障平台统一架构不变量违背错误。
 * 继承自 {@link AssertionError} 以防止被业务层的 {@code catch (Exception)} 静默吞没，
 * 并通过零耦合外部不变量分类器钩子兼容宿主自有架构不变量错误类型。
 */
public class QualityInvariantError extends AssertionError {

	private static final long serialVersionUID = 1L;

	public static final String CODE_MODULE_INVARIANT_VIOLATION = "MODULE_INVARIANT_VIOLATION";
	public static final String CODE_CLIENT_VIEW_TRI_STATE_MISMATCH = "CLIENT_VIEW_TRI_STATE_MISMATCH";
	public static final String CODE_EXPLOIT_INVARIANT_BREACHED = "EXPLOIT_INVARIANT_BREACHED";
	public static final String CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED = "EXHAUSTIVE_FAULT_RECONCILIATION_FAILED";
	public static final String CODE_ACTOR_EVICTION_INFLIGHT_CORRUPTION = "ACTOR_EVICTION_INFLIGHT_CORRUPTION";
	public static final String CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN = "SNAPSHOT_BACKWARD_COMPAT_BROKEN";

	/** 供宿主注册外部架构不变量错误识别器（如宿主生产代码抛出的自定义 AssertionError），零反射零业务耦合 */
	private static final CopyOnWriteArrayList<Function<Throwable, InvariantErrorInfo>> FOREIGN_CLASSIFIERS =
			new CopyOnWriteArrayList<>();

	/**
	 * 统一架构不变量错误元信息（兼容 {@link QualityInvariantError} 与宿主注册的外部不变量错误）。
	 */
	public record InvariantErrorInfo(
			String invariantCode,
			long entityId,
			String contextSummary,
			Throwable original) {
	}

	private final String invariantCode;
	private final long entityId;
	private final String contextSummary;

	public QualityInvariantError(String invariantCode, long entityId, String contextSummary) {
		this(invariantCode, entityId, contextSummary, null);
	}

	public QualityInvariantError(String invariantCode, long entityId, String contextSummary, Throwable cause) {
		super(formatMessage(invariantCode, entityId, contextSummary), cause);
		this.invariantCode = Objects.requireNonNull(invariantCode, "invariantCode 不允许为 null");
		this.entityId = entityId;
		this.contextSummary = contextSummary == null ? "" : contextSummary;
	}

	public String getInvariantCode() {
		return invariantCode;
	}

	public long getEntityId() {
		return entityId;
	}

	public String getContextSummary() {
		return contextSummary;
	}

	/**
	 * 注册外部不变量错误分类器（宿主适配器初始化时调用一次即可）。
	 *
	 * @param classifier 将宿主自定义不变量异常映射为 {@link InvariantErrorInfo} 的纯函数；不匹配返回 null
	 */
	public static void registerForeignClassifier(Function<Throwable, InvariantErrorInfo> classifier) {
		Objects.requireNonNull(classifier, "classifier 不允许为 null");
		FOREIGN_CLASSIFIERS.addIfAbsent(classifier);
	}

	/**
	 * 在异常因果链及 suppressed 异常图中防环检索首个 {@link QualityInvariantError}。
	 */
	public static QualityInvariantError findInChain(Throwable root) {
		if (root == null) {
			return null;
		}
		Set<Throwable> visited = Collections.newSetFromMap(new IdentityHashMap<>());
		ArrayDeque<Throwable> stack = new ArrayDeque<>();
		stack.push(root);
		while (!stack.isEmpty()) {
			Throwable cur = stack.pop();
			if (cur == null || !visited.add(cur)) {
				continue;
			}
			if (cur instanceof QualityInvariantError err) {
				return err;
			}
			if (cur.getCause() != null) {
				stack.push(cur.getCause());
			}
			for (Throwable sup : cur.getSuppressed()) {
				if (sup != null) {
					stack.push(sup);
				}
			}
		}
		return null;
	}

	/**
	 * 在异常因果链及 suppressed 异常图中防环检索首个不变量错误（优先匹配 {@link QualityInvariantError}，其次匹配已注册的外部不变量分类器）。
	 *
	 * @param root 根异常，可为 null
	 * @return 统一不变量错误元信息，未命中返回 null
	 */
	public static InvariantErrorInfo findAnyInvariantInChain(Throwable root) {
		if (root == null) {
			return null;
		}
		Set<Throwable> visited = Collections.newSetFromMap(new IdentityHashMap<>());
		ArrayDeque<Throwable> stack = new ArrayDeque<>();
		stack.push(root);
		while (!stack.isEmpty()) {
			Throwable cur = stack.pop();
			if (cur == null || !visited.add(cur)) {
				continue;
			}
			if (cur instanceof QualityInvariantError qie) {
				return new InvariantErrorInfo(qie.getInvariantCode(), qie.getEntityId(), qie.getContextSummary(), qie);
			}
			for (Function<Throwable, InvariantErrorInfo> classifier : FOREIGN_CLASSIFIERS) {
				InvariantErrorInfo info = classifier.apply(cur);
				if (info != null) {
					return info;
				}
			}
			if (cur.getCause() != null) {
				stack.push(cur.getCause());
			}
			for (Throwable sup : cur.getSuppressed()) {
				if (sup != null) {
					stack.push(sup);
				}
			}
		}
		return null;
	}

	/**
	 * 在异常因果链及 suppressed 异常图中防环检索致命 {@link VirtualMachineError}。
	 */
	public static VirtualMachineError findVirtualMachineErrorInChain(Throwable root) {
		if (root == null) {
			return null;
		}
		Set<Throwable> visited = Collections.newSetFromMap(new IdentityHashMap<>());
		ArrayDeque<Throwable> stack = new ArrayDeque<>();
		stack.push(root);
		while (!stack.isEmpty()) {
			Throwable cur = stack.pop();
			if (cur == null || !visited.add(cur)) {
				continue;
			}
			if (cur instanceof VirtualMachineError vme) {
				return vme;
			}
			if (cur.getCause() != null) {
				stack.push(cur.getCause());
			}
			for (Throwable sup : cur.getSuppressed()) {
				if (sup != null) {
					stack.push(sup);
				}
			}
		}
		return null;
	}

	private static String formatMessage(String invariantCode, long entityId, String contextSummary) {
		return "[" + invariantCode + "] entityId=" + entityId
				+ (contextSummary == null || contextSummary.isBlank() ? "" : " | " + contextSummary);
	}
}
