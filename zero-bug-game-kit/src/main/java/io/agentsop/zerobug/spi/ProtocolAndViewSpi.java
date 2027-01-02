package io.agentsop.zerobug.spi;

import java.util.List;

import com.google.protobuf.Message;

/**
 * 协议执行与三态视图采集 SPI。
 * 供客户端三态视图全等预言机及协议红队探测引擎驱动真实协议分发、重登内存视图采集、冷重载视图采集与内生不变量自检。
 *
 * @param <TView> 规范化客户端视图类型
 */
public interface ProtocolAndViewSpi<TView> {

	/**
	 * 向目标实体发送单条协议请求并捕获原始 Protobuf 响应与推送。
	 *
	 * @param entityId 目标实体 ID
	 * @param msgId 请求协议号
	 * @param request 请求 Protobuf 消息
	 * @return 协议分发观测结果
	 */
	ProtocolDispatchResult sendProtocol(long entityId, int msgId, Message request);

	/**
	 * 向目标实体并发连发相同协议请求并返回全部尝试的分发结果。
	 *
	 * @param entityId 目标实体 ID
	 * @param msgId 请求协议号
	 * @param request 请求 Protobuf 消息
	 * @param concurrency 并发请求数
	 * @return 与并发数等长的分发结果列表
	 */
	List<ProtocolDispatchResult> sendProtocolConcurrent(long entityId, int msgId, Message request, int concurrency);

	/**
	 * 声明当前宿主协议适配器是否支持跨不同实体的真并发批量齐发（用于 EXP-05 跨玩家共享实体 TOCTOU 探测）。
	 *
	 * @return {@code true} 表示已覆写 {@link #sendProtocolConcurrentAcrossEntities(List, int, Message)}
	 */
	default boolean supportsCrossEntityConcurrentDispatch() {
		return false;
	}

	/**
	 * 向多个不同实体发起同帧并发齐发请求并返回与 {@code entityIds} 顺序一一对应的分发结果。
	 * <p>
	 * 默认实现抛出 {@link UnsupportedOperationException}，仅要求需要跨玩家共享实体（公会/排行榜/跨服活动）
	 * 并发探测的宿主按需覆写，对现有实现保持 100% 向后兼容。
	 * </p>
	 *
	 * @param entityIds 参与并发齐射的目标实体 ID 列表（非空）
	 * @param msgId 请求协议号
	 * @param request 共享的不可变请求 Protobuf 消息
	 * @return 与 {@code entityIds} 等长的协议分发结果列表
	 */
	default List<ProtocolDispatchResult> sendProtocolConcurrentAcrossEntities(
			List<Long> entityIds,
			int msgId,
			Message request) {
		throw new UnsupportedOperationException(
				"CROSS_ENTITY_CONCURRENT_UNSUPPORTED: ProtocolAndViewSpi implementation does not support cross-entity concurrent dispatch");
	}

	/**
	 * 触发断线重登语义（仅基于当前在线内存态构建全量视图，不经持久化冷反序列化）并提取全量视图 View B。
	 *
	 * @param entityId 目标实体 ID
	 * @return 内存重登全量视图 View B
	 */
	TView captureReloginFullView(long entityId);

	/**
	 * 触发真实持久化序列化与冷反序列化重建全新实体实例，并基于新实例提取全量视图 View C。
	 *
	 * @param entityId 目标实体 ID
	 * @return 冷重载全量视图 View C
	 */
	TView coldReloadAndCaptureFullView(long entityId);

	/**
	 * 主动触发目标实体的全量模块内生不变量自检。
	 *
	 * @param entityId 目标实体 ID
	 */
	void assertEntityInvariants(long entityId);
}
