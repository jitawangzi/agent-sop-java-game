package io.agentsop.zerobug.cleanroom;

import java.util.List;
import java.util.Set;

/**
 * 双盲净室源码隔离策略配置。
 * 由宿主声明禁止白盒访问的业务实现包前缀及允许使用的合法契约测试包白名单。
 */
public record CleanRoomIsolationPolicy(
		List<String> forbiddenPackagePrefixes,
		List<String> allowedPackagePrefixes,
		Set<String> recognizedAssertionCalls) {

	public CleanRoomIsolationPolicy {
		forbiddenPackagePrefixes = forbiddenPackagePrefixes == null ? List.of() : List.copyOf(forbiddenPackagePrefixes);
		allowedPackagePrefixes = allowedPackagePrefixes == null ? List.of() : List.copyOf(allowedPackagePrefixes);
		recognizedAssertionCalls = recognizedAssertionCalls == null || recognizedAssertionCalls.isEmpty()
				? defaultAssertionCalls()
				: Set.copyOf(recognizedAssertionCalls);
	}

	public static Set<String> defaultAssertionCalls() {
		return Set.of(
				"assertEquals", "assertNotEquals", "assertTrue", "assertFalse",
				"assertNull", "assertNotNull", "assertThrows", "assertDoesNotThrow",
				"assertAll", "assertIterableEquals", "assertArrayEquals", "fail",
				"verifyTriStateEquivalence", "dispatchAndVerify", "assertEntityInvariants");
	}

	public boolean isForbiddenImport(String qualifiedName) {
		if (qualifiedName == null || qualifiedName.isBlank()) {
			return false;
		}
		for (String allowed : allowedPackagePrefixes) {
			if (!allowed.isBlank() && qualifiedName.startsWith(allowed)) {
				return false;
			}
		}
		for (String forbidden : forbiddenPackagePrefixes) {
			if (!forbidden.isBlank() && qualifiedName.startsWith(forbidden)) {
				return true;
			}
		}
		return false;
	}
}
