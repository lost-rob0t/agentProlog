export const PROTOCOL_VERSION = 1;

export const TOOLS_OPERATIONS = new Set(["tools.list", "tools.configure", "tools.invoke"]);

export const TOOL_ERROR_CODES = Object.freeze({
  TOOL_NOT_FOUND: "tool_not_found",
  TOOL_SCHEMA_MISMATCH: "tool_schema_mismatch",
  TOOL_CONFIGURATION_REJECTED: "tool_configuration_rejected",
  TOOL_NOT_CONFIGURED: "tool_not_configured",
  WORKSPACE_ESCAPE: "workspace_escape",
  OUTPUT_LIMIT_EXCEEDED: "output_limit_exceeded",
});

export const MAX_FRAME_BYTES = 1_048_576;
export const MAX_STRING_LENGTH = 65_536;
export const MAX_ARRAY_LENGTH = 1_000;
export const MAX_OBJECT_DEPTH = 8;

export const FORBIDDEN_PAYLOAD_KEYS = Object.freeze([
  "goal",
  "call",
  "code",
  "shell",
  "command_line",
]);

export class ProtocolError extends Error {
  constructor(code, message) {
    super(message);
    this.name = "ProtocolError";
    this.code = code;
  }
}

function requireString(frame, key) {
  if (typeof frame[key] !== "string" || frame[key].length === 0) {
    throw new ProtocolError("malformed_frame", `${key} must be a non-empty string`);
  }
}

function frameByteLength(frame) {
  try {
    return Buffer.byteLength(JSON.stringify(frame), "utf8");
  } catch {
    throw new ProtocolError("malformed_frame", "frame is not JSON-serializable");
  }
}

function checkBounds(value, depth = 0, seen = new Set()) {
  if (depth > MAX_OBJECT_DEPTH) {
    throw new ProtocolError("malformed_frame", "frame exceeds maximum object depth");
  }
  if (typeof value === "string" && value.length > MAX_STRING_LENGTH) {
    throw new ProtocolError("malformed_frame", "frame string exceeds maximum length");
  }
  if (Array.isArray(value)) {
    if (value.length > MAX_ARRAY_LENGTH) {
      throw new ProtocolError("malformed_frame", "frame array exceeds maximum length");
    }
    if (seen.has(value)) return;
    seen.add(value);
    for (const item of value) checkBounds(item, depth + 1, seen);
    return;
  }
  if (value !== null && typeof value === "object") {
    if (seen.has(value)) return;
    seen.add(value);
    for (const nested of Object.values(value)) checkBounds(nested, depth + 1, seen);
  }
}

function checkForbiddenKeys(value, seen = new Set()) {
  if (Array.isArray(value)) {
    if (seen.has(value)) return;
    seen.add(value);
    for (const item of value) checkForbiddenKeys(item, seen);
    return;
  }
  if (value !== null && typeof value === "object") {
    if (seen.has(value)) return;
    seen.add(value);
    for (const [key, nested] of Object.entries(value)) {
      if (FORBIDDEN_PAYLOAD_KEYS.includes(key)) {
        throw new ProtocolError("malformed_frame", `forbidden payload key: ${key}`);
      }
      checkForbiddenKeys(nested, seen);
    }
  }
}

function checkDeadline(frame) {
  if (frame.deadline_ms === undefined) return;
  if (!Number.isInteger(frame.deadline_ms) || frame.deadline_ms < 100 || frame.deadline_ms > 120_000) {
    throw new ProtocolError("malformed_frame", "deadline_ms must be an integer between 100 and 120000");
  }
}

export function validateToolsRequest(frame, capabilities = {}) {
  if (!frame || typeof frame !== "object" || Array.isArray(frame)) {
    throw new ProtocolError("malformed_frame", "request must be an object");
  }
  if (frame.version !== PROTOCOL_VERSION) {
    throw new ProtocolError("protocol_mismatch", `unsupported protocol version: ${frame.version}`);
  }
  requireString(frame, "request_id");
  requireString(frame, "session_id");
  requireString(frame, "operation");

  if (frameByteLength(frame) > MAX_FRAME_BYTES) {
    throw new ProtocolError("malformed_frame", "frame exceeds maximum byte size");
  }
  checkBounds(frame);
  checkForbiddenKeys(frame);
  checkDeadline(frame);

  if (TOOLS_OPERATIONS.has(frame.operation)) {
    if (capabilities.tools !== true) {
      throw new ProtocolError("capability_unavailable", "prolog-rlm tools API is not available");
    }
    return frame;
  }
  throw new ProtocolError("unknown_operation", `operation is not allow-listed: ${frame.operation}`);
}
