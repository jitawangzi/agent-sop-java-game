package io.agentsop.zerobug.stateful;

import java.util.Map;
import java.util.Objects;
import java.util.concurrent.Callable;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import io.agentsop.zerobug.spi.SwarmConfigSpi;

/**
 * TigerBeetle / FoundationDB 风格 Swarm 配置极小化变异执行器。
 */
public final class SwarmConfigMutator {

	private static final Logger log = LoggerFactory.getLogger(SwarmConfigMutator.class);

	public static final String PROP_DST_SEED = "dst.seed";
	public static final String PROP_PBT_SEED = "pbt.seed";

	private final SwarmConfigSpi swarmConfigSpi;

	public SwarmConfigMutator(SwarmConfigSpi swarmConfigSpi) {
		this.swarmConfigSpi = Objects.requireNonNull(swarmConfigSpi, "swarmConfigSpi 不允许为 null");
	}

	public static long resolveReplaySeed(long defaultSeed) {
		String raw = System.getProperty(PROP_DST_SEED);
		if (raw == null || raw.isBlank()) {
			raw = System.getProperty(PROP_PBT_SEED);
		}
		if (raw == null || raw.isBlank()) {
			return defaultSeed;
		}
		try {
			return Long.parseLong(raw.trim());
		} catch (NumberFormatException nfe) {
			log.warn("无效的种子系统属性 '{}', 拒绝回退", raw, nfe);
			throw new IllegalArgumentException("INVALID_SEED_PROPERTY: 无法解析种子值 '" + raw + "'", nfe);
		}
	}

	public void runWithMinimalLimits(long seed, Map<String, Integer> overrides, Runnable action) {
		Objects.requireNonNull(action, "action 不允许为 null");
		callWithMinimalLimits(seed, overrides, () -> {
			action.run();
			return null;
		});
	}

	public <R> R callWithMinimalLimits(long seed, Map<String, Integer> overrides, Callable<R> action) {
		Objects.requireNonNull(action, "action 不允许为 null");
		AutoCloseable restoreHandle = swarmConfigSpi.applyMinimalLimits(seed, overrides);
		Objects.requireNonNull(restoreHandle, "SwarmConfigSpi#applyMinimalLimits 返回的还原句柄不允许为 null");
		Throwable primaryFailure = null;
		try {
			return action.call();
		} catch (Throwable t) {
			primaryFailure = t;
			if (t instanceof RuntimeException re) {
				throw re;
			}
			if (t instanceof Error err) {
				throw err;
			}
			throw new IllegalStateException("Swarm 极小化作用域执行受检异常 seed=" + seed, t);
		} finally {
			try {
				restoreHandle.close();
			} catch (Throwable closeErr) {
				log.error("关闭 Swarm 配置还原句柄失败 seed={}", seed, closeErr);
				if (primaryFailure != null) {
					primaryFailure.addSuppressed(closeErr);
				} else {
					if (closeErr instanceof Error err) {
						throw err;
					}
					if (closeErr instanceof RuntimeException re) {
						throw re;
					}
					throw new IllegalStateException("关闭 Swarm 配置还原句柄失败 seed=" + seed, closeErr);
				}
			}
		}
	}
}
