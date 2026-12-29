package io.agentsop.zerobug.view;

import java.util.List;
import java.util.Objects;
import java.util.function.UnaryOperator;

import com.google.protobuf.Message;

import io.agentsop.zerobug.core.QualityInvariantError;
import io.agentsop.zerobug.spi.ProtocolAndViewSpi;
import io.agentsop.zerobug.spi.ProtocolDispatchResult;

/**
 * 通用客户端三态视图全等预言机内核。
 * 核验 {@code View A (增量折叠) == View B (内存重登) == View C (持久化冷重载)}，
 * 并在校验前后自动执行实体级内生不变量自检。
 *
 * @param <TView> 规范化客户端视图类型
 */
public final class ClientViewEquivalenceOracle<TView> {

	public static final String CODE_CLIENT_VIEW_TRI_STATE_MISMATCH = QualityInvariantError.CODE_CLIENT_VIEW_TRI_STATE_MISMATCH;
	public static final String MISMATCH_A_VS_B = "VIEW_A_VS_B_MISMATCH";
	public static final String MISMATCH_B_VS_C = "VIEW_B_VS_C_MISMATCH";
	public static final String MISMATCH_A_VS_C = "VIEW_A_VS_C_MISMATCH";
	public static final int MAX_REPORTED_DIFFS = 50;

	private final ProtocolAndViewSpi<TView> protocolSpi;
	private final ClientViewFolder<TView> folder;
	private final ClientViewDiffer<TView> differ;

	private long entityId;
	private TView viewA;
	private int stepCount;
	private boolean initialized;

	public ClientViewEquivalenceOracle(ProtocolAndViewSpi<TView> protocolSpi, ClientViewFolder<TView> folder) {
		this(protocolSpi, folder, ClientViewDiffer.structuralDefault());
	}

	public ClientViewEquivalenceOracle(
			ProtocolAndViewSpi<TView> protocolSpi,
			ClientViewFolder<TView> folder,
			ClientViewDiffer<TView> differ) {
		this.protocolSpi = Objects.requireNonNull(protocolSpi, "protocolSpi 不允许为 null");
		this.folder = Objects.requireNonNull(folder, "folder 不允许为 null");
		this.differ = Objects.requireNonNull(differ, "differ 不允许为 null");
	}

	public void initialize(long entityId, TView initialView) {
		if (entityId <= 0L) {
			throw new IllegalArgumentException("entityId 必须大于 0，实际值=" + entityId);
		}
		this.entityId = entityId;
		this.viewA = Objects.requireNonNull(initialView, "initialView 不允许为 null");
		this.stepCount = 0;
		this.initialized = true;
	}

	public TView initializeFromRelogin(long entityId) {
		if (entityId <= 0L) {
			throw new IllegalArgumentException("entityId 必须大于 0，实际值=" + entityId);
		}
		TView initialView = protocolSpi.captureReloginFullView(entityId);
		initialize(entityId, initialView);
		return initialView;
	}

	public ProtocolDispatchResult dispatchOnly(int msgId, Message request) {
		ensureInitialized();
		Objects.requireNonNull(request, "request 不允许为 null");
		ProtocolDispatchResult result = protocolSpi.sendProtocol(entityId, msgId, request);
		Objects.requireNonNull(result, "protocolSpi.sendProtocol 返回值不允许为 null");
		TView nextView = folder.fold(viewA, msgId, request, result);
		this.viewA = Objects.requireNonNull(nextView, "folder.fold 返回的新视图不允许为 null");
		this.stepCount++;
		return result;
	}

	public ProtocolDispatchResult dispatchAndVerify(int msgId, Message request) {
		ProtocolDispatchResult result = dispatchOnly(msgId, request);
		verifyTriStateEquivalence();
		return result;
	}

	public TView applyExternalViewUpdate(UnaryOperator<TView> updater) {
		ensureInitialized();
		Objects.requireNonNull(updater, "updater 不允许为 null");
		TView updated = updater.apply(viewA);
		this.viewA = Objects.requireNonNull(updated, "updater 返回的新视图不允许为 null");
		return this.viewA;
	}

	public TriStateComparisonReport<TView> verifyTriStateEquivalence() {
		ensureInitialized();

		protocolSpi.assertEntityInvariants(entityId);

		TView viewB = Objects.requireNonNull(
				protocolSpi.captureReloginFullView(entityId),
				"protocolSpi.captureReloginFullView 返回值不允许为 null");
		TView viewC = Objects.requireNonNull(
				protocolSpi.coldReloadAndCaptureFullView(entityId),
				"protocolSpi.coldReloadAndCaptureFullView 返回值不允许为 null");

		List<String> diffsAB = normalizeDiffs(differ.diff(viewA, viewB));
		List<String> diffsBC = normalizeDiffs(differ.diff(viewB, viewC));
		List<String> diffsAC = (diffsAB.isEmpty() && diffsBC.isEmpty())
				? normalizeDiffs(differ.diff(viewA, viewC))
				: List.of();

		if (diffsAB.isEmpty() && diffsBC.isEmpty() && diffsAC.isEmpty()) {
			protocolSpi.assertEntityInvariants(entityId);
			return new TriStateComparisonReport<>(entityId, stepCount, viewA, viewB, viewC);
		}

		String summary = formatMismatchSummary(diffsAB, diffsBC, diffsAC);
		throw new QualityInvariantError(CODE_CLIENT_VIEW_TRI_STATE_MISMATCH, entityId, summary);
	}

	public TView currentViewA() {
		ensureInitialized();
		return viewA;
	}

	public int getStepCount() {
		return stepCount;
	}

	public long getEntityId() {
		return entityId;
	}

	private void ensureInitialized() {
		if (!initialized) {
			throw new IllegalStateException("ClientViewEquivalenceOracle 尚未初始化，请先调用 initialize 或 initializeFromRelogin");
		}
	}

	private static List<String> normalizeDiffs(List<String> rawDiffs) {
		return Objects.requireNonNull(rawDiffs, "differ.diff 返回值不允许为 null");
	}

	private String formatMismatchSummary(List<String> diffsAB, List<String> diffsBC, List<String> diffsAC) {
		StringBuilder sb = new StringBuilder();
		sb.append("stepsFolded=").append(stepCount);
		if (!diffsAB.isEmpty() && diffsBC.isEmpty()) {
			appendSection(sb, MISMATCH_A_VS_B, diffsAB);
		} else if (diffsAB.isEmpty() && !diffsBC.isEmpty()) {
			appendSection(sb, MISMATCH_B_VS_C, diffsBC);
		} else if (!diffsAB.isEmpty() && !diffsBC.isEmpty()) {
			appendSection(sb, MISMATCH_A_VS_B, diffsAB);
			appendSection(sb, MISMATCH_B_VS_C, diffsBC);
		} else {
			appendSection(sb, MISMATCH_A_VS_C, diffsAC);
		}
		return sb.toString();
	}

	private static void appendSection(StringBuilder sb, String tag, List<String> diffs) {
		sb.append("; ").append(tag).append("(count=").append(diffs.size()).append(")=[");
		int limit = Math.min(diffs.size(), MAX_REPORTED_DIFFS);
		for (int i = 0; i < limit; i++) {
			if (i > 0) {
				sb.append(" | ");
			}
			sb.append(diffs.get(i));
		}
		if (diffs.size() > MAX_REPORTED_DIFFS) {
			sb.append(" | ...(+").append(diffs.size() - MAX_REPORTED_DIFFS).append(" more)");
		}
		sb.append(']');
	}
}
