package io.agentsop.zerobug.spi;

import java.util.concurrent.Callable;

/**
 * 单实体串行域与生命周期 SPI。
 * 抽象实体的邮箱串行执行作用域绑定与内存驱逐释放动作，供三态视图预言机与驱逐对撞引擎消费。
 */
public interface ActorScopeSpi {

	/**
	 * 在指定实体的串行执行作用域内执行给定动作并返回结果。
	 *
	 * @param entityId 目标实体 ID
	 * @param action 待执行的回调动作
	 * @param <T> 返回值类型
	 * @return 动作执行结果
	 * @throws Exception 动作执行过程中抛出的受检或非受检异常
	 */
	<T> T callInEntityScope(long entityId, Callable<T> action) throws Exception;

	/**
	 * 幂等驱逐指定实体的在线内存实例并清理关联运行态资源。
	 *
	 * @param entityId 目标实体 ID
	 */
	void evictEntity(long entityId);
}
