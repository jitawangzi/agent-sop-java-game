package io.agentsop.zerobug.mutation;

import java.lang.instrument.Instrumentation;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Set;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * 零宿主耦合 JDK 25 同进程内存热变异核心编排引擎。
 * 强制执行：生产模式 Fail-Closed、未变异基线全绿校验、LinkageError/OOM 透传不记假杀死、
 * 逐变异体超时熔断以及 {@code finally} 100% 原始字节码无损还原。
 */
public final class InJvmMutationEngine {

	private static final Logger log = LoggerFactory.getLogger(InJvmMutationEngine.class);
	private static final Object ENGINE_LOCK = new Object();

	private InJvmMutationEngine() {
	}

	public static MutationGateReport execute(MutationGateConfig config) {
		Objects.requireNonNull(config, "config 不允许为 null");
		config.modeGuard().assertExecutionAllowed();

		synchronized (ENGINE_LOCK) {
			Instrumentation inst = ZeroBugAgentBridge.getOrInstall();
			Set<Class<?>> uniqueTargets = new LinkedHashSet<>(config.targetClasses());
			for (Class<?> target : uniqueTargets) {
				if (target.isInterface() || target.isAnnotation() || target.isArray() || target.isPrimitive()) {
					throw new IllegalArgumentException("变异目标类必须是具体可执行类: " + target.getName());
				}
				if (!inst.isModifiableClass(target)) {
					throw new IllegalStateException("目标类不可重转换: " + target.getName());
				}
			}

			VerificationProbe.ProbeExecutionResult baseline = config.probe().execute();
			if (!baseline.passed()) {
				throw new IllegalStateException(
						"BASELINE_TEST_FAILED: 未变异基线探针未通过 failingCase=" + baseline.failingCaseName(),
						baseline.failureThrowable());
			}
			if (baseline.executedCases() <= 0) {
				throw new IllegalStateException("ZERO_TESTS_EXECUTED: 基线探针执行用例数为 0，拒绝假绿灯");
			}

			MutationClassFileTransformer transformer = new MutationClassFileTransformer();
			boolean transformerAdded = false;
			boolean restoredCleanly = false;
			Throwable primaryFailure = null;
			List<MutantOutcome> outcomes = new ArrayList<>();

			try {
				inst.addTransformer(transformer, true);
				transformerAdded = true;

				List<ClassBoundMutant> scheduled = new ArrayList<>();
				for (Class<?> target : uniqueTargets) {
					transformer.beginDiscovery(
							target,
							config.allowedTargetMethods(),
							config.enabledOperators(),
							config.semantics());
					inst.retransformClasses(target);
					if (transformer.getLastTransformError() != null) {
						throw new IllegalStateException(
								"枚举字节码变异点失败: " + target.getName(),
								transformer.getLastTransformError());
					}
					List<MutationPoint> pts = transformer.getDiscoveredPoints();
					int limit = Math.min(pts.size(), config.maxMutantsPerClass());
					for (int i = 0; i < limit; i++) {
						scheduled.add(new ClassBoundMutant(target, pts.get(i)));
					}
				}

				for (ClassBoundMutant bound : scheduled) {
					long startNs = System.nanoTime();
					transformer.beginMutate(bound.targetClass(), bound.point(), config.semantics());
					inst.retransformClasses(bound.targetClass());
					if (transformer.getLastTransformError() != null) {
						throw new IllegalStateException(
								"变异体字节码转换失败: " + bound.point().id(),
								transformer.getLastTransformError());
					}

					MutantOutcome outcome = runProbeWithTimeout(bound.point(), config.probe(), config.perMutantTimeoutMillis(), startNs);
					outcomes.add(outcome);

					transformer.resetToIdle();
					inst.retransformClasses(bound.targetClass());
				}
			} catch (Throwable t) {
				primaryFailure = t;
				if (t instanceof Error err) {
					throw err;
				}
				if (t instanceof RuntimeException re) {
					throw re;
				}
				throw new IllegalStateException("内存热变异执行失败", t);
			} finally {
				transformer.resetToIdle();
				if (transformerAdded) {
					inst.removeTransformer(transformer);
				}
				try {
					inst.retransformClasses(uniqueTargets.toArray(new Class<?>[0]));
					restoredCleanly = true;
				} catch (Throwable restoreErr) {
					log.error("还原目标类原始字节码失败", restoreErr);
					if (primaryFailure != null) {
						primaryFailure.addSuppressed(restoreErr);
					} else {
						throw new IllegalStateException("还原目标类原始字节码失败", restoreErr);
					}
				}
			}

			int killed = 0;
			int timedOut = 0;
			int survived = 0;
			for (MutantOutcome o : outcomes) {
				switch (o.status()) {
					case KILLED -> killed++;
					case TIMED_OUT -> timedOut++;
					case SURVIVED -> survived++;
				}
			}
			int total = outcomes.size();
			double ratio = total == 0 ? 0.0 : (double) (killed + timedOut) / total;
			return new MutationGateReport(
					total, killed, timedOut, survived, ratio, config.minKillRatio(), restoredCleanly, List.copyOf(outcomes));
		}
	}

	private static MutantOutcome runProbeWithTimeout(
			MutationPoint point,
			VerificationProbe probe,
			long timeoutMs,
			long startNs) {
		ExecutorService exec = Executors.newSingleThreadExecutor(r -> {
			Thread t = new Thread(r, "zero-bug-mutant-watchdog");
			t.setDaemon(true);
			return t;
		});
		try {
			Future<VerificationProbe.ProbeExecutionResult> future = exec.submit(probe::execute);
			VerificationProbe.ProbeExecutionResult res = future.get(timeoutMs, TimeUnit.MILLISECONDS);
			long elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startNs);
			if (!res.passed()) {
				Throwable cause = res.failureThrowable();
				if (cause instanceof LinkageError le) {
					throw le;
				}
				if (cause instanceof OutOfMemoryError oom) {
					throw oom;
				}
				return new MutantOutcome(point, MutationStatus.KILLED, elapsedMs, res.failingCaseName());
			}
			return new MutantOutcome(point, MutationStatus.SURVIVED, elapsedMs, "SURVIVED");
		} catch (TimeoutException te) {
			long elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startNs);
			return new MutantOutcome(point, MutationStatus.TIMED_OUT, elapsedMs, "TIMEOUT>" + timeoutMs + "ms");
		} catch (ExecutionException ee) {
			Throwable cause = ee.getCause();
			if (cause instanceof LinkageError le) {
				throw le;
			}
			if (cause instanceof OutOfMemoryError oom) {
				throw oom;
			}
			long elapsedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startNs);
			return new MutantOutcome(point, MutationStatus.KILLED, elapsedMs,
					cause != null ? cause.getClass().getSimpleName() : "ExecutionException");
		} catch (InterruptedException ie) {
			Thread.currentThread().interrupt();
			throw new IllegalStateException("变异体探针执行被中断: " + point.id(), ie);
		} finally {
			exec.shutdownNow();
		}
	}

	private record ClassBoundMutant(Class<?> targetClass, MutationPoint point) {
	}
}
