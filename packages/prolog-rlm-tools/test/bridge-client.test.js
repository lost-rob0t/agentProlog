import assert from "node:assert/strict";
import test from "node:test";
import { createToolsClient } from "../src/bridge-client.js";

test("client builds frames and forwards to transport", async () => {
  const frames = [];
  const transport = {
    request(frame) {
      frames.push(frame);
      return Promise.resolve({ status: "ok", payload: { tools: [] } });
    },
  };
  const client = createToolsClient(transport);
  assert.equal(Object.isFrozen(client), true);

  const response = await client.list({ sessionId: "s-1", requestId: "r-1" });
  assert.equal(response.status, "ok");
  assert.equal(frames[0].operation, "tools.list");
  assert.equal(frames[0].session_id, "s-1");
  assert.equal(frames[0].request_id, "r-1");
  assert.equal(frames[0].version, 1);

  await client.configure("read_file", { root: "/ws" }, { sessionId: "s-2", requestId: "r-2" });
  assert.equal(frames[1].operation, "tools.configure");
  assert.deepEqual(frames[1].payload, { tool_name: "read_file", config: { root: "/ws" } });

  await client.invoke("read_file", { path: "a.txt" }, { sessionId: "s-3", requestId: "r-3", deadlineMs: 5000 });
  assert.equal(frames[2].operation, "tools.invoke");
  assert.equal(frames[2].deadline_ms, 5000);
  assert.deepEqual(frames[2].payload, { tool_name: "read_file", args: { path: "a.txt" } });
});

test("client validates locally before transport", async () => {
  let called = false;
  const transport = {
    request() {
      called = true;
      return Promise.resolve({ status: "ok", payload: {} });
    },
  };
  const client = createToolsClient(transport);

  await assert.rejects(() => client.invoke("", {}), error => error.code === "malformed_frame");
  await assert.rejects(() => client.configure("x", "not-an-object"), error => error.code === "malformed_frame");
  await assert.rejects(() => client.invoke("x", []), error => error.code === "malformed_frame");
  assert.equal(called, false);
});

test("client preserves runtime_denied as error", async () => {
  const transport = {
    request() {
      return Promise.resolve({ status: "denied", error: { message: "policy denied", code: "policy" } });
    },
  };
  const client = createToolsClient(transport);
  await assert.rejects(
    () => client.list({ sessionId: "s-1", requestId: "r-1" }),
    error => error.code === "runtime_denied" && error.message === "policy denied" && error.details?.code === "policy",
  );
});

test("client preserves runtime_* errors and synthesises no retry", async () => {
  let calls = 0;
  const transport = {
    request() {
      calls += 1;
      return Promise.resolve({ status: "timeout", error: { message: "deadline exceeded" } });
    },
  };
  const client = createToolsClient(transport);
  await assert.rejects(
    () => client.invoke("t", {}, { sessionId: "s-1", requestId: "r-1" }),
    error => error.code === "runtime_timeout" && error.message === "deadline exceeded",
  );
  assert.equal(calls, 1);
});

test("client rejects malformed transport response", async () => {
  const transport = { request: () => Promise.resolve(null) };
  const client = createToolsClient(transport);
  await assert.rejects(
    () => client.list({ sessionId: "s-1", requestId: "r-1" }),
    error => error.code === "malformed_frame",
  );
});
