package io.agentsop.zerobug.dst;

import java.util.Objects;
import java.util.PriorityQueue;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 零框架依赖的单线程确定性离散事件调度器（PriorityQueue 驱动虚拟时间推进）。
 * 同一 {@code (dueTimeMillis, seqId)} 按严格确定性全序出队，确保跨机器跨次运行事件顺序 100% 逐位一致。
 */
public final class DeterministicEventScheduler implements SimEventScheduler {

	private static final int DEFAULT_MAX_EVENTS_PER_DRAIN = 100_000;

	private final long seed;
	private final DeterministicSimClock clock;
	private final SimTraceRecorder traceRecorder;
	private final PriorityQueue<ScheduledEvent> queue = new PriorityQueue<>();
	private final AtomicLong seqGen = new AtomicLong(0L);
	private final int maxEventsPerDrain;

	public DeterministicEventScheduler(long seed, long initialEpochMillis) {
		this(seed, initialEpochMillis, DEFAULT_MAX_EVENTS_PER_DRAIN);
	}

	public DeterministicEventScheduler(long seed, long initialEpochMillis, int maxEventsPerDrain) {
		if (maxEventsPerDrain <= 0) {
			throw new IllegalArgumentException("maxEventsPerDrain 必须大于 0: " + maxEventsPerDrain);
		}
		this.seed = seed;
		this.clock = new DeterministicSimClock(initialEpochMillis);
		this.traceRecorder = new SimTraceRecorder();
		this.maxEventsPerDrain = maxEventsPerDrain;
	}

	public long seed() {
		return seed;
	}

	public DeterministicSimClock clock() {
		return clock;
	}

	public SimTraceRecorder traceRecorder() {
		return traceRecorder;
	}

	public long scheduleAfter(long delayMillis, String label, Runnable task) {
		if (delayMillis < 0L) {
			throw new IllegalArgumentException("delayMillis 不能为负数: " + delayMillis);
		}
		Objects.requireNonNull(task, "task 不允许为 null");
		long seq = seqGen.incrementAndGet();
		long dueTime = clock.nowMillis() + delayMillis;
		queue.add(new ScheduledEvent(dueTime, seq, label == null ? "EVENT_" + seq : label, task));
		return seq;
	}

	public int drainAll() {
		int executed = 0;
		while (!queue.isEmpty()) {
			if (executed >= maxEventsPerDrain) {
				throw new IllegalStateException(
						"DST_EVENT_LOOP_LIMIT_EXCEEDED: 超过单次排空最大事件上限 " + maxEventsPerDrain);
			}
			ScheduledEvent ev = queue.poll();
			clock.advanceTo(ev.dueTimeMillis);
			traceRecorder.record(ev.seqId, ev.dueTimeMillis, ev.label, "EXEC");
			ev.task.run();
			executed++;
		}
		return executed;
	}

	public int pendingCount() {
		return queue.size();
	}

	private record ScheduledEvent(long dueTimeMillis, long seqId, String label, Runnable task)
			implements Comparable<ScheduledEvent> {
		@Override
		public int compareTo(ScheduledEvent other) {
			int cmp = Long.compare(this.dueTimeMillis, other.dueTimeMillis);
			return cmp != 0 ? cmp : Long.compare(this.seqId, other.seqId);
		}
	}
}
