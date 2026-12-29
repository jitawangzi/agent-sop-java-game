package io.agentsop.zerobug.mutation;

import java.util.Objects;

/**
 * 单个字节码变异位点描述。
 */
public record MutationPoint(
		String id,
		String ownerClass,
		String methodName,
		String methodDescriptor,
		int instructionIndex,
		MutationOperator operator,
		String description) {

	public MutationPoint {
		Objects.requireNonNull(id, "id 不允许为 null");
		Objects.requireNonNull(ownerClass, "ownerClass 不允许为 null");
		Objects.requireNonNull(methodName, "methodName 不允许为 null");
		Objects.requireNonNull(operator, "operator 不允许为 null");
	}
}
