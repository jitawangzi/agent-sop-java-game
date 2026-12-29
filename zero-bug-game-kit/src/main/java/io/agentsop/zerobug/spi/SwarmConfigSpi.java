package io.agentsop.zerobug.spi;

import java.util.Map;

/**
 * Swarm 配置极小化变异 SPI。
 * 供配置极小化压榨引擎动态缩小限购上限、背包容量或冷却窗口，以加速逼出边界缺陷。
 */
public interface SwarmConfigSpi {

	/**
	 * 按给定随机种子与覆盖参数临时缩小运行期内存配置上限。
	 * 返回的 {@link AutoCloseable} 必须在 {@code finally} 块中无条件关闭，以无损还原原始内存配表。
	 *
	 * @param seed 确定性随机种子
	 * @param overrides 显式指定的配置键到极小上限值映射
	 * @return 用于还原原始配置的受控资源句柄
	 */
	AutoCloseable applyMinimalLimits(long seed, Map<String, Integer> overrides);
}
