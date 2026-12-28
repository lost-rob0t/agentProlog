import assert from "node:assert/strict";
import test from "node:test";
import { PROTOCOL_VERSION, TOOLS_OPERATIONS, validateToolsRequest } from "../src/tools-protocol.js";

function toolsFrame(overrides = {}) {
  return {
    version: PROTOCOL_VERSION,
    request_id: "req-1",
    session_id: "session-1",
    operation: "tools.list",
    payload: {},
    ...overrides,
  };
}

test("allows only TOOLS_OPERATIONS", () => {
  assert.deepEqual([...TOOLS_OPERATIONS].sort(), ["tools.configure", "tools.invoke", "tools.list"]);
});

test("accepts a valid tools.list frame when tools capability is present", () => {
  const frame = toolsFrame();
  assert.equal(validateToolsRequest(frame, { tools: true }), frame);
});

test("rejects unknown operation", () => {
  assert.throws(
    () => validateToolsRequest(toolsFrame({ operation: "tools.call" }), { tools: true }),
    error => error.code === "unknown_operation",
  );
});

test("rejects unknown protocol version", () => {
  assert.throws(
    () => validateToolsRequest(toolsFrame({ version: 2 }), { tools: true }),
    error => error.code === "protocol_mismatch",
  );
  assert.throws(
    () => validateToolsRequest(toolsFrame({ version: 99 }), { tools: true }),
    error => error.code === "protocol_mismatch",
  );
});

test("gates tools operations on capability_unavailable unless capabilities.tools===true", () => {
  assert.throws(() => validateToolsRequest(toolsFrame()), error => error.code === "capability_unavailable");
  assert.throws(() => validateToolsRequest(toolsFrame(), {}), error => error.code === "capability_unavailable");
  assert.throws(() => validateToolsRequest(toolsFrame(), { tools: false }), error => error.code === "capability_unavailable");
  assert.throws(
    () => validateToolsRequest(toolsFrame({ operation: "tools.invoke" }), { other: true }),
    error => error.code === "capability_unavailable",
  );
});

test("rejects forbidden payload keys as malformed_frame", () => {
  for (const key of ["goal", "call", "code", "shell", "command_line"]) {
    assert.throws(
      () => validateToolsRequest(toolsFrame({ payload: { [key]: "x" } }), { tools: true }),
      error => error.code === "malformed_frame",
      `forbidden key ${key} should be rejected`,
    );
  }
  assert.throws(
    () => validateToolsRequest(toolsFrame({ payload: { nested: { goal: "x" } } }), { tools: true }),
    error => error.code === "malformed_frame",
  );
});

test("rejects frames exceeding byte cap", () => {
  const huge = "x".repeat(1_100_000);
  assert.throws(
    () => validateToolsRequest(toolsFrame({ payload: { data: huge } }), { tools: true }),
    error => error.code === "malformed_frame",
  );
});

test("rejects frames exceeding depth cap", () => {
  let nested = {};
  let current = nested;
  for (let i = 0; i < 20; i += 1) {
    current.next = {};
    current = current.next;
  }
  assert.throws(
    () => validateToolsRequest(toolsFrame({ payload: nested }), { tools: true }),
    error => error.code === "malformed_frame",
  );
});

test("rejects empty request_id/session_id/operation", () => {
  assert.throws(() => validateToolsRequest(toolsFrame({ request_id: "" }), { tools: true }), error => error.code === "malformed_frame");
  assert.throws(() => validateToolsRequest(toolsFrame({ session_id: "" }), { tools: true }), error => error.code === "malformed_frame");
  assert.throws(() => validateToolsRequest(toolsFrame({ operation: "" }), { tools: true }), error => error.code === "malformed_frame");
  assert.throws(() => validateToolsRequest(null, { tools: true }), error => error.code === "malformed_frame");
  assert.throws(() => validateToolsRequest([], { tools: true }), error => error.code === "malformed_frame");
});
