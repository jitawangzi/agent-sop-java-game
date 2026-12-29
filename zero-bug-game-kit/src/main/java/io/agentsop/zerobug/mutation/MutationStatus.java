package io.agentsop.zerobug.mutation;

/**
 * 单个变异体执行裁决状态。
 */
public enum MutationStatus {
	/** 测试探针成功检出并杀死变异体 */
	KILLED,
	/** 变异体未被测试探针杀死（测试漏检风险） */
	SURVIVED,
	/** 变异体导致死循环超时（计作被动杀死） */
	TIMED_OUT
}
