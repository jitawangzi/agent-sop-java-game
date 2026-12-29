package io.agentsop.zerobug.dst;

/**
 * 确定性离散事件调度器最小抽象接口。
 * 供 {@link ActorEvictionCollisionHarness} 兼容内置 {@link DeterministicEventScheduler} 或宿主自定义多节点仿真集群调度器。
 */
public interface SimEventScheduler {

	/**
	 * 获取当前仿真根种子。
	 *
	 * @return 确定性种子
	 */
	long seed();

	/**
	 * 安排在虚拟时钟偏移 {@code delayMillis} 后执行指定任务。
	 *
	 * @param delayMillis 相对当前虚拟时钟的延迟毫秒数（>= 0）
	 * @param label 事件诊断标签
	 * @param task 待执行任务
	 * @return 单调事件序号
	 */
	long scheduleAfter(long delayMillis, String label, Runnable task);

	/**
	 * 排空当前调度器队列中的全部待执行事件。
	 *
	 * @return 实际执行的事件总数
	 */
	int drainAll();
}
