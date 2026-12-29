package io.agentsop.zerobug.spi;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Path;
import java.util.List;
import java.util.Objects;

import com.fasterxml.jackson.annotation.JsonIgnoreProperties;
import com.fasterxml.jackson.databind.ObjectMapper;

/**
 * 宿主字节码语义声明配置模型（{@code host-semantics.json}）。
 * 彻底解耦通用静态架构守卫与内存热变异引擎对宿主私有基类、扣费方法、时钟工具与线程包装类的硬编码依赖。
 */
@JsonIgnoreProperties(ignoreUnknown = true)
public record DomainBytecodeSemantics(
		String schemaVersion,
		String hostProject,
		List<String> scanModules,
		String exemptAnnotationDescriptor,
		String playerModuleBaseInternalName,
		List<String> standaloneEntityInterfaceInternalNames,
		List<String> handlerBaseInternalNames,
		List<MethodMatcher> costDeductMethodMatchers,
		List<MethodMatcher> rewardGrantMethodMatchers,
		List<MethodMatcher> guardFailMethodMatchers,
		List<MethodMatcher> persistenceAndResetMethodMatchers,
		List<MethodMatcher> forbiddenClockCalls,
		List<MethodMatcher> forbiddenWildThreadCalls,
		List<String> allowedClockOwnerPackages,
		List<String> allowedThreadOwnerPackages) {

	private static final ObjectMapper MAPPER = new ObjectMapper();

	public DomainBytecodeSemantics {
		schemaVersion = schemaVersion == null ? "1.0" : schemaVersion;
		hostProject = hostProject == null ? "UNKNOWN" : hostProject;
		scanModules = scanModules == null ? List.of() : List.copyOf(scanModules);
		exemptAnnotationDescriptor = exemptAnnotationDescriptor == null ? "" : exemptAnnotationDescriptor;
		playerModuleBaseInternalName = playerModuleBaseInternalName == null ? "" : playerModuleBaseInternalName;
		standaloneEntityInterfaceInternalNames = standaloneEntityInterfaceInternalNames == null
				? List.of() : List.copyOf(standaloneEntityInterfaceInternalNames);
		handlerBaseInternalNames = handlerBaseInternalNames == null ? List.of() : List.copyOf(handlerBaseInternalNames);
		costDeductMethodMatchers = costDeductMethodMatchers == null ? List.of() : List.copyOf(costDeductMethodMatchers);
		rewardGrantMethodMatchers = rewardGrantMethodMatchers == null ? List.of() : List.copyOf(rewardGrantMethodMatchers);
		guardFailMethodMatchers = guardFailMethodMatchers == null ? List.of() : List.copyOf(guardFailMethodMatchers);
		persistenceAndResetMethodMatchers = persistenceAndResetMethodMatchers == null
				? List.of() : List.copyOf(persistenceAndResetMethodMatchers);
		forbiddenClockCalls = forbiddenClockCalls == null ? List.of() : List.copyOf(forbiddenClockCalls);
		forbiddenWildThreadCalls = forbiddenWildThreadCalls == null ? List.of() : List.copyOf(forbiddenWildThreadCalls);
		allowedClockOwnerPackages = allowedClockOwnerPackages == null ? List.of() : List.copyOf(allowedClockOwnerPackages);
		allowedThreadOwnerPackages = allowedThreadOwnerPackages == null ? List.of() : List.copyOf(allowedThreadOwnerPackages);
	}

	/**
	 * 方法调用字节码匹配规则（支持精确 {@code owner} 或后缀 {@code ownerSuffix} 匹配）。
	 *
	 * @param owner 精确 JVM 内部类名（如 {@code java/lang/System}），可为 null
	 * @param ownerSuffix 类名后缀（如 {@code ResourceService}），可为 null
	 * @param methodNames 目标方法名集合
	 */
	@JsonIgnoreProperties(ignoreUnknown = true)
	public record MethodMatcher(String owner, String ownerSuffix, List<String> methodNames) {

		public MethodMatcher {
			methodNames = methodNames == null ? List.of() : List.copyOf(methodNames);
		}

		/**
		 * 判定给定字节码调用目标是否命中本匹配规则。
		 *
		 * @param ownerInternalName 被调方 JVM 内部名
		 * @param methodName 被调方方法名
		 * @return 命中返回 true
		 */
		public boolean matches(String ownerInternalName, String methodName) {
			if (ownerInternalName == null || methodName == null || !methodNames.contains(methodName)) {
				return false;
			}
			if (owner != null && !owner.isBlank()) {
				return owner.equals(ownerInternalName);
			}
			if (ownerSuffix != null && !ownerSuffix.isBlank()) {
				return ownerInternalName.endsWith(ownerSuffix);
			}
			return false;
		}
	}

	/**
	 * 从本地 JSON 文件加载宿主字节码语义声明。
	 *
	 * @param jsonPath JSON 文件路径
	 * @return 解析后的语义模型
	 * @throws IOException 文件读取或 JSON 解析失败时抛出
	 */
	public static DomainBytecodeSemantics loadFromFile(Path jsonPath) throws IOException {
		Objects.requireNonNull(jsonPath, "jsonPath 不允许为 null");
		return MAPPER.readValue(jsonPath.toFile(), DomainBytecodeSemantics.class);
	}

	/**
	 * 从类路径或输入流加载宿主字节码语义声明。
	 *
	 * @param inputStream JSON 输入流
	 * @return 解析后的语义模型
	 * @throws IOException 读取或解析失败时抛出
	 */
	public static DomainBytecodeSemantics loadFromStream(InputStream inputStream) throws IOException {
		Objects.requireNonNull(inputStream, "inputStream 不允许为 null");
		return MAPPER.readValue(inputStream, DomainBytecodeSemantics.class);
	}

	/**
	 * 判断指定类是否位于允许调用原始时钟的白名单包/类前缀下。
	 *
	 * @param ownerInternalName 待检查类的 JVM 内部名
	 * @return 命中白名单返回 true
	 */
	public boolean isClockOwnerAllowed(String ownerInternalName) {
		return matchesPrefix(ownerInternalName, allowedClockOwnerPackages);
	}

	/**
	 * 判断指定类是否位于允许直接创建线程的白名单包/类前缀下。
	 *
	 * @param ownerInternalName 待检查类的 JVM 内部名
	 * @return 命中白名单返回 true
	 */
	public boolean isThreadOwnerAllowed(String ownerInternalName) {
		return matchesPrefix(ownerInternalName, allowedThreadOwnerPackages);
	}

	/**
	 * 判断给定调用是否命中任意匹配器列表。
	 *
	 * @param matchers 匹配器列表
	 * @param ownerInternalName 被调方 JVM 内部名
	 * @param methodName 被调方方法名
	 * @return 命中返回 true
	 */
	public static boolean matchesAny(List<MethodMatcher> matchers, String ownerInternalName, String methodName) {
		for (MethodMatcher matcher : matchers) {
			if (matcher.matches(ownerInternalName, methodName)) {
				return true;
			}
		}
		return false;
	}

	private static boolean matchesPrefix(String ownerInternalName, List<String> allowedPrefixes) {
		if (ownerInternalName == null) {
			return false;
		}
		for (String prefix : allowedPrefixes) {
			if (prefix != null && !prefix.isBlank() && ownerInternalName.startsWith(prefix)) {
				return true;
			}
		}
		return false;
	}
}
