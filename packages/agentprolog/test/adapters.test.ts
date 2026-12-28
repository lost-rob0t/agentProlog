import { describe, expect, it } from "vitest";

import { executeTurnViaBridge } from "../src/adapters.js";
import { Bridge } from "../src/bridge.js";
import { PROTOCOL_VERSION, type RequestFrame, type ResponseFrame } from "../src/protocol.js";

interface Harness {
  bridge: Bridge;
  readonly sent: RequestFrame[];
  respond: (response: Partial<ResponseFrame> & { request_id?: string }) => void;
}

function makeHarness(): Harness {
  const sent: RequestFrame[] = [];
  const bridge = new Bridge({ send: frame => void sent.push(frame) });
  return {
    bridge,
    sent,
    respond(response) {
      bridge.receive({
        version: PROTOCOL_VERSION,
        request_id: response.request_id ?? sent[sent.length - 1]!.request_id,
        session_id: "s1",
        status: response.status ?? "ok",
        payload: response.payload ?? {},
        ...(response.error === undefined ? {} : { error: response.error }),
      } as ResponseFrame);
    },
  };
}

describe("mode adapters", () => {
  it("shapes the canonical turn payload per mode", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, {
      sessionId: "s1",
      text: "do the thing",
      mode: "symbolic-recursive",
      options: { provider: "openrouter", model: "deepseek-v4", maxRecursionDepth: 3 },
    });
    harness.respond({ payload: { text: "done", provider: "openrouter", model: "deepseek-v4", meta: { budget_max_recursion_depth: 3 } } });
    const outcome = await pending;

    expect(harness.sent[0]).toMatchObject({
      version: PROTOCOL_VERSION,
      session_id: "s1",
      operation: "session.turn",
      payload: {
        text: "do the thing",
        mode: "symbolic-recursive",
        provider: "openrouter",
        model: "deepseek-v4",
        max_recursion_depth: 3,
      },
    });
    expect(outcome).toMatchObject({ text: "done", mode: "symbolic-recursive", provider: "openrouter", model: "deepseek-v4" });
  });

  it("forwards bounded budget overrides for direct-rlm", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, {
      sessionId: "s1", text: "inspect", mode: "direct-rlm",
      options: { max_total_tokens: 20480, max_model_calls: 8, maxRecursionDepth: 2 },
    });
    harness.respond({ payload: { text: "done" } });
    await expect(pending).resolves.toMatchObject({ mode: "direct-rlm" });
    expect(harness.sent[0]?.payload).toMatchObject({
      mode: "direct-rlm", max_total_tokens: 20480,
      max_model_calls: 8, max_recursion_depth: 2,
    });
  });

  it("rejects malformed budget overrides without side effects", async () => {
    const harness = makeHarness();
    await expect(executeTurnViaBridge(harness.bridge, {
      sessionId: "s1", text: "inspect", mode: "direct",
      options: { max_total_tokens: 0 },
    })).rejects.toMatchObject({ code: "invalid_budget_field" });
    expect(harness.sent).toHaveLength(0);
  });

  it("omits recursion fields for direct and symbolic modes", async () => {
    for (const mode of ["direct", "symbolic"] as const) {
      const harness = makeHarness();
      const pending = executeTurnViaBridge(harness.bridge, { sessionId: "s1", text: "hi", mode, options: {} });
      harness.respond({ payload: { text: "ok" } });
      await pending;
      expect(harness.sent[0]?.payload).not.toHaveProperty("max_recursion_depth");
    }
  });

  it("rejects invalid recursion ceilings before sending anything", async () => {
    const harness = makeHarness();
    await expect(
      executeTurnViaBridge(harness.bridge, {
        sessionId: "s1",
        text: "hi",
        mode: "symbolic-recursive",
        options: { maxRecursionDepth: 0 },
      }),
    ).rejects.toMatchObject({ code: "invalid_recursion_depth" });
    expect(harness.sent).toHaveLength(0);
  });

  it("propagates cancellation as runtime_cancelled", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, { sessionId: "s1", text: "hi", mode: "direct", options: {} });
    harness.respond({ status: "cancelled", error: { code: "cancelled", message: "canonical Prolog-RLM turn cancelled" } });
    await expect(pending).rejects.toMatchObject({ code: "runtime_cancelled" });
  });

  it("wraps runtime errors in a structured TurnExecutionError", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, { sessionId: "s1", text: "hi", mode: "symbolic", options: {} });
    harness.respond({ status: "error", error: { code: "budget_exhausted", message: "iteration ceiling reached" },
      payload: { meta: { compaction: { state: "published", usage: { total_tokens: 127 } } } } });
    await expect(pending).rejects.toMatchObject({ code: "budget_exhausted", name: "TurnExecutionError",
      runtimeMeta: { compaction: { state: "published", usage: { total_tokens: 127 } } } });
  });

  it("normalizes provider usage into DSH TokenUsage shape", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, { sessionId: "s1", text: "hi", mode: "direct", options: {} });
    harness.respond({
      payload: {
        text: "ok",
        provider: "openai_compatible",
        model: "openai/gpt-4o-mini",
        usage: {
          prompt_tokens: 2133,
          completion_tokens: 10,
          total_tokens: 2143,
          prompt_tokens_details: { cached_tokens: 100 },
          completion_tokens_details: { reasoning_tokens: 2 },
        },
      },
    });
    const outcome = await pending;
    expect(outcome.usage).toEqual({
      inputTokens: 2033,
      outputTokens: 10,
      cacheReadTokens: 100,
      reasoningTokens: 2,
    });
  });

  it("normalizes canonical sidecar cache usage and subtracts cache writes from uncached input", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, { sessionId: "s1", text: "hi", mode: "direct", options: {} });
    harness.respond({
      payload: {
        text: "ok",
        provider: "nanogpt",
        model: "meta/muse-ember-1.1",
        usage: {
          prompt_tokens: 1000,
          completion_tokens: 20,
          total_tokens: 1020,
          cache_read_tokens: 640,
          cache_write_tokens: 32,
        },
      },
    });
    const outcome = await pending;
    expect(outcome.usage).toEqual({
      inputTokens: 328,
      outputTokens: 20,
      cacheReadTokens: 640,
      cacheWriteTokens: 32,
    });
  });

  it("normalizes Anthropic and Responses cache aliases", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, { sessionId: "s1", text: "hi", mode: "direct", options: {} });
    harness.respond({
      payload: {
        text: "ok",
        provider: "zai_claude",
        model: "glm-5.3",
        usage: {
          prompt_tokens: 850,
          completion_tokens: 20,
          total_tokens: 870,
          cache_read_input_tokens: 700,
          cache_creation_input_tokens: 50,
        },
      },
    });
    const outcome = await pending;
    expect(outcome.usage).toEqual({
      inputTokens: 100,
      outputTokens: 20,
      cacheReadTokens: 700,
      cacheWriteTokens: 50,
    });
  });

  it("parses canonical context ledger telemetry from the turn response", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, {
      sessionId: "s1",
      text: "hi",
      mode: "direct",
      options: {},
    });
    harness.respond({
      payload: {
        text: "ok",
        provider: "nanogpt",
        model: "meta/muse-ember-1.1",
        context: {
          tokens: 4096,
          limit: 131072,
          remaining: 126976,
          percent: 3,
          operator_limit: 131072,
          provider_limit: 131072,
          visible_fixed_tokens: 1200,
          host_only_metadata_tokens: 0,
          selected_context_tokens: 2896,
          reserve_output_tokens: 16384,
          safety_margin_tokens: 4096,
          pressure: false,
          omitted_units: 0,
        },
      },
    });
    const outcome = await pending;
    expect(outcome.context).toEqual({
      tokens: 4096,
      limit: 131072,
      percent: 3,
      remaining: 126976,
      operatorLimit: 131072,
      providerLimit: 131072,
      visibleFixedTokens: 1200,
      hostOnlyMetadataTokens: 0,
      selectedContextTokens: 2896,
      reserveOutputTokens: 16384,
      safetyMarginTokens: 4096,
      pressure: false,
      omittedUnits: 0,
    });
  });

  it("omits malformed context telemetry instead of fabricating occupancy", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, {
      sessionId: "s1",
      text: "hi",
      mode: "direct",
      options: {},
    });
    harness.respond({ payload: { text: "ok", context: { tokens: 10 } } });
    const outcome = await pending;
    expect(outcome.context).toBeUndefined();
  });

  it("fails closed when the runtime returns no assistant text", async () => {
    const harness = makeHarness();
    const pending = executeTurnViaBridge(harness.bridge, { sessionId: "s1", text: "hi", mode: "direct", options: {} });
    harness.respond({ payload: { provider: "openrouter" } });
    await expect(pending).rejects.toMatchObject({ code: "invalid_turn_response" });
  });
});
