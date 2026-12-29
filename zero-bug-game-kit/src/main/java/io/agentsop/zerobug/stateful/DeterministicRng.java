package io.agentsop.zerobug.stateful;

import java.util.List;
import java.util.Objects;
import java.util.function.ToDoubleFunction;

/**
 * 100% 确定性的 64 位 SplitMix64 伪随机数生成器。
 */
public final class DeterministicRng {

	private long state;

	public DeterministicRng(long seed) {
		this.state = seed;
	}

	public long nextLong() {
		long z = (state += 0x9E3779B97F4A7C15L);
		z = (z ^ (z >>> 30)) * 0xBF58476D1CE4E5B9L;
		z = (z ^ (z >>> 27)) * 0x94D049BB133111EBL;
		return z ^ (z >>> 31);
	}

	public int nextInt(int bound) {
		if (bound <= 0) {
			throw new IllegalArgumentException("bound must be positive: " + bound);
		}
		int r = (int) (nextLong() >>> 33);
		int m = bound - 1;
		if ((bound & m) == 0) {
			return (int) ((bound * (long) r) >> 31);
		}
		int u = r;
		while (u - (r = u % bound) + m < 0) {
			u = (int) (nextLong() >>> 33);
		}
		return r;
	}

	public int nextIntInclusive(int minInclusive, int maxInclusive) {
		if (maxInclusive < minInclusive) {
			throw new IllegalArgumentException("maxInclusive < minInclusive: " + maxInclusive + " < " + minInclusive);
		}
		if (minInclusive == maxInclusive) {
			return minInclusive;
		}
		long span = (long) maxInclusive - (long) minInclusive + 1L;
		if (span <= Integer.MAX_VALUE) {
			return minInclusive + nextInt((int) span);
		}
		long raw = nextLong() & Long.MAX_VALUE;
		return (int) (minInclusive + (raw % span));
	}

	public double nextDouble() {
		return (nextLong() >>> 11) * 0x1.0p-53;
	}

	public boolean nextBoolean() {
		return (nextLong() & 1L) != 0L;
	}

	public boolean nextChance(double probability) {
		if (Double.isNaN(probability)) {
			throw new IllegalArgumentException("probability must not be NaN");
		}
		if (probability <= 0.0) {
			return false;
		}
		if (probability >= 1.0) {
			return true;
		}
		return nextDouble() < probability;
	}

	public <T> T choose(List<T> items) {
		Objects.requireNonNull(items, "items");
		if (items.isEmpty()) {
			throw new IllegalArgumentException("Cannot choose from empty list");
		}
		return items.get(nextInt(items.size()));
	}

	public <T> T weightedPick(List<T> items, ToDoubleFunction<T> weightExtractor) {
		Objects.requireNonNull(items, "items");
		Objects.requireNonNull(weightExtractor, "weightExtractor");
		int size = items.size();
		if (size == 0) {
			throw new IllegalArgumentException("Cannot weightedPick from empty list");
		}
		double[] weights = new double[size];
		double maxWeight = 0.0;
		for (int i = 0; i < size; i++) {
			double w = weightExtractor.applyAsDouble(items.get(i));
			if (!Double.isFinite(w)) {
				throw new IllegalArgumentException("Weight must be finite at index " + i + ": " + w);
			}
			weights[i] = w;
			if (w > maxWeight) {
				maxWeight = w;
			}
		}
		if (maxWeight <= 0.0) {
			throw new IllegalArgumentException("Total weight must be positive");
		}
		double totalNormalized = 0.0;
		for (int i = 0; i < size; i++) {
			if (weights[i] > 0.0) {
				totalNormalized += (weights[i] / maxWeight);
			}
		}
		if (totalNormalized <= 0.0 || !Double.isFinite(totalNormalized)) {
			throw new IllegalArgumentException("Total weight must be positive and finite");
		}
		double target = nextDouble() * totalNormalized;
		double acc = 0.0;
		T lastPositive = null;
		for (int i = 0; i < size; i++) {
			if (weights[i] > 0.0) {
				T item = items.get(i);
				lastPositive = item;
				acc += (weights[i] / maxWeight);
				if (target < acc) {
					return item;
				}
			}
		}
		return lastPositive != null ? lastPositive : items.get(size - 1);
	}

	public DeterministicRng fork(long salt) {
		return new DeterministicRng(nextLong() ^ (salt * 0x9E3779B97F4A7C15L));
	}
}
