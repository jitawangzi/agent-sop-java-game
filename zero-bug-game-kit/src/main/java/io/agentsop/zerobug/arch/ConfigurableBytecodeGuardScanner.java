package io.agentsop.zerobug.arch;

import java.io.IOException;
import java.lang.classfile.Annotation;
import java.lang.classfile.ClassElement;
import java.lang.classfile.ClassFile;
import java.lang.classfile.ClassModel;
import java.lang.classfile.CodeElement;
import java.lang.classfile.FieldModel;
import java.lang.classfile.MethodElement;
import java.lang.classfile.MethodModel;
import java.lang.classfile.attribute.CodeAttribute;
import java.lang.classfile.attribute.RuntimeInvisibleAnnotationsAttribute;
import java.lang.classfile.attribute.RuntimeVisibleAnnotationsAttribute;
import java.lang.classfile.instruction.InvokeInstruction;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.stream.Stream;

import io.agentsop.zerobug.spi.DomainBytecodeSemantics;

/**
 * 配置驱动的 JDK 25 {@code java.lang.classfile} 静态字节码架构守卫扫描器。
 * 100% 由宿主提供的 {@link DomainBytecodeSemantics}（{@code host-semantics.json}）驱动，零硬编码业务包名。
 */
public final class ConfigurableBytecodeGuardScanner {

	private final DomainBytecodeSemantics semantics;

	public ConfigurableBytecodeGuardScanner(DomainBytecodeSemantics semantics) {
		this.semantics = Objects.requireNonNull(semantics, "semantics 不允许为 null");
	}

	/**
	 * 扫描指定编译输出目录（{@code target/classes} 等）下的全部 {@code .class} 文件并返回架构违规列表。
	 *
	 * @param classesDirs 待扫描目录列表
	 * @return 违规记录列表
	 * @throws IOException 读取类文件失败时抛出
	 */
	public List<ArchViolation> scanDirectories(List<Path> classesDirs) throws IOException {
		Objects.requireNonNull(classesDirs, "classesDirs 不允许为 null");
		List<ArchViolation> violations = new ArrayList<>();
		for (Path dir : classesDirs) {
			if (dir == null || !Files.isDirectory(dir)) {
				continue;
			}
			try (Stream<Path> stream = Files.walk(dir)) {
				List<Path> classFiles = stream
						.filter(Files::isRegularFile)
						.filter(p -> p.getFileName().toString().endsWith(".class"))
						.sorted()
						.toList();
				for (Path classFile : classFiles) {
					scanClassBytes(Files.readAllBytes(classFile), violations);
				}
			}
		}
		return List.copyOf(violations);
	}

	/**
	 * 扫描单个类的字节码。
	 *
	 * @param classBytes 类字节码数组
	 * @return 该类检出的架构违规列表
	 */
	public List<ArchViolation> scanSingleClass(byte[] classBytes) {
		List<ArchViolation> violations = new ArrayList<>();
		scanClassBytes(classBytes, violations);
		return List.copyOf(violations);
	}

	private void scanClassBytes(byte[] bytes, List<ArchViolation> violations) {
		ClassModel model = ClassFile.of().parse(bytes);
		String owner = model.thisClass().asInternalName();
		if (hasExemptAnnotation(model)) {
			return;
		}

		boolean isPlayerModule = !semantics.playerModuleBaseInternalName().isBlank()
				&& model.superclass().isPresent()
				&& semantics.playerModuleBaseInternalName().equals(model.superclass().get().asInternalName());

		if (isPlayerModule && !semantics.standaloneEntityInterfaceInternalNames().isEmpty()) {
			for (FieldModel field : model.fields()) {
				String desc = field.fieldType().stringValue();
				for (String entityInternal : semantics.standaloneEntityInterfaceInternalNames()) {
					if (desc.contains("L" + entityInternal + ";")) {
						violations.add(new ArchViolation(
								GuardRuleId.STANDALONE_ENTITY_IN_MODULE,
								owner,
								field.fieldName().stringValue(),
								"fieldType=" + desc));
					}
				}
			}
		}

		boolean clockAllowed = semantics.isClockOwnerAllowed(owner);
		boolean threadAllowed = semantics.isThreadOwnerAllowed(owner);

		for (MethodModel method : model.methods()) {
			if (hasExemptAnnotation(method)) {
				continue;
			}
			String methodName = method.methodName().stringValue();
			for (MethodElement me : method) {
				if (me instanceof CodeAttribute code) {
					for (CodeElement ce : code) {
						if (ce instanceof InvokeInstruction invoke) {
							String targetOwner = invoke.owner().asInternalName();
							String targetMethod = invoke.name().stringValue();
							if (!clockAllowed
									&& DomainBytecodeSemantics.matchesAny(
											semantics.forbiddenClockCalls(), targetOwner, targetMethod)) {
								violations.add(new ArchViolation(
										GuardRuleId.FORBIDDEN_RAW_CLOCK,
										owner,
										methodName,
										targetOwner + "#" + targetMethod));
							}
							if (!threadAllowed
									&& DomainBytecodeSemantics.matchesAny(
											semantics.forbiddenWildThreadCalls(), targetOwner, targetMethod)) {
								violations.add(new ArchViolation(
										GuardRuleId.FORBIDDEN_WILD_THREAD,
										owner,
										methodName,
										targetOwner + "#" + targetMethod));
							}
						}
					}
				}
			}
		}
	}

	private boolean hasExemptAnnotation(ClassModel model) {
		String exemptDesc = semantics.exemptAnnotationDescriptor();
		if (exemptDesc == null || exemptDesc.isBlank()) {
			return false;
		}
		for (ClassElement ce : model) {
			if (ce instanceof RuntimeVisibleAnnotationsAttribute rva && containsAnnotation(rva.annotations(), exemptDesc)) {
				return true;
			}
			if (ce instanceof RuntimeInvisibleAnnotationsAttribute ria && containsAnnotation(ria.annotations(), exemptDesc)) {
				return true;
			}
		}
		return false;
	}

	private boolean hasExemptAnnotation(MethodModel method) {
		String exemptDesc = semantics.exemptAnnotationDescriptor();
		if (exemptDesc == null || exemptDesc.isBlank()) {
			return false;
		}
		for (MethodElement me : method) {
			if (me instanceof RuntimeVisibleAnnotationsAttribute rva && containsAnnotation(rva.annotations(), exemptDesc)) {
				return true;
			}
			if (me instanceof RuntimeInvisibleAnnotationsAttribute ria && containsAnnotation(ria.annotations(), exemptDesc)) {
				return true;
			}
		}
		return false;
	}

	private static boolean containsAnnotation(List<Annotation> annotations, String targetDesc) {
		for (Annotation ann : annotations) {
			if (targetDesc.equals(ann.className().stringValue())) {
				return true;
			}
		}
		return false;
	}
}
