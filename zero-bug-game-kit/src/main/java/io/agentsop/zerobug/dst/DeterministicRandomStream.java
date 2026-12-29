package io.agentsop.zerobug.dst;

/**
 * 确定性 64 位仿真随机流（SplitMix64），支持按名称派生独立子流。
 */
public final class DeterministicRandomStream {

	private final long rootSeed;
	private long state;

	public DeterministicRandomStream(long seed) {
		this.rootSeed = seed;
		this.state = seed;
	}

	public long rootSeed() {
		return rootSeed;
	}

	public long nextLong() {
		long z = (state += 0x9E3779B97F4A7C15L);
		z = (z ^ (z >>> 30)) * 0xBF58476D1CE4E5B9L;
		z = (z ^ (z >>> 27)) * 0x94D049BB133111EBL;
		return z ^ (z >>> 31);
	}

	public int nextInt(int bound) {
		if (bound <= 0) {
			throw new IllegalArgumentException("bound 必须大于 0: " + bound);
		}
		return (int) (Math.floorMod(nextLong(), bound));
	}

	public boolean nextChance(double probability) {
		if (probability <= 0.0) {
			return false;
		}
		if (probability >= 1.0) {
			return true;
		}
		double unit = (nextLong() >>> 11) * 0x1.0p-53;
		return unit < probability;
	}

	public DeterministicRandomStream fork(String streamName) {
		long salt = streamName == null ? 0L : streamName.hashCode() * 0x9E3779B97F4A7C15L;
		return new DeterministicRandomStream(nextLong() ^ salt);
	}
}
