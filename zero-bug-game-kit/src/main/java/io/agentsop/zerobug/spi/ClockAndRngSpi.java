package io.agentsop.zerobug.spi;

/**
 * 时钟与可控随机源 SPI。
 * 为通用验证引擎提供与具体业务宿主解耦的确定性虚拟时钟推进、固定时钟控制与随机种子重置能力。
 */
public interface ClockAndRngSpi {

	/**
	 * 获取当前虚拟时钟毫秒时间戳。
	 *
	 * @return 当前虚拟时间戳（毫秒）
	 */
	long nowMillis();

	/**
	 * 按指定增量推进虚拟时钟。
	 *
	 * @param deltaMillis 推进的毫秒增量
	 */
	void advanceMillis(long deltaMillis);

	/**
	 * 将虚拟时钟固定到指定毫秒时间戳，消除物理墙钟滴答抖动。
	 *
	 * @param epochMillis 目标固定时间戳（毫秒）
	 */
	void setFixedTimeMillis(long epochMillis);

	/**
	 * 卸载当前实例安装的固定虚拟时钟或重置时钟偏移，恢复默认时钟行为。
	 */
	void clearFixedTime();

	/**
	 * 重置确定性伪随机数生成器种子。
	 *
	 * @param seed 确定性随机种子
	 */
	void resetSeed(long seed);
}
