package io.agentsop.zerobug.stateful;

/**
 * 单步执行记录（用于反例追踪与格式化输出）。
 */
public record RecordedStep(
		int stepIndex,
		String actionName,
		ActionKind kind,
		String description,
		String outcomeSummary,
		String modelSnapshotSummary) {

	public String formatLine() {
		return "#" + stepIndex + " [" + kind + "] " + actionName + ": " + description
				+ " => " + outcomeSummary
				+ (modelSnapshotSummary == null || modelSnapshotSummary.isEmpty() ? "" : " | model=" + modelSnapshotSummary);
	}
}
