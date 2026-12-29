package io.agentsop.zerobug.stateful;

import java.time.LocalDateTime;
import java.time.ZoneId;

/**
 * 有状态属性测试运行参数不可变配置。
 */
public final class StatefulRunConfig {

	public static final String PROP_SEED = "stateful.pbt.seed";
	public static final String PROP_TRIES = "stateful.pbt.tries";
	public static final String PROP_MAX_STEPS = "stateful.pbt.maxSteps";
	public static final String PROP_MAX_SHRINK = "stateful.pbt.maxShrinkAttempts";

	public static final long DEFAULT_BASE_CLOCK_EPOCH_MILLIS = LocalDateTime.of(2026, 6, 15, 10, 0, 0)
			.atZone(ZoneId.systemDefault())
			.toInstant()
			.toEpochMilli();
	public static final int DEFAULT_MAX_STEPS = 35;
	public static final int DEFAULT_MAX_SHRINK_ATTEMPTS = 200;

	private final int tries;
	private final int minSteps;
	private final int maxSteps;
	private final long masterSeed;
	private final Long explicitTrialSeed;
	private final int maxShrinkAttempts;
	private final boolean verifyStateParityEveryStep;
	private final boolean verifyInvariantsEveryStep;
	private final boolean verifyFinalColdReload;
	private final long baseClockEpochMillis;

	private StatefulRunConfig(Builder b) {
		int effTries = b.tries;
		int effMinSteps = b.minSteps;
		int effMaxSteps = b.maxSteps;
		int effMaxShrink = b.maxShrinkAttempts;
		Long effExplicitSeed = b.explicitTrialSeed;

		if (b.honorSystemPropertyOverrides) {
			Long sysSeed = parseLongProp(PROP_SEED);
			if (sysSeed != null) {
				effExplicitSeed = sysSeed;
			}
			Integer sysTries = parseIntProp(PROP_TRIES);
			if (sysTries != null) {
				effTries = sysTries;
			}
			Integer sysMaxSteps = parseIntProp(PROP_MAX_STEPS);
			if (sysMaxSteps != null) {
				effMaxSteps = sysMaxSteps;
				if (effMaxSteps >= 1 && effMinSteps > effMaxSteps) {
					effMinSteps = effMaxSteps;
				}
			}
			Integer sysMaxShrink = parseIntProp(PROP_MAX_SHRINK);
			if (sysMaxShrink != null) {
				effMaxShrink = sysMaxShrink;
			}
		}

		if (effExplicitSeed == null && effTries < 1) {
			throw new IllegalArgumentException("tries must be >= 1: " + effTries);
		}
		if (effMinSteps < 1 || effMaxSteps < effMinSteps) {
			throw new IllegalArgumentException("invalid step range: [" + effMinSteps + ", " + effMaxSteps + "]");
		}
		if (effMaxShrink < 0) {
			throw new IllegalArgumentException("maxShrinkAttempts must be >= 0: " + effMaxShrink);
		}

		this.tries = effExplicitSeed != null ? 1 : effTries;
		this.minSteps = effMinSteps;
		this.maxSteps = effMaxSteps;
		this.masterSeed = b.masterSeed;
		this.explicitTrialSeed = effExplicitSeed;
		this.maxShrinkAttempts = effMaxShrink;
		this.verifyStateParityEveryStep = b.verifyStateParityEveryStep;
		this.verifyInvariantsEveryStep = b.verifyInvariantsEveryStep;
		this.verifyFinalColdReload = b.verifyFinalColdReload;
		this.baseClockEpochMillis = b.baseClockEpochMillis;
	}

	public static Builder builder() {
		return new Builder();
	}

	public static StatefulRunConfig defaults() {
		return builder().build();
	}

	public int getTries() {
		return tries;
	}

	public int getMinSteps() {
		return minSteps;
	}

	public int getMaxSteps() {
		return maxSteps;
	}

	public long getMasterSeed() {
		return masterSeed;
	}

	public Long getExplicitTrialSeed() {
		return explicitTrialSeed;
	}

	public int getMaxShrinkAttempts() {
		return maxShrinkAttempts;
	}

	public boolean isVerifyStateParityEveryStep() {
		return verifyStateParityEveryStep;
	}

	public boolean isVerifyInvariantsEveryStep() {
		return verifyInvariantsEveryStep;
	}

	public boolean isVerifyFinalColdReload() {
		return verifyFinalColdReload;
	}

	public long getBaseClockEpochMillis() {
		return baseClockEpochMillis;
	}

	private static Long parseLongProp(String key) {
		String raw = System.getProperty(key);
		if (raw == null || raw.isBlank()) {
			return null;
		}
		return Long.parseLong(raw.trim());
	}

	private static Integer parseIntProp(String key) {
		String raw = System.getProperty(key);
		if (raw == null || raw.isBlank()) {
			return null;
		}
		return Integer.parseInt(raw.trim());
	}

	public static final class Builder {
		private int tries = 100;
		private int minSteps = 15;
		private int maxSteps = DEFAULT_MAX_STEPS;
		private long masterSeed = 0x57A7EF012026L;
		private Long explicitTrialSeed = null;
		private int maxShrinkAttempts = DEFAULT_MAX_SHRINK_ATTEMPTS;
		private boolean verifyStateParityEveryStep = true;
		private boolean verifyInvariantsEveryStep = true;
		private boolean verifyFinalColdReload = true;
		private boolean honorSystemPropertyOverrides = true;
		private long baseClockEpochMillis = DEFAULT_BASE_CLOCK_EPOCH_MILLIS;

		public Builder tries(int tries) {
			this.tries = tries;
			return this;
		}

		public Builder stepRange(int minSteps, int maxSteps) {
			this.minSteps = minSteps;
			this.maxSteps = maxSteps;
			return this;
		}

		public Builder masterSeed(long masterSeed) {
			this.masterSeed = masterSeed;
			return this;
		}

		public Builder replayTrialSeed(long trialSeed) {
			this.explicitTrialSeed = trialSeed;
			return this;
		}

		public Builder maxShrinkAttempts(int maxShrinkAttempts) {
			this.maxShrinkAttempts = maxShrinkAttempts;
			return this;
		}

		public Builder verifyStateParityEveryStep(boolean enabled) {
			this.verifyStateParityEveryStep = enabled;
			return this;
		}

		public Builder verifyInvariantsEveryStep(boolean enabled) {
			this.verifyInvariantsEveryStep = enabled;
			return this;
		}

		public Builder verifyFinalColdReload(boolean enabled) {
			this.verifyFinalColdReload = enabled;
			return this;
		}

		public Builder honorSystemPropertyOverrides(boolean honor) {
			this.honorSystemPropertyOverrides = honor;
			return this;
		}

		public Builder baseClockEpochMillis(long epochMillis) {
			this.baseClockEpochMillis = epochMillis;
			return this;
		}

		public StatefulRunConfig build() {
			return new StatefulRunConfig(this);
		}
	}
}
