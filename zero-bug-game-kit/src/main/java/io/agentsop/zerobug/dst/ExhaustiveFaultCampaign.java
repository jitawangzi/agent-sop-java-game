package io.agentsop.zerobug.dst;

import java.util.List;
import java.util.Objects;
import java.util.function.IntConsumer;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import io.agentsop.zerobug.core.QualityInvariantError;
import io.agentsop.zerobug.spi.InjectedCutPointFaultException;
import io.agentsop.zerobug.spi.PersistenceAndFaultSpi;

/**
 * SQLite 式第 k 副作用切点确定性穷举故障循环引擎（Pass 0 录制 N 个切点 + Pass 1..N 逐点狙击对账）。
 */
public final class ExhaustiveFaultCampaign {

	private static final Logger log = LoggerFactory.getLogger(ExhaustiveFaultCampaign.class);

	public static final String CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED =
			QualityInvariantError.CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED;

	private final PersistenceAndFaultSpi faultSpi;

	public ExhaustiveFaultCampaign(PersistenceAndFaultSpi faultSpi) {
		this.faultSpi = Objects.requireNonNull(faultSpi, "faultSpi 不允许为 null");
	}

	public record CampaignSummary(
			long seed,
			String faultKind,
			int totalCutPoints,
			int executedPasses,
			List<String> cutPointLabels) {
	}

	public CampaignSummary runExhaustive(
			long seed,
			long entityId,
			String faultKind,
			IntConsumer resetBeforePass,
			Runnable targetScenario,
			Runnable recoveryAndRetry,
			Runnable reconcileInvariant) {
		Objects.requireNonNull(faultKind, "faultKind 不允许为 null");
		Objects.requireNonNull(resetBeforePass, "resetBeforePass 不允许为 null");
		Objects.requireNonNull(targetScenario, "targetScenario 不允许为 null");
		Objects.requireNonNull(recoveryAndRetry, "recoveryAndRetry 不允许为 null");
		Objects.requireNonNull(reconcileInvariant, "reconcileInvariant 不允许为 null");

		resetBeforePass.accept(0);
		int totalCutPoints = faultSpi.recordFaultCutPoints(targetScenario);
		if (totalCutPoints <= 0) {
			throw new IllegalStateException(
					"NO_FAULT_CUT_POINTS_RECORDED: Pass 0 未录制到任何副作用切点，拒绝假绿灯 seed=" + seed);
		}
		verifyReconciliation(seed, entityId, faultKind, 0, totalCutPoints, "PASS_0_CLEAN", reconcileInvariant);

		List<String> labels = faultSpi.lastRecordedCutPointLabels();

		for (int k = 1; k <= totalCutPoints; k++) {
			String cutLabel = (k - 1 < labels.size()) ? labels.get(k - 1) : ("CUT_POINT_" + k);
			resetBeforePass.accept(k);
			boolean caughtExpectedFault = false;
			try {
				faultSpi.runWithFaultAt(k, faultKind, targetScenario);
			} catch (Throwable caught) {
				VirtualMachineError vme = QualityInvariantError.findVirtualMachineErrorInChain(caught);
				if (vme != null) {
					throw vme;
				}
				QualityInvariantError.InvariantErrorInfo inv = QualityInvariantError.findAnyInvariantInChain(caught);
				if (inv != null) {
					if (inv.original() instanceof Error err) {
						throw err;
					}
					if (inv.original() instanceof RuntimeException re) {
						throw re;
					}
					throw new QualityInvariantError(inv.invariantCode(), inv.entityId(), inv.contextSummary(), inv.original());
				}
				InjectedCutPointFaultException expectedFault = InjectedCutPointFaultException.findInChain(caught);
				if (expectedFault != null) {
					if (expectedFault.cutPointIndex() != k
							|| (k - 1 < labels.size() && !cutLabel.equals(expectedFault.cutPointLabel()))
							|| !faultKind.equals(expectedFault.faultKind())) {
						throw new QualityInvariantError(
								CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
								entityId,
								"seed=" + seed + ", faultKind=" + faultKind
										+ ", cutPoint=" + k + "/" + totalCutPoints
										+ ", expectedLabel=" + cutLabel
										+ ", actualIndex=" + expectedFault.cutPointIndex()
										+ ", actualLabel=" + expectedFault.cutPointLabel()
										+ ", phase=FAULT_INJECTION, detail=切点注入漂移",
								expectedFault);
					}
					log.debug("穷举循环命中第 {}/{} 切点故障 label={} kind={}",
							k, totalCutPoints, cutLabel, faultKind, expectedFault);
					caughtExpectedFault = true;
				} else {
					log.error("穷举循环在第 {}/{} 切点执行阶段抛出非预期异常 label={} kind={}",
							k, totalCutPoints, cutLabel, faultKind, caught);
					throw new QualityInvariantError(
							CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
							entityId,
							"seed=" + seed + ", faultKind=" + faultKind
									+ ", cutPoint=" + k + "/" + totalCutPoints
									+ ", label=" + cutLabel
									+ ", phase=FAULT_INJECTION, detail=" + caught.getMessage(),
							caught);
				}
			}
			if (!caughtExpectedFault) {
				throw new QualityInvariantError(
						CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
						entityId,
						"seed=" + seed + ", faultKind=" + faultKind
								+ ", cutPoint=" + k + "/" + totalCutPoints
								+ ", label=" + cutLabel
								+ ", phase=FAULT_INJECTION, detail=预期切点故障被业务吞没未抛出");
			}

			try {
				recoveryAndRetry.run();
			} catch (Throwable recoveryErr) {
				VirtualMachineError vme = QualityInvariantError.findVirtualMachineErrorInChain(recoveryErr);
				if (vme != null) {
					throw vme;
				}
				QualityInvariantError.InvariantErrorInfo recInv = QualityInvariantError.findAnyInvariantInChain(recoveryErr);
				if (recInv != null) {
					if (recInv.original() instanceof Error err) {
						throw err;
					}
					if (recInv.original() instanceof RuntimeException re) {
						throw re;
					}
					throw new QualityInvariantError(recInv.invariantCode(), recInv.entityId(), recInv.contextSummary(), recInv.original());
				}
				log.error("穷举循环在第 {}/{} 切点恢复/重试阶段失败 label={} kind={}",
						k, totalCutPoints, cutLabel, faultKind, recoveryErr);
				throw new QualityInvariantError(
						CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
						entityId,
						"seed=" + seed + ", faultKind=" + faultKind
								+ ", cutPoint=" + k + "/" + totalCutPoints
								+ ", label=" + cutLabel
								+ ", phase=RECOVERY_RETRY, detail=" + recoveryErr.getMessage(),
						recoveryErr);
			}

			verifyReconciliation(seed, entityId, faultKind, k, totalCutPoints, cutLabel, reconcileInvariant);
		}

		return new CampaignSummary(seed, faultKind, totalCutPoints, totalCutPoints, labels);
	}

	private static void verifyReconciliation(
			long seed,
			long entityId,
			String faultKind,
			int cutPoint,
			int totalCutPoints,
			String cutLabel,
			Runnable reconcileInvariant) {
		try {
			reconcileInvariant.run();
		} catch (QualityInvariantError qie) {
			if (CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED.equals(qie.getInvariantCode())) {
				throw qie;
			}
			log.error("第 {}/{} 切点对账触发底层架构不变量违背 seed={} label={}",
					cutPoint, totalCutPoints, seed, cutLabel, qie);
			throw new QualityInvariantError(
					CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
					entityId,
					"seed=" + seed + ", faultKind=" + faultKind
							+ ", cutPoint=" + cutPoint + "/" + totalCutPoints
							+ ", label=" + cutLabel
							+ ", innerCode=" + qie.getInvariantCode()
							+ ", detail=" + qie.getContextSummary(),
					qie);
		} catch (Throwable t) {
			VirtualMachineError vme = QualityInvariantError.findVirtualMachineErrorInChain(t);
			if (vme != null) {
				throw vme;
			}
			QualityInvariantError.InvariantErrorInfo innerInv = QualityInvariantError.findAnyInvariantInChain(t);
			if (innerInv != null) {
				log.error("第 {}/{} 切点对账触发底层架构不变量违背 seed={} label={}",
						cutPoint, totalCutPoints, seed, cutLabel, innerInv.original());
				throw new QualityInvariantError(
						CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
						entityId,
						"seed=" + seed + ", faultKind=" + faultKind
								+ ", cutPoint=" + cutPoint + "/" + totalCutPoints
								+ ", label=" + cutLabel
								+ ", innerCode=" + innerInv.invariantCode()
								+ ", detail=" + innerInv.contextSummary(),
						innerInv.original());
			}
			log.error("第 {}/{} 切点总账与状态守恒对账失败 seed={} label={} kind={}",
					cutPoint, totalCutPoints, seed, cutLabel, faultKind, t);
			throw new QualityInvariantError(
					CODE_EXHAUSTIVE_FAULT_RECONCILIATION_FAILED,
					entityId,
					"seed=" + seed + ", faultKind=" + faultKind
							+ ", cutPoint=" + cutPoint + "/" + totalCutPoints
							+ ", label=" + cutLabel
							+ ", detail=" + t.getMessage(),
					t);
		}
	}
}
