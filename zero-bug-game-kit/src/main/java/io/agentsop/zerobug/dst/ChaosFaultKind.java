package io.agentsop.zerobug.dst;

/**
 * 确定性故障注入类型枚举。
 */
public enum ChaosFaultKind {
	/** 请求超时且未在服务端落库 */
	TIMEOUT,
	/** 服务端已提交落库但回包丢失导致客户端收到超时（最易诱发重试双发） */
	COMMITTED_BUT_TIMEOUT,
	/** 进程断电/硬崩溃（内存瞬间归零，仅保留已刷盘数据） */
	POWER_LOSS,
	/** 网络丢包 */
	PACKET_DROP,
	/** 网络延迟乱序 */
	PACKET_REORDER
}
