package io.agentsop.zerobug.stateful;

import java.util.Map;

/**
 * 极简影子参考模型接口（50~80 行纯内存数学规约，不依赖生产业务实现）。
 */
public interface ShadowModel {

	/**
	 * 返回当前模型的可观测规范化状态快照，用于与真实系统逐字段差分核对。
	 *
	 * @return 状态快照字典
	 */
	Map<String, Object> snapshotState();

	/**
	 * 响应跨自然日 00:00 恶魔动作的默认钩子。
	 *
	 * @param newEpochMillis 推进后的毫秒时间戳
	 */
	default void onCrossMidnight(long newEpochMillis) {
	}

	/**
	 * 响应跨凌晨 05:00 业务日切恶魔动作的默认钩子。
	 *
	 * @param newEpochMillis 推进后的毫秒时间戳
	 */
	default void onCrossDay5(long newEpochMillis) {
	}

	/**
	 * 响应任意虚拟时钟时间点推进的默认钩子。
	 *
	 * @param newEpochMillis 推进后的毫秒时间戳
	 */
	default void onClockMoved(long newEpochMillis) {
	}
}
