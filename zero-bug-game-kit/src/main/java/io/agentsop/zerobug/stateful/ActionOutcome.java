package io.agentsop.zerobug.stateful;

import java.math.BigDecimal;
import java.math.BigInteger;
import java.util.Collections;
import java.util.Map;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 单步状态机动作执行返回结果。
 */
public final class ActionOutcome {

	private final int errorCode;
	private final boolean skipped;
	private final String summary;
	private final Map<String, Object> response;
	private final Object payload;

	private ActionOutcome(int errorCode, boolean skipped, String summary, Map<String, Object> response, Object payload) {
		this.errorCode = errorCode;
		this.skipped = skipped;
		this.summary = summary != null ? summary : "";
		this.response = response != null
				? RecordedStep.deepCopyUnmodifiableMap(response)
				: Collections.emptyMap();
		this.payload = payload;
	}

	public static ActionOutcome ok(String summary) {
		return new ActionOutcome(0, false, summary, Collections.emptyMap(), null);
	}

	public static ActionOutcome ok(String summary, Object payload) {
		return new ActionOutcome(0, false, summary, Collections.emptyMap(), payload);
	}

	public static ActionOutcome ofErrorCode(int errorCode, String summary) {
		return new ActionOutcome(errorCode, false, summary, Collections.emptyMap(), null);
	}

	public static ActionOutcome fromProtocolResponse(Map<String, Object> protoResponse) {
		if (protoResponse == null) {
			return new ActionOutcome(-1, false, "null protocol response", Collections.emptyMap(), null);
		}
		int code = extractErrorCode(protoResponse);
		String msg = String.valueOf(protoResponse.getOrDefault("errorName", code == 0 ? "ok" : ("err=" + code)));
		return new ActionOutcome(code, false, "err=" + code + "(" + msg + ")", protoResponse, null);
	}

	public static ActionOutcome fromResponseMap(Map<String, Object> response) {
		return fromProtocolResponse(response);
	}

	public static ActionOutcome skipped(String reason) {
		return new ActionOutcome(0, true, "SKIPPED: " + (reason != null ? reason : ""), Collections.emptyMap(), null);
	}

	public int getErrorCode() {
		return errorCode;
	}

	public boolean isSuccess() {
		return !skipped && errorCode == 0;
	}

	public boolean isSkipped() {
		return skipped;
	}

	public String getSummary() {
		return summary;
	}

	public Map<String, Object> getResponse() {
		return response;
	}

	@SuppressWarnings("unchecked")
	public <T> T getPayload() {
		return (T) payload;
	}

	public static int extractErrorCode(Map<String, Object> res) {
		if (res == null) {
			return -1;
		}
		Object raw = res.get("errorCode");
		if (raw instanceof Number n) {
			if (n instanceof Integer || n instanceof Short || n instanceof Byte || n instanceof AtomicInteger) {
				return n.intValue();
			}
			if (n instanceof Long || n instanceof AtomicLong) {
				long v = n.longValue();
				return (v >= Integer.MIN_VALUE && v <= Integer.MAX_VALUE) ? (int) v : -1;
			}
			if (n instanceof BigInteger bi) {
				try {
					return bi.intValueExact();
				} catch (ArithmeticException ignored) {
					return -1;
				}
			}
			if (n instanceof BigDecimal bd) {
				try {
					return bd.intValueExact();
				} catch (ArithmeticException ignored) {
					return -1;
				}
			}
			double d = n.doubleValue();
			if (!Double.isFinite(d) || d != Math.rint(d) || d < Integer.MIN_VALUE || d > Integer.MAX_VALUE) {
				return -1;
			}
			return (int) d;
		}
		if (raw instanceof String s) {
			try {
				return Integer.parseInt(s.trim());
			} catch (NumberFormatException ignored) {
				return -1;
			}
		}
		return -1;
	}

	@Override
	public String toString() {
		return summary.isEmpty() ? ("err=" + errorCode) : summary;
	}
}
