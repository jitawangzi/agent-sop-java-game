package io.agentsop.zerobug.dst;

import java.util.Objects;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

import io.agentsop.zerobug.core.QualityInvariantError;

/**
 * Orleans / Skynet 式虚拟 Actor 离线驱逐与在途异步回调对撞验证器（{@code EVIL_EVICT_PLAYER_DURING_INFLIGHT}）。
 * 零框架依赖，直接在纯 JDK 25 {@link DeterministicEventScheduler} 上确定性复现跨节点与纯离线幽灵写回对撞。
 */
public final class ActorEvictionCollisionHarness {

	private static final Logger log = LoggerFactory.getLogger(ActorEvictionCollisionHarness.class);

	public static final String CODE_ACTOR_EVICTION_INFLIGHT_CORRUPTION =
			QualityInvariantError.CODE_ACTOR_EVICTION_INFLIGHT_CORRUPTION;

	public static final class SimulatedActorStore {
		private long persistedGold;
		private long persistedVersion;
		private int persistedWrites;
		private String activeNodeId;
		private long activeEpoch;
		private ActorActivation activeActivation;
		private long activeMemoryGold;
		private boolean ghostWriteDetected;

		public SimulatedActorStore(long initialGold) {
			this.persistedGold = initialGold;
			this.persistedVersion = 1L;
			this.persistedWrites = 0;
		}

		public ActorActivation activateOnNode(String nodeId) {
			Objects.requireNonNull(nodeId, "nodeId 不允许为 null");
			if (this.activeActivation != null) {
				this.activeActivation.evicted = true;
			}
			this.activeEpoch++;
			this.activeNodeId = nodeId;
			this.activeMemoryGold = this.persistedGold;
			ActorActivation next = new ActorActivation(nodeId, this.activeEpoch, this.persistedGold, this.persistedVersion);
			this.activeActivation = next;
			return next;
		}

		public void evict(ActorActivation activation) {
			Objects.requireNonNull(activation, "activation 不允许为 null");
			if (activation.epoch == this.activeEpoch && activation.nodeId.equals(this.activeNodeId)) {
				this.persistedGold = activation.memoryGold;
				this.persistedVersion++;
				this.persistedWrites++;
				activation.evicted = true;
				this.activeNodeId = null;
				this.activeActivation = null;
			}
		}

		public void applyAndPersist(ActorActivation activation, long deltaGold) {
			Objects.requireNonNull(activation, "activation 不允许为 null");
			if (activation.evicted || activation.epoch != this.activeEpoch
					|| !activation.nodeId.equals(this.activeNodeId)) {
				this.ghostWriteDetected = true;
				throw new IllegalStateException(
						"STALE_ACTIVATION_WRITE_REJECTED: evicted=" + activation.evicted
								+ ", staleEpoch=" + activation.epoch + ", activeEpoch=" + this.activeEpoch);
			}
			activation.memoryGold += deltaGold;
			this.persistedGold = activation.memoryGold;
			this.persistedVersion++;
			this.persistedWrites++;
			this.activeMemoryGold = activation.memoryGold;
		}

		public boolean onInFlightCallbackArrived(ActorActivation staleActivation, long callbackDelta, boolean fenced) {
			if (fenced) {
				boolean stillOwner = !staleActivation.evicted
						&& staleActivation.epoch == this.activeEpoch
						&& staleActivation.nodeId.equals(this.activeNodeId);
				if (!stillOwner) {
					log.debug("Actor 围栏拦截滞后回调 staleNode={} staleEpoch={} activeNode={} activeEpoch={}",
							staleActivation.nodeId, staleActivation.epoch, activeNodeId, activeEpoch);
					return false;
				}
				applyAndPersist(staleActivation, callbackDelta);
				return true;
			}
			staleActivation.memoryGold += callbackDelta;
			if (staleActivation.evicted || staleActivation.epoch != this.activeEpoch) {
				this.ghostWriteDetected = true;
			}
			this.persistedGold = staleActivation.memoryGold;
			this.persistedVersion++;
			this.persistedWrites++;
			return true;
		}

		public long persistedGold() {
			return persistedGold;
		}

		public long persistedVersion() {
			return persistedVersion;
		}

		public int persistedWrites() {
			return persistedWrites;
		}

		public String activeNodeId() {
			return activeNodeId;
		}

		public long activeEpoch() {
			return activeEpoch;
		}

		public long activeMemoryGold() {
			return activeMemoryGold;
		}

		public boolean ghostWriteDetected() {
			return ghostWriteDetected;
		}
	}

	public static final class ActorActivation {
		private final String nodeId;
		private final long epoch;
		private long memoryGold;
		private final long loadedVersion;
		private boolean evicted;

		private ActorActivation(String nodeId, long epoch, long memoryGold, long loadedVersion) {
			this.nodeId = nodeId;
			this.epoch = epoch;
			this.memoryGold = memoryGold;
			this.loadedVersion = loadedVersion;
		}

		public String nodeId() {
			return nodeId;
		}

		public long epoch() {
			return epoch;
		}

		public long memoryGold() {
			return memoryGold;
		}

		public long loadedVersion() {
			return loadedVersion;
		}

		public boolean evicted() {
			return evicted;
		}
	}

	public record EvictionCollisionResult(
			long seed,
			long playerId,
			String sourceNode,
			String targetNode,
			long expectedNodeBGold,
			long actualPersistedGold,
			boolean staleCallbackApplied) {
	}

	public EvictionCollisionResult runEvictionInFlightCollision(
			DeterministicEventScheduler scheduler,
			long playerId,
			long initialGold,
			long inFlightDelta,
			long nodeBWriteDelta,
			boolean fenced) {
		Objects.requireNonNull(scheduler, "scheduler 不允许为 null");
		String sourceNode = "GameServer-1";
		String targetNode = "GameServer-2";

		SimulatedActorStore store = new SimulatedActorStore(initialGold);
		ActorActivation nodeAActivation = store.activateOnNode(sourceNode);

		boolean[] staleApplied = new boolean[] { false };
		scheduler.scheduleAfter(50L, "EVIL_EVICT_STALE_CALLBACK", () -> {
			staleApplied[0] = store.onInFlightCallbackArrived(nodeAActivation, inFlightDelta, fenced);
		});

		ActorActivation[] nodeBHolder = new ActorActivation[1];
		scheduler.scheduleAfter(10L, "EVIL_EVICT_AND_RELOGIN_NODE_B", () -> {
			store.evict(nodeAActivation);
			ActorActivation nodeBActivation = store.activateOnNode(targetNode);
			store.applyAndPersist(nodeBActivation, nodeBWriteDelta);
			nodeBHolder[0] = nodeBActivation;
		});

		scheduler.drainAll();

		long expectedNodeBGold = initialGold + nodeBWriteDelta;
		long actualPersistedGold = store.persistedGold();
		long activeMemoryGold = store.activeMemoryGold();

		if (store.ghostWriteDetected() || actualPersistedGold != expectedNodeBGold || activeMemoryGold != expectedNodeBGold) {
			String summary = "seed=" + scheduler.seed()
					+ ", playerId=" + playerId
					+ ", sourceNode=" + sourceNode
					+ ", targetNode=" + targetNode
					+ ", ghostWriteDetected=" + store.ghostWriteDetected()
					+ ", staleCallbackApplied=" + staleApplied[0]
					+ ", expectedNodeBGold=" + expectedNodeBGold
					+ ", actualPersistedGold=" + actualPersistedGold
					+ ", activeMemoryGold=" + activeMemoryGold
					+ ", nodeBEpoch=" + (nodeBHolder[0] != null ? nodeBHolder[0].epoch() : -1L);
			log.error("EVIL_EVICT_PLAYER_DURING_INFLIGHT 检出幽灵写入或新节点污染: {}", summary);
			throw new QualityInvariantError(CODE_ACTOR_EVICTION_INFLIGHT_CORRUPTION, playerId, summary);
		}

		return new EvictionCollisionResult(
				scheduler.seed(),
				playerId,
				sourceNode,
				targetNode,
				expectedNodeBGold,
				actualPersistedGold,
				staleApplied[0]);
	}

	public EvictionCollisionResult runPureOfflineEvictionInFlightCollision(
			DeterministicEventScheduler scheduler,
			long playerId,
			long initialGold,
			long inFlightDelta,
			boolean fenced) {
		Objects.requireNonNull(scheduler, "scheduler 不允许为 null");
		String sourceNode = "GameServer-1";
		SimulatedActorStore store = new SimulatedActorStore(initialGold);
		ActorActivation nodeAActivation = store.activateOnNode(sourceNode);
		int[] writesAfterEvictRef = new int[] { 0 };
		boolean[] staleApplied = new boolean[] { false };

		scheduler.scheduleAfter(10L, "EVIL_PURE_OFFLINE_EVICT", () -> {
			store.evict(nodeAActivation);
			writesAfterEvictRef[0] = store.persistedWrites();
		});
		scheduler.scheduleAfter(50L, "EVIL_PURE_OFFLINE_STALE_CALLBACK", () -> {
			staleApplied[0] = store.onInFlightCallbackArrived(nodeAActivation, inFlightDelta, fenced);
		});
		scheduler.drainAll();

		if (store.ghostWriteDetected() || store.persistedGold() != initialGold
				|| store.persistedWrites() != writesAfterEvictRef[0]) {
			String summary = "seed=" + scheduler.seed()
					+ ", playerId=" + playerId
					+ ", mode=PURE_OFFLINE_EVICT"
					+ ", ghostWriteDetected=" + store.ghostWriteDetected()
					+ ", staleCallbackApplied=" + staleApplied[0]
					+ ", expectedGold=" + initialGold
					+ ", actualPersistedGold=" + store.persistedGold();
			log.error("EVIL_PURE_OFFLINE_EVICT 检出僵尸唤醒落盘: {}", summary);
			throw new QualityInvariantError(CODE_ACTOR_EVICTION_INFLIGHT_CORRUPTION, playerId, summary);
		}
		return new EvictionCollisionResult(
				scheduler.seed(), playerId, sourceNode, "<OFFLINE>",
				initialGold, store.persistedGold(), staleApplied[0]);
	}
}
