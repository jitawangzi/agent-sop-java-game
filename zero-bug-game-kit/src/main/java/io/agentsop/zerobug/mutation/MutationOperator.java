package io.agentsop.zerobug.mutation;

/**
 * JDK 25 内存字节码热变异算子枚举。
 */
public enum MutationOperator {
	/** 边界条件差一变异（< <-> <=, > <-> >=） */
	BOUNDARY_CONDITION("边界条件差一变异"),
	/** 条件取反变异（== <-> !=） */
	NEGATE_CONDITION("相等条件取反变异"),
	/** 算术加减反转变异（+ <-> -） */
	MATH_OP_SWAP("加减算术反转变异"),
	/** 基于 DomainBytecodeSemantics 的扣费/重置/持久化调用移除（按栈帧精确弹栈防 VerifyError） */
	SEMANTIC_VOID_CALL_REMOVAL("语义关键副作用调用移除");

	private final String description;

	MutationOperator(String description) {
		this.description = description;
	}

	public String description() {
		return description;
	}
}
