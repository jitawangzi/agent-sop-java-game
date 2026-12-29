package io.agentsop.zerobug.mutation;

import java.util.Objects;

/**
 * 单个变异体的反证执行结果。
 */
public record MutantOutcome(
		MutationPoint point,
		MutationStatus status,
		long durationMillis,
		String detail) {

	public MutantOutcome {
		Objects.requireNonNull(point, "point 不允许为 null");
		Objects.requireNonNull(status, "status 不允许为 null");
		detail = detail == null ? "" : detail;
	}
}
