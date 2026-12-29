package io.agentsop.zerobug.stateful;

import java.util.Objects;

/**
 * 全局守恒不变量接口（对应设计契约 INV-* 规则）。
 *
 * @param <S> 被测系统上下文类型
 * @param <M> 影子模型类型
 */
public interface ShadowInvariant<S, M> {

	String getId();

	String getDescription();

	void verify(S sut, M model) throws Exception;

	@FunctionalInterface
	interface InvariantCheck<S, M> {
		void check(S sut, M model) throws Exception;
	}

	static <S, M> ShadowInvariant<S, M> of(String id, String description, InvariantCheck<S, M> check) {
		Objects.requireNonNull(id, "id");
		Objects.requireNonNull(description, "description");
		Objects.requireNonNull(check, "check");
		return new ShadowInvariant<>() {
			@Override
			public String getId() {
				return id;
			}

			@Override
			public String getDescription() {
				return description;
			}

			@Override
			public void verify(S sut, M model) throws Exception {
				check.check(sut, model);
			}
		};
	}
}
