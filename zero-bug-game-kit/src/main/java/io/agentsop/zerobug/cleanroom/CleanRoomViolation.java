package io.agentsop.zerobug.cleanroom;

import java.util.Objects;

/**
 * 双盲净室 AST 隔离门禁单条违规证据。
 */
public record CleanRoomViolation(
		CleanRoomViolationKind kind,
		String fileName,
		int line,
		String message) {

	public CleanRoomViolation {
		Objects.requireNonNull(kind, "kind 不允许为 null");
		fileName = fileName == null ? "<unknown>" : fileName;
		message = message == null ? "" : message;
	}
}
