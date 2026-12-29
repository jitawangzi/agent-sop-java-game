package io.agentsop.zerobug.spi;

import java.util.List;

import com.google.protobuf.Message;

/**
 * 通用协议分发观测结果值对象。
 * 仅携带标准 Protobuf {@link Message} 响应与推送列表，不含任何宿主业务类型。
 *
 * @param requestMsgId 本次发送的请求协议号
 * @param errorCode 服务端返回的业务错误码，0 表示成功
 * @param response 配对的主响应 Protobuf 消息，无同步主响应时可为 null
 * @param pushes 按到达顺序捕获的增量推送 Protobuf 消息不可变列表
 */
public record ProtocolDispatchResult(
		int requestMsgId,
		int errorCode,
		Message response,
		List<Message> pushes) {

	/**
	 * 紧凑构造器：显式逐元素校验推送列表不允许含 {@code null}，并冻结为不可变快照。
	 *
	 * @throws IllegalArgumentException 当 {@code pushes} 中包含 {@code null} 元素时抛出
	 */
	public ProtocolDispatchResult {
		if (pushes == null) {
			pushes = List.of();
		} else {
			for (int i = 0; i < pushes.size(); i++) {
				if (pushes.get(i) == null) {
					throw new IllegalArgumentException(
							"ProtocolDispatchResult.pushes 不允许包含 null 元素，index=" + i);
				}
			}
			pushes = List.copyOf(pushes);
		}
	}
}
