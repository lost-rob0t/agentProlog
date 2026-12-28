import assert from "node:assert/strict";
import test from "node:test";
import { applyTools, TOOLS_SERVICE_NAME } from "../src/plugin.js";

function argsSchema() {
  return { type: "object", properties: { path: { type: "string" } }, required: ["path"], additionalProperties: false };
}

function resSchema() {
  return { type: "object", properties: { bytes: { type: "integer" } }, required: ["bytes"], additionalProperties: false };
}

function fakeContext({ bridge = null, toolsService = null, useSet = false } = {}) {
  const services = new Map();
  const effects = [];
  const ctx = {
    effects,
    services,
    effect(disposer) {
      effects.push(disposer);
      return disposer;
    },
    async provide(name, service) {
      services.set(name, service);
      return () => services.delete(name);
    },
    get(name) {
      if (name === "agentPrologRlm") return bridge;
      if (name === "tools") return toolsService;
      return undefined;
    },
  };
  if (useSet) {
    ctx.set = (name, service) => services.set(name, service);
    ctx.provide = undefined;
  }
  return ctx;
}

function fakeClient() {
  return {
    list: async () => ({
      status: "ok",
      payload: {
        tools: [
          { name: "read_file", description: "Read file", parameters: { arguments: argsSchema(), result: resSchema() }, effect: "read:filesystem", max_output_bytes: 1024, timeout_ms: 1000 },
        ],
      },
    }),
  };
}

const catalogConfig = {
  catalog: {
    pack: "filesystem",
    library: "filesystem",
    category: "coding",
    tools: [
      { name: "read_file", description: "Read file", parameters: { arguments: argsSchema(), result: resSchema() }, effect: "read:filesystem", max_output_bytes: 1024, timeout_ms: 1000 },
    ],
  },
};

test("publishes service only after bridge is present", async () => {
  const ctx = fakeContext({ bridge: null });
  await assert.rejects(
    () => applyTools(ctx, { ...catalogConfig }, {}),
    error => error.code === "bridge_service_required",
  );
  assert.equal(ctx.services.has(TOOLS_SERVICE_NAME), false);

  const client = fakeClient();
  const okCtx = fakeContext({ bridge: { request: () => Promise.resolve({ status: "ok", payload: {} }) } });
  const { service } = await applyTools(okCtx, { ...catalogConfig }, { client });
  assert.equal(okCtx.services.get(TOOLS_SERVICE_NAME), service);
  assert.equal(service.client, client);
  assert.equal(service.tools.length, 1);
  assert.equal(Object.isFrozen(service.tools), true);
  assert.equal(service.tools[0].name, "read_file");
});

test("resolves bridge via ctx.get or config.bridge", async () => {
  const client = fakeClient();
  const bridge = { request: () => Promise.resolve({ status: "ok", payload: {} }) };

  const ctxViaGet = fakeContext({ bridge });
  const r1 = await applyTools(ctxViaGet, { ...catalogConfig }, { client });
  assert.equal(r1.service.client, client);

  const bridgeInstance = { request: () => Promise.resolve({ status: "ok", payload: {} }) };
  const ctxViaConfig = fakeContext({ bridge: null });
  const r2 = await applyTools(ctxViaConfig, { ...catalogConfig, bridge: bridgeInstance }, { client });
  assert.equal(r2.service.client, client);

  const ctxWithoutBridge = fakeContext({ bridge: null });
  await assert.rejects(
    () => applyTools(ctxWithoutBridge, { ...catalogConfig }, {}),
    error => error.code === "bridge_service_required",
  );
});

test("unload removes service and is effect-scoped", async () => {
  const ctx = fakeContext({ bridge: { request: () => Promise.resolve({ status: "ok" }) } });
  const { service, dispose } = await applyTools(ctx, { ...catalogConfig }, { client: fakeClient() });
  assert.equal(ctx.services.has(TOOLS_SERVICE_NAME), true);
  assert.equal(ctx.services.get(TOOLS_SERVICE_NAME), service);
  assert.equal(ctx.effects.length, 1);
  await ctx.effects[0]();
  assert.equal(ctx.services.has(TOOLS_SERVICE_NAME), false);
  await dispose();
});

test("requires ctx.effect", async () => {
  const badCtx = { get: () => null };
  await assert.rejects(
    () => applyTools(badCtx, { ...catalogConfig }, { client: fakeClient() }),
    error => error.code === "cordis_context_required",
  );
});

test("headless: no host tools service is fine", async () => {
  const ctx = fakeContext({ bridge: null });
  const { service } = await applyTools(ctx, { ...catalogConfig }, { client: fakeClient() });
  assert.equal(service.tools.length, 1);
});

test("registers with host tools service when present", async () => {
  const registered = [];
  const toolsService = { register: def => registered.push(def) };
  const ctx = fakeContext({ bridge: null, toolsService });
  const { tools } = await applyTools(ctx, { ...catalogConfig }, { client: fakeClient() });
  assert.equal(registered.length, 1);
  assert.equal(registered[0].name, "read_file");
  assert.deepEqual(registered[0], tools[0]);
});

test("falls back to ctx.registerTool", async () => {
  const registered = [];
  const ctx = fakeContext({ bridge: null });
  ctx.registerTool = def => registered.push(def);
  await applyTools(ctx, { ...catalogConfig }, { client: fakeClient() });
  assert.equal(registered.length, 1);
  assert.equal(registered[0].name, "read_file");
});

test("never spawns — fake ctx must expose no spawn/process", () => {
  const ctx = fakeContext({ bridge: null });
  assert.equal("spawn" in ctx, false);
  assert.equal("process" in ctx, false);
  assert.equal(globalThis.spawn, undefined);
});
