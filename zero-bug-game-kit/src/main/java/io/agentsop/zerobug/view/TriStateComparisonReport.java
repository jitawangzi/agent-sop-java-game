package io.agentsop.zerobug.view;

/**
 * 客户端三态视图全等核验通过报告。
 *
 * @param entityId 被核验的实体 ID
 * @param stepsFolded 截至本次核验已通过预言机增量折叠的协议步数
 * @param viewA 客户端增量折叠视图 View A
 * @param viewB 内存态断线重登全量视图 View B
 * @param viewC 真实持久化冷重载全量视图 View C
 * @param <TView> 规范化客户端视图类型
 */
public record TriStateComparisonReport<TView>(
		long entityId,
		int stepsFolded,
		TView viewA,
		TView viewB,
		TView viewC) {
}
