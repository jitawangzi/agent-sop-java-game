package io.agentsop.zerobug.dst;

import java.util.ArrayList;
import java.util.List;

/**
 * 确定性仿真事件轨迹录制器，用于复现回放与哈希签名比对。
 */
public final class SimTraceRecorder {

	private final List<SimTraceEvent> events = new ArrayList<>();

	public void record(long seq, long virtualTimeMillis, String label, String detail) {
		events.add(new SimTraceEvent(seq, virtualTimeMillis, label == null ? "" : label, detail == null ? "" : detail));
	}

	public List<SimTraceEvent> snapshot() {
		return List.copyOf(events);
	}

	public int size() {
		return events.size();
	}

	public void clear() {
		events.clear();
	}
}
