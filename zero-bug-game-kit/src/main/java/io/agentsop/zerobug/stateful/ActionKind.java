package io.agentsop.zerobug.stateful;

/**
 * 有状态属性测试动作类别枚举。
 */
public enum ActionKind {
	BUSINESS,
	EVIL_TIME_MIDNIGHT,
	EVIL_TIME_DAY5,
	EVIL_TIME_BOUNDARY_MILLIS,
	EVIL_COLD_RELOAD,
	EVIL_RELOGIN,
	EVIL_REPLAY_LAST_PROTOCOL,
	EVIL_CUSTOM
}
