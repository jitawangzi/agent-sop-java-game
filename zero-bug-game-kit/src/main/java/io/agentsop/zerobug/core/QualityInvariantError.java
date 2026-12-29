package io.agentsop.zerobug.core;

import java.util.ArrayDeque;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Objects;
import java.util.Set;

/**
 * 零缺陷质量保障平台统一架构不变量违背错误。
 * 继承自 {@link AssertionError} 以防止被业务层的 {@code catch (Exception)} 静默吞没，
 * 并统一携带结构化不变量错误码、实体 ID 与诊断上下文摘要。
 */
public class QualityInvariantError extends AssertionError {

	private static final long serialVersionUID = 1L;

	/** 模块内生不变量违背标准码 */
	public static final String CODE_MODULE_INVARIANT_VIOLATION = "MODULE_INVARIANT_VIOLATION";
	/** 客户端三态视图（View A == View B == View C）不等标准码 */
	public static final String CODE_CLIENT_VIEW_TRI_STATE_MISMATCH = "CLIENT_VIEW_TRI_STATE_MISMATCH";
	/** 红队八大攻击向量击穿不变量标准码 */
	public static final String CODE_EXPLOIT_INVARIANT_BREACHED = "EXPLOIT_INVARIANT_BREACHED";
	/** 第 k 切点穷举故障对账失败标准码 */
	public static final String CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED = "EXHAUSTIVE_FAULT_RECONCILIATION_FAILED";
	/** 虚拟 Actor 驱逐与在途异步回调对撞污染标准码 */
	public static final String CODE_ACTOR_EVICTION_INFLIGHT_CORRUPTION = "ACTOR_EVICTION_INFLIGHT_CORRUPTION";
	/** 历史存档二进制/JSON 兼容语料库校验失败标准码 */
	public static final String CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN = "SNAPSHOT_BACKWARD_COMPAT_BROKEN";

	private final String invariantCode;
	private final long entityId;
	private final String contextSummary;

	/**
	 * 构造架构不变量违背错误。
	 *
	 * @param invariantCode 标准不变量错误码
	 * @param entityId 关联实体 ID（无明确实体时可传 0 或 -1）
	 * @param contextSummary 结构化诊断上下文摘要
	 */
	public QualityInvariantError(String invariantCode, long entityId, String contextSummary) {
		this(invariantCode, entityId, contextSummary, null);
	}

	/**
	 * 构造携带根因异常的架构不变量违背错误。
	 *
	 * @param invariantCode 标准不变量错误码
	 * @param entityId 关联实体 ID
	 * @param contextSummary 结构化诊断上下文摘要
	 * @param cause 根因异常，可为 null
	 */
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
	 * 在异常因果链及 suppressed 异常图中防环检索首个 {@link QualityInvariantError}。
	 *
	 * @param root 根异常，可为 null
	 * @return 命中的不变量错误，未命中时返回 null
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
	 * 在异常因果链及 suppressed 异常图中防环检索致命 {@link VirtualMachineError}。
	 *
	 * @param root 根异常，可为 null
	 * @return 命中的致命 JVM 错误，未命中时返回 null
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
