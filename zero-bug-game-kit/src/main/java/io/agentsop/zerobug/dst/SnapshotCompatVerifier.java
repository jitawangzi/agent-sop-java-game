package io.agentsop.zerobug.dst;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;
import java.util.stream.Stream;

import io.agentsop.zerobug.core.QualityInvariantError;
import io.agentsop.zerobug.spi.PersistenceAndFaultSpi;

/**
 * 历史存档二进制/JSON 兼容语料库通用校验器（基于 {@link PersistenceAndFaultSpi}）。
 * 严禁空目录假绿灯；逐个读取语料样本并委托 SPI 执行冷反序列化与语义核验。
 */
public final class SnapshotCompatVerifier {

	public static final String CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN =
			QualityInvariantError.CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN;

	private final PersistenceAndFaultSpi persistenceSpi;

	public SnapshotCompatVerifier(PersistenceAndFaultSpi persistenceSpi) {
		this.persistenceSpi = Objects.requireNonNull(persistenceSpi, "persistenceSpi 不允许为 null");
	}

	public record CorpusVerificationReport(int totalSamples, List<String> verifiedSampleNames) {
	}

	public CorpusVerificationReport verifyCorpusDirectory(long entityId, Path corpusDir, String fileSuffix) throws IOException {
		Objects.requireNonNull(corpusDir, "corpusDir 不允许为 null");
		String suffix = fileSuffix == null ? "" : fileSuffix;
		if (!Files.isDirectory(corpusDir)) {
			throw new QualityInvariantError(
					CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN,
					entityId,
					"语料库目录不存在: " + corpusDir);
		}
		List<Path> samples;
		try (Stream<Path> stream = Files.list(corpusDir)) {
			samples = stream
					.filter(Files::isRegularFile)
					.filter(p -> suffix.isEmpty() || p.getFileName().toString().endsWith(suffix))
					.sorted()
					.toList();
		}
		if (samples.isEmpty()) {
			throw new QualityInvariantError(
					CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN,
					entityId,
					"语料库目录为空（拒绝空转假绿灯）: " + corpusDir);
		}
		List<String> verified = new ArrayList<>(samples.size());
		for (Path sample : samples) {
			byte[] rawBytes = Files.readAllBytes(sample);
			if (rawBytes.length == 0) {
				throw new QualityInvariantError(
						CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN,
						entityId,
						"空存档语料样本: " + sample.getFileName());
			}
			try {
				persistenceSpi.decodeAndVerifySnapshot(entityId, rawBytes);
				verified.add(sample.getFileName().toString());
			} catch (Throwable t) {
				VirtualMachineError vme = QualityInvariantError.findVirtualMachineErrorInChain(t);
				if (vme != null) {
					throw vme;
				}
				if (t instanceof IllegalStateException ise && ise.getMessage() != null
						&& (ise.getMessage().contains("HOST_GUARD_MODE_FORBIDDEN")
								|| ise.getMessage().contains("PRODUCTION_MODE_FORBIDDEN"))) {
					throw ise;
				}
				QualityInvariantError qie = QualityInvariantError.findInChain(t);
				if (qie != null && CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN.equals(qie.getInvariantCode())) {
					throw qie;
				}
				throw new QualityInvariantError(
						CODE_SNAPSHOT_BACKWARD_COMPAT_BROKEN,
						entityId,
						"样本 " + sample.getFileName() + " 冷反序列化兼容校验失败: " + t.getMessage(),
						t);
			}
		}
		return new CorpusVerificationReport(verified.size(), List.copyOf(verified));
	}
}
