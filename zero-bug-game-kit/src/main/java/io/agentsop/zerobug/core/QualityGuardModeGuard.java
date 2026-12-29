package io.agentsop.zerobug.core;

import java.util.Locale;

/**
 * 生产与压测模式 Fail-Closed 安全守门接口。
 * 确保任何字节码热变异、故障注入与仿真守卫在生产或压测环境下零启动、零开销。
 */
@FunctionalInterface
public interface QualityGuardModeGuard {

	/** 默认运行模式系统属性名 */
	String PROP_SERVER_RUN_MODE = "server.run.mode";

	/**
	 * 校验当前运行环境是否允许执行质量验证/字节码变异引擎；不允许时直接抛出 {@link IllegalStateException}。
	 */
	void assertExecutionAllowed();

	/**
	 * 返回基于系统属性 {@code server.run.mode} 的默认 Fail-Closed 守门器：
	 * 只要检测到 {@code PRODUCTION} / {@code PROD} / {@code PRESSURE} 即立即拒绝启动。
	 *
	 * @return 默认运行模式守门器
	 */
	static QualityGuardModeGuard defaultSystemPropertyGuard() {
		return () -> {
			String mode = System.getProperty(PROP_SERVER_RUN_MODE, "TEST");
			if (mode == null) {
				return;
			}
			String upper = mode.trim().toUpperCase(Locale.ROOT);
			if ("PRODUCTION".equals(upper) || "PROD".equals(upper) || "PRESSURE".equals(upper)) {
				throw new IllegalStateException(
						"PRODUCTION_MODE_FORBIDDEN: 严禁在生产或压测模式下运行零缺陷质量守卫/变异引擎 runMode=" + upper);
			}
		};
	}
}
