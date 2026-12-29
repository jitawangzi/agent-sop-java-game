package io.agentsop.zerobug.arch;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Objects;
import java.util.Set;

/**
 * 历史债棘轮基线存储器（Ratchet Baseline）：
 * 允许存量基线登记在册，只允许只减不增；任何超出基线的新增违规立即 Fail-Closed 拦截。
 */
public final class FrozenBaselineStore {

	private final Set<String> allowedFingerprints;

	public FrozenBaselineStore(Set<String> allowedFingerprints) {
		this.allowedFingerprints = allowedFingerprints == null
				? Set.of()
				: Set.copyOf(allowedFingerprints);
	}

	public static FrozenBaselineStore empty() {
		return new FrozenBaselineStore(Set.of());
	}

	public static FrozenBaselineStore load(Path filePath) throws IOException {
		Objects.requireNonNull(filePath, "filePath 不允许为 null");
		if (!Files.exists(filePath)) {
			return empty();
		}
		Set<String> lines = new LinkedHashSet<>();
		for (String line : Files.readAllLines(filePath, StandardCharsets.UTF_8)) {
			String trimmed = line.trim();
			if (!trimmed.isEmpty() && !trimmed.startsWith("#")) {
				lines.add(trimmed);
			}
		}
		return new FrozenBaselineStore(lines);
	}

	public List<ArchViolation> findNewViolations(List<ArchViolation> currentViolations) {
		List<ArchViolation> fresh = new ArrayList<>();
		if (currentViolations == null) {
			return fresh;
		}
		for (ArchViolation v : currentViolations) {
			if (!allowedFingerprints.contains(v.fingerprint())) {
				fresh.add(v);
			}
		}
		return List.copyOf(fresh);
	}

	public int baselineSize() {
		return allowedFingerprints.size();
	}
}
