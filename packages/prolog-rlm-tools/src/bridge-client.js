import { PROTOCOL_VERSION, ProtocolError, validateToolsRequest } from "./tools-protocol.js";

const DEFAULT_GENERATOR_CAPABILITIES = Object.freeze({ tools: true });

function requireNonEmptyString(value, field) {
  if (typeof value !== "string" || value.length === 0) {
    throw new ProtocolError("malformed_frame", `${field} must be a non-empty string`);
  }
}

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

export function createToolsClient(transport, { capabilities = DEFAULT_GENERATOR_CAPABILITIES, defaults = {} } = {}) {
  if (!transport || typeof transport.request !== "function") {
    throw new ProtocolError("malformed_frame", "transport.request(frame) is required");
  }

  const counter = { value: 0 };

  function nextRequestId() {
    counter.value += 1;
    return `req-${counter.value}`;
  }

  function nextSessionId() {
    counter.value += 1;
    return `session-${counter.value}`;
  }

  function buildFrame(operation, payload, { sessionId, requestId, deadlineMs } = {}) {
    const sid = sessionId ?? defaults.sessionId ?? nextSessionId();
    const rid = requestId ?? defaults.requestId ?? nextRequestId();
    requireNonEmptyString(sid, "session_id");
    requireNonEmptyString(rid, "request_id");
    const frame = {
      version: PROTOCOL_VERSION,
      request_id: rid,
      session_id: sid,
      operation,
      payload,
    };
    if (deadlineMs !== undefined) frame.deadline_ms = deadlineMs;
    return validateToolsRequest(frame, capabilities);
  }

  async function request(operation, payload, options) {
    const frame = buildFrame(operation, payload, options);
    const response = await transport.request(frame);
    if (!response || typeof response !== "object" || Array.isArray(response)) {
      throw new ProtocolError("malformed_frame", "transport response must be an object");
    }
    if (response.status && response.status !== "ok") {
      if (response.status === "denied") {
        const error = new ProtocolError("runtime_denied", response.error?.message ?? "runtime_denied");
        error.details = response.error;
        throw error;
      }
      throw new ProtocolError(`runtime_${response.status}`, response.error?.message ?? String(response.status));
    }
    if (response.error && typeof response.error === "object" && typeof response.error.message === "string") {
      throw new ProtocolError("runtime_denied", response.error.message);
    }
    return response;
  }

  const client = {
    async list(options = {}) {
      const { sessionId, requestId, deadlineMs } = options ?? {};
      return request("tools.list", { filter: options.filter ?? {} }, { sessionId, requestId, deadlineMs });
    },

    async configure(toolName, config, options = {}) {
      requireNonEmptyString(toolName, "tool_name");
      if (!isPlainObject(config)) {
        throw new ProtocolError("malformed_frame", "config must be an object");
      }
      const opts = options ?? {};
      const { sessionId, requestId, deadlineMs } = opts;
      return request("tools.configure", { tool_name: toolName, config }, { sessionId, requestId, deadlineMs });
    },

    async invoke(toolName, args, options = {}) {
      requireNonEmptyString(toolName, "tool_name");
      if (!isPlainObject(args)) {
        throw new ProtocolError("malformed_frame", "args must be an object");
      }
      const opts = options ?? {};
      const { sessionId, requestId, deadlineMs } = opts;
      return request("tools.invoke", { tool_name: toolName, args }, { sessionId, requestId, deadlineMs });
    },
  };

  return Object.freeze(client);
}
