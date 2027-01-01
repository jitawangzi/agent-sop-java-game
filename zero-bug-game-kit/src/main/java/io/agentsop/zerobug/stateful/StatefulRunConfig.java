package io.agentsop.zerobug.stateful;

import java.time.LocalDateTime;
import java.time.ZoneId;

/**
 * 有状态属性测试运行参数不可变配置。
 */
public final class StatefulRunConfig {

	public static final String PROP_SEED = "stateful.pbt.seed";
	public static final String PROP_MASTER_SEED = "stateful.pbt.masterSeed";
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
	private final boolean enableEvilMidnight;
	private final boolean enableEvilDay5;
	private final boolean enableEvilBoundaryMillis;
	private final boolean enableEvilColdReload;
	private final boolean enableEvilRelogin;
	private final boolean enableEvilReplayLastProtocol;
	private final double evilActionWeightScale;

	private StatefulRunConfig(Builder b) {
		int effTries = b.tries;
		int effMinSteps = b.minSteps;
		int effMaxSteps = b.maxSteps;
		int effMaxShrink = b.maxShrinkAttempts;
		long effMasterSeed = b.masterSeed;
		Long effExplicitSeed = b.explicitTrialSeed;

		if (b.honorSystemPropertyOverrides) {
			Long sysMasterSeed = parseLongProp(PROP_MASTER_SEED);
			if (sysMasterSeed != null) {
				effMasterSeed = sysMasterSeed;
			}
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
		if (effMinSteps < 1) {
			throw new IllegalArgumentException("minSteps must be >= 1: " + effMinSteps);
		}
		if (effMaxSteps < 1) {
			throw new IllegalArgumentException("maxSteps must be >= 1: " + effMaxSteps);
		}
		if (effMaxSteps < effMinSteps) {
			throw new IllegalArgumentException("maxSteps < minSteps: " + effMaxSteps + " < " + effMinSteps);
		}
		if (effMaxShrink < 0) {
			throw new IllegalArgumentException("maxShrinkAttempts must be >= 0: " + effMaxShrink);
		}
		if (b.evilActionWeightScale < 0.0 || !Double.isFinite(b.evilActionWeightScale)) {
			throw new IllegalArgumentException("evilActionWeightScale must be finite and >= 0: " + b.evilActionWeightScale);
		}
		if (b.evilActionWeightScale > 0.0 && 0.25 * b.evilActionWeightScale <= 0.0) {
			throw new IllegalArgumentException(
					"evilActionWeightScale positive value underflows built-in evil action weights: " + b.evilActionWeightScale);
		}

		this.tries = effExplicitSeed != null ? 1 : effTries;
		this.minSteps = effMinSteps;
		this.maxSteps = effMaxSteps;
		this.masterSeed = effMasterSeed;
		this.explicitTrialSeed = effExplicitSeed;
		this.maxShrinkAttempts = effMaxShrink;
		this.verifyStateParityEveryStep = b.verifyStateParityEveryStep;
		this.verifyInvariantsEveryStep = b.verifyInvariantsEveryStep;
		this.verifyFinalColdReload = b.verifyFinalColdReload;
		this.baseClockEpochMillis = b.baseClockEpochMillis;
		this.enableEvilMidnight = b.enableEvilMidnight;
		this.enableEvilDay5 = b.enableEvilDay5;
		this.enableEvilBoundaryMillis = b.enableEvilBoundaryMillis;
		this.enableEvilColdReload = b.enableEvilColdReload;
		this.enableEvilRelogin = b.enableEvilRelogin;
		this.enableEvilReplayLastProtocol = b.enableEvilReplayLastProtocol;
		this.evilActionWeightScale = b.evilActionWeightScale;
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

	public boolean isEnableEvilMidnight() {
		return enableEvilMidnight;
	}

	public boolean isEnableEvilDay5() {
		return enableEvilDay5;
	}

	public boolean isEnableEvilBoundaryMillis() {
		return enableEvilBoundaryMillis;
	}

	public boolean isEnableEvilColdReload() {
		return enableEvilColdReload;
	}

	public boolean isEnableEvilRelogin() {
		return enableEvilRelogin;
	}

	public boolean isEnableEvilReplayLastProtocol() {
		return enableEvilReplayLastProtocol;
	}

	public double getEvilActionWeightScale() {
		return evilActionWeightScale;
	}

	private static Long parseLongProp(String key) {
		String raw = System.getProperty(key);
		if (raw == null || raw.isBlank()) {
			return null;
		}
		try {
			return Long.parseLong(raw.trim());
		} catch (NumberFormatException e) {
			throw new IllegalArgumentException("Invalid long system property -D" + key + "='" + raw + "'", e);
		}
	}

	private static Integer parseIntProp(String key) {
		String raw = System.getProperty(key);
		if (raw == null || raw.isBlank()) {
			return null;
		}
		try {
			return Integer.parseInt(raw.trim());
		} catch (NumberFormatException e) {
			throw new IllegalArgumentException("Invalid integer system property -D" + key + "='" + raw + "'", e);
		}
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
		private boolean enableEvilMidnight = true;
		private boolean enableEvilDay5 = true;
		private boolean enableEvilBoundaryMillis = true;
		private boolean enableEvilColdReload = true;
		private boolean enableEvilRelogin = true;
		private boolean enableEvilReplayLastProtocol = true;
		private double evilActionWeightScale = 1.0;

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

		public Builder enableEvilMidnight(boolean enabled) {
			this.enableEvilMidnight = enabled;
			return this;
		}

		public Builder enableEvilDay5(boolean enabled) {
			this.enableEvilDay5 = enabled;
			return this;
		}

		public Builder enableEvilBoundaryMillis(boolean enabled) {
			this.enableEvilBoundaryMillis = enabled;
			return this;
		}

		public Builder enableEvilColdReload(boolean enabled) {
			this.enableEvilColdReload = enabled;
			return this;
		}

		public Builder enableEvilRelogin(boolean enabled) {
			this.enableEvilRelogin = enabled;
			return this;
		}

		public Builder enableEvilReplayLastProtocol(boolean enabled) {
			this.enableEvilReplayLastProtocol = enabled;
			return this;
		}

		public Builder evilActionWeightScale(double scale) {
			this.evilActionWeightScale = scale;
			return this;
		}

		public Builder disableAllEvilActions() {
			this.enableEvilMidnight = false;
			this.enableEvilDay5 = false;
			this.enableEvilBoundaryMillis = false;
			this.enableEvilColdReload = false;
			this.enableEvilRelogin = false;
			this.enableEvilReplayLastProtocol = false;
			return this;
		}

		public StatefulRunConfig build() {
			return new StatefulRunConfig(this);
		}
	}
}
