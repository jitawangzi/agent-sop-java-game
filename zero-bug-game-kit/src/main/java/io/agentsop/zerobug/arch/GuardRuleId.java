package io.agentsop.zerobug.arch;

/**
 * 静态字节码架构守卫规则枚举。
 */
public enum GuardRuleId {
	FORBIDDEN_RAW_CLOCK("ARCH-01", "禁止绕过统一虚拟时钟直接调用原生系统时钟"),
	FORBIDDEN_WILD_THREAD("ARCH-02", "禁止在业务代码中直接创建野生线程或非受管线程池"),
	STANDALONE_ENTITY_IN_MODULE("ARCH-03", "禁止在玩家聚合模块中声明独立实体字段"),
	TRANSIENT_FIELD_AUDIT("ARCH-04", "检测玩家模块中的瞬态字段声明");

	private final String code;
	private final String description;

	GuardRuleId(String code, String description) {
		this.code = code;
		this.description = description;
	}

	public String code() {
		return code;
	}

	public String description() {
		return description;
	}
}
