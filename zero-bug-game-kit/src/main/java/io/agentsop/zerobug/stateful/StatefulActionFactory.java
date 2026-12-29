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
		private final ActionKind kind;
		private final double weight;
		private final StatefulActionFactory<S, M> factory;

		public WeightedEntry(String name, double weight, StatefulActionFactory<S, M> factory) {
			this(name, ActionKind.BUSINESS, weight, factory);
		}

		public WeightedEntry(String name, ActionKind kind, double weight, StatefulActionFactory<S, M> factory) {
			if (!Double.isFinite(weight) || weight <= 0.0) {
				throw new IllegalArgumentException("weight must be finite and > 0: " + weight);
			}
			this.name = Objects.requireNonNull(name, "name");
			this.kind = Objects.requireNonNull(kind, "kind");
			this.weight = weight;
			this.factory = Objects.requireNonNull(factory, "factory");
		}

		public String getName() {
			return name;
		}

		public ActionKind getKind() {
			return kind;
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
			return register(name, ActionKind.BUSINESS, weight, factory);
		}

		public ActionRegistry<S, M> registerBusiness(String name, double weight, StatefulActionFactory<S, M> factory) {
			return register(name, ActionKind.BUSINESS, weight, factory);
		}

		public ActionRegistry<S, M> register(String name, ActionKind kind, double weight, StatefulActionFactory<S, M> factory) {
			entries.add(new WeightedEntry<>(name, kind, weight, factory));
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
