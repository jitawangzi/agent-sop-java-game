package io.agentsop.zerobug.stateful;

import java.util.Objects;

/**
 * 有状态属性测试发现反例并完成自动路径坍缩后抛出的断言错误。
 */
public final class StatefulPropertyAssertionError extends AssertionError {

	private static final long serialVersionUID = 1L;

	private final StatefulFailureReport report;

	public StatefulPropertyAssertionError(StatefulFailureReport report) {
		super(Objects.requireNonNull(report, "report").formatReport(), report.getRootCause());
		this.report = report;
	}

	public StatefulFailureReport getReport() {
		return report;
	}
}
