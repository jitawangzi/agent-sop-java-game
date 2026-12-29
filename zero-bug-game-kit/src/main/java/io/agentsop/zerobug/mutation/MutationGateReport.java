package io.agentsop.zerobug.mutation;

import java.util.List;

/**
 * 内存热变异门禁结构化汇总报告。
 */
public record MutationGateReport(
		int totalMutants,
		int killedMutants,
		int timedOutMutants,
		int survivedMutants,
		double killRatio,
		double minRequiredKillRatio,
		boolean restoredCleanly,
		List<MutantOutcome> outcomes) {

	public boolean meetsThreshold() {
		return totalMutants > 0 && restoredCleanly && killRatio >= minRequiredKillRatio;
	}
}
