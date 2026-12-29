package io.agentsop.zerobug.spi;

import java.util.ArrayDeque;
import java.util.Collections;
import java.util.IdentityHashMap;
import java.util.Set;

/**
 * 第 k 副作用切点受控故障注入异常。
 * 由 {@link PersistenceAndFaultSpi} 实现类在精确命中目标切点时抛出，
 * 供穷举故障循环引擎区分“预期受控切点故障”与“业务层非预期缺陷异常”。
 */
public final class InjectedCutPointFaultException extends RuntimeException {

	private static final long serialVersionUID = 1L;

	private final int cutPointIndex;
	private final String cutPointLabel;
	private final String faultKind;

	/**
	 * 构造切点注入异常。
	 *
	 * @param cutPointIndex 命中的切点序号（1-based）
	 * @param cutPointLabel 切点名称标签
	 * @param faultKind 注入故障类型
	 */
	public InjectedCutPointFaultException(int cutPointIndex, String cutPointLabel, String faultKind) {
		super("INJECTED_CUT_POINT_FAULT[" + cutPointIndex + ":" + cutPointLabel + "] kind=" + faultKind);
		this.cutPointIndex = cutPointIndex;
		this.cutPointLabel = cutPointLabel == null ? "" : cutPointLabel;
		this.faultKind = faultKind == null ? "" : faultKind;
	}

	public int cutPointIndex() {
		return cutPointIndex;
	}

	public String cutPointLabel() {
		return cutPointLabel;
	}

	public String faultKind() {
		return faultKind;
	}

	/**
	 * 在异常因果链及 suppressed 异常图中防环检索首个 {@link InjectedCutPointFaultException}。
	 *
	 * @param root 根异常
	 * @return 命中的切点注入异常，未命中返回 null
	 */
	public static InjectedCutPointFaultException findInChain(Throwable root) {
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
			if (cur instanceof InjectedCutPointFaultException injected) {
				return injected;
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
}
