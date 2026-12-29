package io.agentsop.zerobug.stateful;

import java.util.Map;

/**
 * 极简影子参考模型（Shadow Oracle）契约接口。
 * 业务测试仅需用最直白的 {@code Map} / 计数器 / 算术加减表达批准设计契约的数学语义（约 50~80 行）。
 */
public interface ShadowModel {

	/**
	 * 导出当前影子参考模型的确定性可观测状态快照（用于与真实系统全等校验）。
	 *
	 * @return 键值对状态快照
	 */
	Map<String, Object> snapshotState();

	/**
	 * 当内置恶魔动作推进了虚拟时钟时回调（不论是否同时触发刷新事件）。
	 */
	default void onClockAdvanced(long oldEpochMillis, long newEpochMillis,
			int oldNaturalDay, int newNaturalDay,
			int oldBusinessDay5, int newBusinessDay5) {
	}

	/**
	 * 当真实系统触发跨自然日刷新事件时回调。
	 */
	default void onNaturalDayRefreshed(int newNaturalDay) {
	}

	/**
	 * 当真实系统触发跨 05:00 业务日刷新事件时回调。
	 */
	default void onBusinessDay5Refreshed(int newBusinessDay5) {
	}

	/**
	 * 当真实系统执行了刷盘冷重载重建内存实例后回调。
	 */
	default void onColdReloaded() {
	}

	/**
	 * 当真实系统模拟断线重登时回调。
	 */
	default void onRelogin(int currentNaturalDay, int currentBusinessDay5,
			boolean naturalDayChanged, boolean businessDay5Changed) {
		if (naturalDayChanged) {
			onNaturalDayRefreshed(currentNaturalDay);
		}
		if (businessDay5Changed) {
			onBusinessDay5Refreshed(currentBusinessDay5);
		}
	}
}
