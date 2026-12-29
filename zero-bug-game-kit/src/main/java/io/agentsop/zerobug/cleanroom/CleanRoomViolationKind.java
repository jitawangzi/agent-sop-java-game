package io.agentsop.zerobug.cleanroom;

/**
 * 双盲净室契约测试源码违规类型枚举。
 */
public enum CleanRoomViolationKind {
	PARSE_ERROR,
	FORBIDDEN_WHITEBOX_IMPORT,
	FORBIDDEN_REFLECTION_OR_BACKDOOR,
	EMPTY_OR_SHELL_TEST,
	SWALLOWED_ASSERTION_ERROR
}
