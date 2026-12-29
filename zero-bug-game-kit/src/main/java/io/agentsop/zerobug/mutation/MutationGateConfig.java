package io.agentsop.zerobug.mutation;

import java.util.EnumSet;
import java.util.List;
import java.util.Objects;
import java.util.Set;

import io.agentsop.zerobug.core.QualityGuardModeGuard;
import io.agentsop.zerobug.spi.DomainBytecodeSemantics;

/**
 * JDK 25 内存热变异门禁配置。
 */
public final class MutationGateConfig {

	private final List<Class<?>> targetClasses;
	private final Set<String> allowedTargetMethods;
	private final Set<MutationOperator> enabledOperators;
	private final VerificationProbe probe;
	private final DomainBytecodeSemantics semantics;
	private final double minKillRatio;
	private final int maxMutantsPerClass;
	private final long perMutantTimeoutMillis;
	private final QualityGuardModeGuard modeGuard;

	private MutationGateConfig(Builder b) {
		this.targetClasses = List.copyOf(Objects.requireNonNull(b.targetClasses, "targetClasses 不允许为 null"));
		if (this.targetClasses.isEmpty()) {
			throw new IllegalArgumentException("targetClasses 不能为空");
		}
		this.allowedTargetMethods = b.allowedTargetMethods == null ? Set.of() : Set.copyOf(b.allowedTargetMethods);
		this.enabledOperators = b.enabledOperators == null || b.enabledOperators.isEmpty()
				? EnumSet.allOf(MutationOperator.class)
				: EnumSet.copyOf(b.enabledOperators);
		this.probe = Objects.requireNonNull(b.probe, "probe 不允许为 null");
		this.semantics = b.semantics;
		this.minKillRatio = b.minKillRatio;
		this.maxMutantsPerClass = b.maxMutantsPerClass;
		this.perMutantTimeoutMillis = b.perMutantTimeoutMillis;
		this.modeGuard = b.modeGuard != null ? b.modeGuard : QualityGuardModeGuard.defaultSystemPropertyGuard();
	}

	public static Builder builder() {
		return new Builder();
	}

	public List<Class<?>> targetClasses() {
		return targetClasses;
	}

	public Set<String> allowedTargetMethods() {
		return allowedTargetMethods;
	}

	public Set<MutationOperator> enabledOperators() {
		return enabledOperators;
	}

	public VerificationProbe probe() {
		return probe;
	}

	public DomainBytecodeSemantics semantics() {
		return semantics;
	}

	public double minKillRatio() {
		return minKillRatio;
	}

	public int maxMutantsPerClass() {
		return maxMutantsPerClass;
	}

	public long perMutantTimeoutMillis() {
		return perMutantTimeoutMillis;
	}

	public QualityGuardModeGuard modeGuard() {
		return modeGuard;
	}

	public static final class Builder {
		private List<Class<?>> targetClasses;
		private Set<String> allowedTargetMethods = Set.of();
		private Set<MutationOperator> enabledOperators = EnumSet.allOf(MutationOperator.class);
		private VerificationProbe probe;
		private DomainBytecodeSemantics semantics;
		private double minKillRatio = 0.75;
		private int maxMutantsPerClass = 64;
		private long perMutantTimeoutMillis = 5000L;
		private QualityGuardModeGuard modeGuard;

		public Builder targetClasses(List<Class<?>> targetClasses) {
			this.targetClasses = targetClasses;
			return this;
		}

		public Builder allowedTargetMethods(Set<String> allowedTargetMethods) {
			this.allowedTargetMethods = allowedTargetMethods;
			return this;
		}

		public Builder enabledOperators(Set<MutationOperator> enabledOperators) {
			this.enabledOperators = enabledOperators;
			return this;
		}

		public Builder probe(VerificationProbe probe) {
			this.probe = probe;
			return this;
		}

		public Builder semantics(DomainBytecodeSemantics semantics) {
			this.semantics = semantics;
			return this;
		}

		public Builder minKillRatio(double minKillRatio) {
			this.minKillRatio = minKillRatio;
			return this;
		}

		public Builder maxMutantsPerClass(int maxMutantsPerClass) {
			this.maxMutantsPerClass = maxMutantsPerClass;
			return this;
		}

		public Builder perMutantTimeoutMillis(long perMutantTimeoutMillis) {
			this.perMutantTimeoutMillis = perMutantTimeoutMillis;
			return this;
		}

		public Builder modeGuard(QualityGuardModeGuard modeGuard) {
			this.modeGuard = modeGuard;
			return this;
		}

		public MutationGateConfig build() {
			return new MutationGateConfig(this);
		}
	}
}
