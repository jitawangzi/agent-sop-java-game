package io.agentsop.zerobug.dst;

/**
 * 确定性事件调度追踪记录。
 */
public record SimTraceEvent(
		long sequenceId,
		long virtualTimeMillis,
		String label,
		String detail) {
}
