package io.agentsop.zerobug.mutation;

/**
 * 变异反证探针接口：在原版字节码与变异体字节码上反复执行的目标契约测试。
 */
@FunctionalInterface
public interface VerificationProbe {

	/**
	 * 执行一次目标验证探针并返回执行统计。
	 *
	 * @return 探针执行结果
	 */
	ProbeExecutionResult execute();

	record ProbeExecutionResult(
			boolean passed,
			int executedCases,
			String failingCaseName,
			Throwable failureThrowable) {

		public static ProbeExecutionResult passed(int executedCases) {
			return new ProbeExecutionResult(true, executedCases, "", null);
		}

		public static ProbeExecutionResult failed(int executedCases, String failingCaseName, Throwable cause) {
			return new ProbeExecutionResult(false, executedCases, failingCaseName == null ? "" : failingCaseName, cause);
		}
	}
}
