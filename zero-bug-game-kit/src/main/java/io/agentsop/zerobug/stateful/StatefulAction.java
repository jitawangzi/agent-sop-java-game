package io.agentsop.zerobug.stateful;

import java.util.Collections;
import java.util.List;

/**
 * 单步具体、不可变且可重复重放的有状态动作契约。
 *
 * @param <S> 被测系统上下文类型
 * @param <M> 影子模型类型
 */
public interface StatefulAction<S, M> {

	String name();

	ActionKind kind();

	String describe();

	default boolean canApply(M model) {
		return true;
	}

	ActionOutcome applyToSut(S sut) throws Exception;

	void applyToModelAndVerifyOutcome(M model, ActionOutcome sutOutcome);

	default List<StatefulAction<S, M>> shrinkCandidates() {
		return Collections.emptyList();
	}
}
