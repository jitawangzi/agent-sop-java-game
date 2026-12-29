package io.agentsop.zerobug.spi;

import java.util.List;

/**
 * 持久化编解码与第 k 切点穷举故障注入 SPI。
 * 供故障切点穷举验证与历史存档二进制兼容语料库引擎消费，不耦合具体序列化框架。
 */
public interface PersistenceAndFaultSpi {

	/**
	 * 将指定实体的持久化状态编码为二进制快照字节数组。
	 *
	 * @param entityId 目标实体 ID
	 * @return 二进制快照字节数组
	 */
	byte[] encodeSnapshot(long entityId);

	/**
	 * 对当前或历史版本二进制快照执行冷反序列化并校验可读性与语义完整性。
	 *
	 * @param entityId 目标实体 ID
	 * @param rawBytes 二进制快照字节数组
	 */
	void decodeAndVerifySnapshot(long entityId, byte[] rawBytes);

	/**
	 * 零故障探测运行目标场景，统计链路经过的副作用故障切点总数。
	 *
	 * @param scenario 待探测的业务场景动作
	 * @return 链路经过的切点总数
	 */
	int recordFaultCutPoints(Runnable scenario);

	/**
	 * 仅在第 {@code cutPointIndex} 个切点注入指定类型的故障并执行目标场景。
	 *
	 * @param cutPointIndex 目标故障切点序号（1-based）
	 * @param faultKind 故障类型标识（如 TIMEOUT、COMMITTED_BUT_TIMEOUT、POWER_LOSS）
	 * @param scenario 待执行的业务场景动作
	 */
	void runWithFaultAt(int cutPointIndex, String faultKind, Runnable scenario);

	/**
	 * 返回最近一次 {@link #recordFaultCutPoints(Runnable)} 录制的切点名称列表（可选覆盖，默认返回空列表）。
	 *
	 * @return 切点名称不可变列表
	 */
	default List<String> lastRecordedCutPointLabels() {
		return List.of();
	}
}
