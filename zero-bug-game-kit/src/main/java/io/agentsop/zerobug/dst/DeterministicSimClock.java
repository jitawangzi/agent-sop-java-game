package io.agentsop.zerobug.dst;

import java.util.concurrent.atomic.AtomicLong;

/**
 * 单调推进的确定性仿真虚拟时钟（严格脱离物理墙钟）。
 */
public final class DeterministicSimClock {

	private final AtomicLong currentMillis;

	public DeterministicSimClock(long initialEpochMillis) {
		this.currentMillis = new AtomicLong(initialEpochMillis);
	}

	public long nowMillis() {
		return currentMillis.get();
	}

	public long advanceTo(long targetMillis) {
		long prev = currentMillis.get();
		if (targetMillis < prev) {
			throw new IllegalArgumentException(
					"确定性仿真时钟严禁倒流: current=" + prev + ", target=" + targetMillis);
		}
		currentMillis.set(targetMillis);
		return targetMillis;
	}

	public long advanceBy(long deltaMillis) {
		if (deltaMillis < 0L) {
			throw new IllegalArgumentException("deltaMillis 不能为负数: " + deltaMillis);
		}
		return currentMillis.addAndGet(deltaMillis);
	}
}
