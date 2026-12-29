package io.agentsop.zerobug.arch;

import java.util.Objects;

/**
 * 单条静态字节码架构违规记录（用于棘轮基线比对与报错输出）。
 */
public record ArchViolation(
		GuardRuleId ruleId,
		String ownerClass,
		String memberName,
		String detail) {

	public ArchViolation {
		Objects.requireNonNull(ruleId, "ruleId 不允许为 null");
		Objects.requireNonNull(ownerClass, "ownerClass 不允许为 null");
		memberName = memberName == null ? "" : memberName;
		detail = detail == null ? "" : detail;
	}

	/**
	 * 返回稳定去重的违规指纹键（供棘轮基线文件持久化比对）。
	 *
	 * @return 稳定指纹键
	 */
	public String fingerprint() {
		return ruleId.code() + "|" + ownerClass + "#" + memberName + "|" + detail;
	}
}
