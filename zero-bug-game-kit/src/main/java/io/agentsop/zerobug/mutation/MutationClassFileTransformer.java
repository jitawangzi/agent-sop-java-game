package io.agentsop.zerobug.mutation;

import java.lang.classfile.ClassFile;
import java.lang.classfile.ClassModel;
import java.lang.classfile.ClassTransform;
import java.lang.classfile.CodeBuilder;
import java.lang.classfile.CodeElement;
import java.lang.classfile.CodeTransform;
import java.lang.classfile.MethodModel;
import java.lang.classfile.Opcode;
import java.lang.classfile.instruction.BranchInstruction;
import java.lang.classfile.instruction.InvokeInstruction;
import java.lang.classfile.instruction.OperatorInstruction;
import java.lang.constant.ClassDesc;
import java.lang.constant.MethodTypeDesc;
import java.lang.instrument.ClassFileTransformer;
import java.security.ProtectionDomain;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;

import io.agentsop.zerobug.spi.DomainBytecodeSemantics;

/**
 * 基于 JDK 25 原生 {@code java.lang.classfile} 的字节码发现与热变异转换器。
 */
public final class MutationClassFileTransformer implements ClassFileTransformer {

	private enum Mode {
		IDLE,
		DISCOVER,
		MUTATE
	}

	private volatile Mode mode = Mode.IDLE;
	private volatile String targetInternalName;
	private volatile Set<String> allowedMethods = Set.of();
	private volatile Set<MutationOperator> enabledOperators = Set.of();
	private volatile DomainBytecodeSemantics semantics;
	private volatile MutationPoint activePoint;
	private volatile Throwable lastTransformError;
	private final List<MutationPoint> discoveredPoints = new ArrayList<>();

	public void beginDiscovery(
			Class<?> targetClass,
			Set<String> allowedMethods,
			Set<MutationOperator> enabledOperators,
			DomainBytecodeSemantics semantics) {
		this.discoveredPoints.clear();
		this.lastTransformError = null;
		this.targetInternalName = targetClass.getName().replace('.', '/');
		this.allowedMethods = allowedMethods == null ? Set.of() : Set.copyOf(allowedMethods);
		this.enabledOperators = enabledOperators == null ? Set.of() : Set.copyOf(enabledOperators);
		this.semantics = semantics;
		this.activePoint = null;
		this.mode = Mode.DISCOVER;
	}

	public void beginMutate(Class<?> targetClass, MutationPoint point, DomainBytecodeSemantics semantics) {
		this.lastTransformError = null;
		this.targetInternalName = targetClass.getName().replace('.', '/');
		this.activePoint = point;
		this.semantics = semantics;
		this.mode = Mode.MUTATE;
	}

	public void resetToIdle() {
		this.mode = Mode.IDLE;
		this.targetInternalName = null;
		this.activePoint = null;
	}

	public List<MutationPoint> getDiscoveredPoints() {
		return List.copyOf(discoveredPoints);
	}

	public Throwable getLastTransformError() {
		return lastTransformError;
	}

	@Override
	public byte[] transform(
			ClassLoader loader,
			String className,
			Class<?> classBeingRedefined,
			ProtectionDomain protectionDomain,
			byte[] classfileBuffer) {
		if (mode == Mode.IDLE || className == null || !className.equals(targetInternalName)) {
			return null;
		}
		try {
			ClassFile cf = ClassFile.of();
			ClassModel model = cf.parse(classfileBuffer);
			if (mode == Mode.DISCOVER) {
				discoverPoints(model);
				return null;
			}
			if (mode == Mode.MUTATE && activePoint != null) {
				return applyMutation(cf, model, activePoint);
			}
			return null;
		} catch (Throwable t) {
			this.lastTransformError = t;
			return null;
		}
	}

	private void discoverPoints(ClassModel model) {
		String owner = model.thisClass().asInternalName();
		int seq = 0;
		for (MethodModel method : model.methods()) {
			String mName = method.methodName().stringValue();
			if ("<init>".equals(mName) || "<clinit>".equals(mName)) {
				continue;
			}
			if (!allowedMethods.isEmpty() && !allowedMethods.contains(mName)) {
				continue;
			}
			String mDesc = method.methodType().stringValue();
			if (method.code().isEmpty()) {
				continue;
			}
			int idx = 0;
			for (CodeElement elem : method.code().get()) {
				MutationOperator matched = matchOperator(elem);
				if (matched != null && enabledOperators.contains(matched)) {
					seq++;
					String id = owner.substring(owner.lastIndexOf('/') + 1) + "#" + mName + ":" + matched.name() + "#" + seq;
					discoveredPoints.add(new MutationPoint(
							id, owner, mName, mDesc, idx, matched, describeElement(elem, matched)));
				}
				idx++;
			}
		}
	}

	private byte[] applyMutation(ClassFile cf, ClassModel model, MutationPoint target) {
		return cf.transformClass(model, ClassTransform.transformingMethods(
				m -> m.methodName().stringValue().equals(target.methodName())
						&& m.methodType().stringValue().equals(target.methodDescriptor()),
				(mb, me) -> {
					if (me instanceof java.lang.classfile.CodeModel codeModel) {
						final int[] idx = new int[] { 0 };
						mb.transformCode(codeModel, new CodeTransform() {
							@Override
							public void accept(CodeBuilder builder, CodeElement element) {
								int currentIdx = idx[0]++;
								if (currentIdx == target.instructionIndex()) {
									if (emitMutated(builder, element, target.operator())) {
										return;
									}
								}
								builder.with(element);
							}
						});
					} else {
						mb.with(me);
					}
				}));
	}

	private MutationOperator matchOperator(CodeElement elem) {
		if (elem instanceof BranchInstruction br) {
			Opcode op = br.opcode();
			if (flipBoundary(op) != null) {
				return MutationOperator.BOUNDARY_CONDITION;
			}
			if (negateEq(op) != null) {
				return MutationOperator.NEGATE_CONDITION;
			}
		} else if (elem instanceof OperatorInstruction opInst) {
			if (swapMath(opInst.opcode()) != null) {
				return MutationOperator.MATH_OP_SWAP;
			}
		} else if (elem instanceof InvokeInstruction invoke && semantics != null) {
			MethodTypeDesc mtd = invoke.typeSymbol();
			if (mtd.returnType().descriptorString().equals("V")) {
				String owner = invoke.owner().asInternalName();
				String name = invoke.name().stringValue();
				if (DomainBytecodeSemantics.matchesAny(semantics.costDeductMethodMatchers(), owner, name)
						|| DomainBytecodeSemantics.matchesAny(semantics.persistenceAndResetMethodMatchers(), owner, name)) {
					return MutationOperator.SEMANTIC_VOID_CALL_REMOVAL;
				}
			}
		}
		return null;
	}

	private static boolean emitMutated(CodeBuilder builder, CodeElement elem, MutationOperator operator) {
		if (operator == MutationOperator.BOUNDARY_CONDITION && elem instanceof BranchInstruction br) {
			Opcode flipped = flipBoundary(br.opcode());
			if (flipped != null) {
				builder.branch(flipped, br.target());
				return true;
			}
		} else if (operator == MutationOperator.NEGATE_CONDITION && elem instanceof BranchInstruction br) {
			Opcode negated = negateEq(br.opcode());
			if (negated != null) {
				builder.branch(negated, br.target());
				return true;
			}
		} else if (operator == MutationOperator.MATH_OP_SWAP && elem instanceof OperatorInstruction opInst) {
			Opcode swapped = swapMath(opInst.opcode());
			if (swapped != null) {
				builder.with(OperatorInstruction.of(swapped));
				return true;
			}
		} else if (operator == MutationOperator.SEMANTIC_VOID_CALL_REMOVAL && elem instanceof InvokeInstruction invoke) {
			MethodTypeDesc mtd = invoke.typeSymbol();
			List<ClassDesc> params = mtd.parameterList();
			for (int i = params.size() - 1; i >= 0; i--) {
				String desc = params.get(i).descriptorString();
				if ("J".equals(desc) || "D".equals(desc)) {
					builder.pop2();
				} else {
					builder.pop();
				}
			}
			if (invoke.opcode() != Opcode.INVOKESTATIC) {
				builder.pop();
			}
			return true;
		}
		return false;
	}

	private static Opcode flipBoundary(Opcode op) {
		return switch (op) {
			case IF_ICMPLT -> Opcode.IF_ICMPLE;
			case IF_ICMPLE -> Opcode.IF_ICMPLT;
			case IF_ICMPGT -> Opcode.IF_ICMPGE;
			case IF_ICMPGE -> Opcode.IF_ICMPGT;
			case IFLT -> Opcode.IFLE;
			case IFLE -> Opcode.IFLT;
			case IFGT -> Opcode.IFGE;
			case IFGE -> Opcode.IFGT;
			default -> null;
		};
	}

	private static Opcode negateEq(Opcode op) {
		return switch (op) {
			case IF_ICMPEQ -> Opcode.IF_ICMPNE;
			case IF_ICMPNE -> Opcode.IF_ICMPEQ;
			case IFEQ -> Opcode.IFNE;
			case IFNE -> Opcode.IFEQ;
			default -> null;
		};
	}

	private static Opcode swapMath(Opcode op) {
		return switch (op) {
			case IADD -> Opcode.ISUB;
			case ISUB -> Opcode.IADD;
			case LADD -> Opcode.LSUB;
			case LSUB -> Opcode.LADD;
			default -> null;
		};
	}

	private static String describeElement(CodeElement elem, MutationOperator op) {
		if (elem instanceof BranchInstruction br) {
			return op.name() + ":" + br.opcode().name();
		}
		if (elem instanceof OperatorInstruction opInst) {
			return op.name() + ":" + opInst.opcode().name();
		}
		if (elem instanceof InvokeInstruction invoke) {
			return op.name() + ":" + invoke.owner().asInternalName() + "#" + invoke.name().stringValue();
		}
		return op.name();
	}
}
