package io.agentsop.zerobug.stateful;

/**
 * 有状态属性测试动作分类枚举。
 * 区分业务协议动作与六类游戏服内置“环境恶魔动作”，用于覆盖统计与故障归因报告。
 */
public enum ActionKind {
	/** 正常/边界/非法参数的业务协议或模块操作 */
	BUSINESS,
	/** 推进虚拟时钟越过 00:00 自然日边界 */
	EVIL_ADVANCE_MIDNIGHT,
	/** 推进虚拟时钟越过 05:00 业务日边界 */
	EVIL_ADVANCE_DAY5,
	/** 推进虚拟时钟精准命中已注册的活动/礼包边界毫秒（T-1ms / T / T+1ms） */
	EVIL_ADVANCE_TIME_BOUNDARY,
	/** 触发真实刷盘快照并销毁重建内存实体实例 */
	EVIL_FLUSH_AND_COLD_RELOAD,
	/** 模拟断线重登 */
	EVIL_DISCONNECT_AND_RELOGIN,
	/** 连续重发最近一次捕获的业务协议请求 */
	EVIL_REPLAY_LAST_PROTOCOL;

	/**
	 * 判断当前动作是否属于内置环境恶魔动作。
	 *
	 * @return true 表示属于环境恶魔动作
	 */
	public boolean isEvilAction() {
		return this != BUSINESS;
	}
}
