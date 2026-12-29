package io.agentsop.zerobug.view;

import com.google.protobuf.Message;

import io.agentsop.zerobug.spi.ProtocolDispatchResult;

/**
 * 客户端增量视图折叠函数接口。
 * 模拟前端收到单次协议响应与增量推送后的本地状态归并语义，从旧视图计算推进后的新 {@code View A}。
 *
 * @param <TView> 规范化客户端视图类型
 */
@FunctionalInterface
public interface ClientViewFolder<TView> {

	/**
	 * 基于当前本地视图、请求报文与服务端分发结果计算折叠后的最新本地视图。
	 *
	 * @param currentView 请求发出前的客户端本地视图
	 * @param requestMsgId 本次发送的请求协议号
	 * @param request 本次发送的请求 Protobuf 消息
	 * @param result 服务端返回的响应、错误码与增量推送快照
	 * @return 折叠后的客户端本地视图，不允许返回 null
	 */
	TView fold(TView currentView, int requestMsgId, Message request, ProtocolDispatchResult result);
}
