package io.agentsop.zerobug.cleanroom;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.Set;

import com.github.javaparser.JavaParser;
import com.github.javaparser.ParseResult;
import com.github.javaparser.ParserConfiguration;
import com.github.javaparser.ast.CompilationUnit;
import com.github.javaparser.ast.ImportDeclaration;
import com.github.javaparser.ast.body.MethodDeclaration;
import com.github.javaparser.ast.expr.AnnotationExpr;
import com.github.javaparser.ast.expr.MethodCallExpr;
import com.github.javaparser.ast.stmt.BlockStmt;
import com.github.javaparser.ast.stmt.CatchClause;
import com.github.javaparser.ast.stmt.ThrowStmt;
import com.github.javaparser.ast.type.ClassOrInterfaceType;

/**
 * 基于 JavaParser AST 的领域无关双盲净室隔离门禁验证器。
 * 拦截白盒实现包引用、反射/MethodHandles/Unsafe 后门、无有效断言空壳 {@code @Test} 及吞没 {@code AssertionError/Throwable}。
 */
public final class CleanRoomIsolationVerifier {

	private static final Set<String> FORBIDDEN_BACKDOOR_PREFIXES = Set.of(
			"java.lang.reflect.",
			"java.lang.invoke.",
			"java.lang.foreign.",
			"sun.misc.Unsafe",
			"jdk.internal.misc.Unsafe",
			"javax.script.");

	private static final Set<String> FORBIDDEN_REFLECTION_METHODS = Set.of(
			"forName", "loadClass", "defineClass",
			"getDeclaredField", "getDeclaredFields", "getField",
			"getDeclaredMethod", "getDeclaredMethods", "getMethod",
			"getDeclaredConstructor", "setAccessible", "trySetAccessible",
			"privateLookupIn", "findVarHandle", "unreflect");

	private static final Set<String> SWALLOW_DANGEROUS_TYPES = Set.of(
			"AssertionError", "Error", "Throwable",
			"java.lang.AssertionError", "java.lang.Error", "java.lang.Throwable");

	private final JavaParser parser;

	public CleanRoomIsolationVerifier() {
		ParserConfiguration cfg = new ParserConfiguration();
		cfg.setLanguageLevel(ParserConfiguration.LanguageLevel.JAVA_21);
		cfg.setPreprocessUnicodeEscapes(true);
		this.parser = new JavaParser(cfg);
	}

	/**
	 * 校验磁盘上的单个净室测试源码文件。
	 *
	 * @param javaFile Java 测试源码路径
	 * @param policy 隔离策略
	 * @return 违规清单（为空表示通过）
	 * @throws IOException 读取源码失败时抛出
	 */
	public List<CleanRoomViolation> verifyFile(Path javaFile, CleanRoomIsolationPolicy policy) throws IOException {
		Objects.requireNonNull(javaFile, "javaFile 不允许为 null");
		String content = Files.readString(javaFile, StandardCharsets.UTF_8);
		return verifySource(javaFile.getFileName().toString(), content, policy);
	}

	/**
	 * 校验给定源码字符串是否遵守双盲净室隔离规则。
	 *
	 * @param fileName 文件名（用于错误定位）
	 * @param source Java 源码内容
	 * @param policy 隔离策略
	 * @return 违规清单（为空表示通过）
	 */
	public List<CleanRoomViolation> verifySource(String fileName, String source, CleanRoomIsolationPolicy policy) {
		Objects.requireNonNull(source, "source 不允许为 null");
		Objects.requireNonNull(policy, "policy 不允许为 null");
		String cleanSource = source.startsWith("\uFEFF") ? source.substring(1) : source;
		List<CleanRoomViolation> violations = new ArrayList<>();

		ParseResult<CompilationUnit> parseResult = parser.parse(cleanSource);
		if (!parseResult.isSuccessful() || parseResult.getResult().isEmpty()) {
			violations.add(new CleanRoomViolation(
					CleanRoomViolationKind.PARSE_ERROR, fileName, 1,
					"AST 解析失败: " + parseResult.getProblems()));
			return List.copyOf(violations);
		}
		CompilationUnit cu = parseResult.getResult().get();

		// 1. Import 隔离与后门包拦截
		for (ImportDeclaration imp : cu.getImports()) {
			String name = imp.getNameAsString();
			int line = imp.getBegin().map(p -> p.line).orElse(1);
			if (isBackdoorImport(name)) {
				violations.add(new CleanRoomViolation(
						CleanRoomViolationKind.FORBIDDEN_REFLECTION_OR_BACKDOOR, fileName, line,
						"净室测试禁止引入反射/Unsafe/后门包: " + name));
			} else if (policy.isForbiddenImport(name)) {
				violations.add(new CleanRoomViolation(
						CleanRoomViolationKind.FORBIDDEN_WHITEBOX_IMPORT, fileName, line,
						"净室测试禁止白盒引入生产实现包: " + name));
			}
		}

		// 2. 全限定类型白盒/后门引用拦截
		for (ClassOrInterfaceType type : cu.findAll(ClassOrInterfaceType.class)) {
			String fullType = type.getNameWithScope();
			if (!fullType.contains(".")) {
				continue;
			}
			int line = type.getBegin().map(p -> p.line).orElse(1);
			if (isBackdoorImport(fullType)) {
				violations.add(new CleanRoomViolation(
						CleanRoomViolationKind.FORBIDDEN_REFLECTION_OR_BACKDOOR, fileName, line,
						"净室测试禁止全限定引用反射/后门类型: " + fullType));
			} else if (policy.isForbiddenImport(fullType)) {
				violations.add(new CleanRoomViolation(
						CleanRoomViolationKind.FORBIDDEN_WHITEBOX_IMPORT, fileName, line,
						"净室测试禁止全限定白盒引用生产实现类型: " + fullType));
			}
		}

		// 3. 反射与类加载高危方法调用拦截
		for (MethodCallExpr call : cu.findAll(MethodCallExpr.class)) {
			String methodName = call.getNameAsString();
			if (FORBIDDEN_REFLECTION_METHODS.contains(methodName)) {
				int line = call.getBegin().map(p -> p.line).orElse(1);
				violations.add(new CleanRoomViolation(
						CleanRoomViolationKind.FORBIDDEN_REFLECTION_OR_BACKDOOR, fileName, line,
						"净室测试禁止调用反射/突破封装方法: " + methodName));
			}
		}

		// 4. @Test 空壳断言与吞没 AssertionError 检测
		int testMethodCount = 0;
		for (MethodDeclaration md : cu.findAll(MethodDeclaration.class)) {
			if (!hasTestAnnotation(md)) {
				continue;
			}
			testMethodCount++;
			int line = md.getBegin().map(p -> p.line).orElse(1);
			BlockStmt body = md.getBody().orElse(null);
			if (body == null || body.getStatements().isEmpty()) {
				violations.add(new CleanRoomViolation(
						CleanRoomViolationKind.EMPTY_OR_SHELL_TEST, fileName, line,
						"空壳 @Test 方法不允许通过净室门禁: " + md.getNameAsString()));
				continue;
			}
			boolean hasAssertion = body.findAll(MethodCallExpr.class).stream()
					.anyMatch(c -> policy.recognizedAssertionCalls().contains(c.getNameAsString()));
			if (!hasAssertion) {
				violations.add(new CleanRoomViolation(
						CleanRoomViolationKind.EMPTY_OR_SHELL_TEST, fileName, line,
						"@Test 方法未包含任何可识别契约断言调用: " + md.getNameAsString()));
			}
			for (CatchClause cc : body.findAll(CatchClause.class)) {
				String caughtType = cc.getParameter().getTypeAsString();
				if (SWALLOW_DANGEROUS_TYPES.contains(caughtType) && cc.getBody().findAll(ThrowStmt.class).isEmpty()) {
					int catchLine = cc.getBegin().map(p -> p.line).orElse(line);
					violations.add(new CleanRoomViolation(
							CleanRoomViolationKind.SWALLOWED_ASSERTION_ERROR, fileName, catchLine,
							"禁止捕获并吞没 " + caughtType + " 制造假绿灯"));
				}
			}
		}
		if (testMethodCount == 0) {
			violations.add(new CleanRoomViolation(
					CleanRoomViolationKind.EMPTY_OR_SHELL_TEST, fileName, 1,
					"净室测试文件不包含任何 @Test 方法"));
		}

		return List.copyOf(violations);
	}

	private static boolean hasTestAnnotation(MethodDeclaration md) {
		for (AnnotationExpr ann : md.getAnnotations()) {
			String name = ann.getNameAsString();
			if ("Test".equals(name) || name.endsWith(".Test")
					|| "ParameterizedTest".equals(name) || name.endsWith(".ParameterizedTest")
					|| "RepeatedTest".equals(name) || name.endsWith(".RepeatedTest")) {
				return true;
			}
		}
		return false;
	}

	private static boolean isBackdoorImport(String name) {
		for (String prefix : FORBIDDEN_BACKDOOR_PREFIXES) {
			if (name.startsWith(prefix) || name.equals(prefix.endsWith(".") ? prefix.substring(0, prefix.length() - 1) : prefix)) {
				return true;
			}
		}
		return false;
	}
}
