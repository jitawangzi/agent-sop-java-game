package io.agentsop.zerobug.stateful;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Objects;

/**
 * 随机状态机动作工厂与带权重动作注册表。
 *
 * @param <S> 被测系统上下文类型
 * @param <M> 影子模型类型
 */
@FunctionalInterface
public interface StatefulActionFactory<S, M> {

	StatefulAction<S, M> generate(DeterministicRng rng, M model);

	final class WeightedEntry<S, M> {
		private final String name;
		private final double weight;
		private final StatefulActionFactory<S, M> factory;

		public WeightedEntry(String name, double weight, StatefulActionFactory<S, M> factory) {
			if (!Double.isFinite(weight) || weight <= 0.0) {
				throw new IllegalArgumentException("weight must be finite and > 0: " + weight);
			}
			this.name = Objects.requireNonNull(name, "name");
			this.weight = weight;
			this.factory = Objects.requireNonNull(factory, "factory");
		}

		public String getName() {
			return name;
		}

		public double getWeight() {
			return weight;
		}

		public StatefulActionFactory<S, M> getFactory() {
			return factory;
		}
	}

	final class ActionRegistry<S, M> {
		private final List<WeightedEntry<S, M>> entries = new ArrayList<>();

		public ActionRegistry<S, M> register(String name, double weight, StatefulActionFactory<S, M> factory) {
			entries.add(new WeightedEntry<>(name, weight, factory));
			return this;
		}

		public boolean isEmpty() {
			return entries.isEmpty();
		}

		public List<WeightedEntry<S, M>> getEntries() {
			return Collections.unmodifiableList(entries);
		}
	}
}
