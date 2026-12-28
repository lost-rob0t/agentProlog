import { describe, expect, it } from "vitest";

import { RuntimeStateStore, SUPPORTED_PROVIDERS } from "../src/runtime-state.js";
import type { TurnOutcome } from "../src/router.js";

function outcome(provider: string, usage?: TurnOutcome["usage"]): TurnOutcome {
  return {
    text: "ok",
    provider,
    model: "test-model",
    mode: "direct",
    ...(usage === undefined ? {} : { usage }),
  };
}

const budgets = { maxIterations: 2 };

describe("RuntimeStateStore provider cache accounting", () => {
  it("initializes every supported provider with zero cache stats", () => {
    const store = new RuntimeStateStore();
    const snapshot = store.providerCacheSnapshot();
    for (const provider of SUPPORTED_PROVIDERS) {
      expect(snapshot[provider]).toMatchObject({
        provider,
        turns: 0,
        inputTokens: 0,
        outputTokens: 0,
        cacheReadTokens: 0,
        cacheWriteTokens: 0,
        cacheHitPercent: 0,
      });
    }
  });

  it("accumulates cache hits and writes per provider across turns and sessions", () => {
    const store = new RuntimeStateStore();
    store.markTurnStart("s1", "direct");
    store.markTurnSuccess("s1", outcome("openrouter", {
      inputTokens: 328,
      outputTokens: 10,
      cacheReadTokens: 640,
      cacheWriteTokens: 32,
    }), 100, budgets);
    store.markTurnStart("s2", "symbolic");
    store.markTurnSuccess("s2", outcome("openrouter", {
      inputTokens: 160,
      outputTokens: 5,
      cacheReadTokens: 300,
    }), 80, budgets);
    store.markTurnStart("s1", "direct");
    store.markTurnSuccess("s1", outcome("nanogpt", {
      inputTokens: 900,
      outputTokens: 50,
      cacheReadTokens: 100,
    }), 90, budgets);

    const snapshot = store.providerCacheSnapshot();
    expect(snapshot.openrouter!).toMatchObject({
      provider: "openrouter",
      turns: 2,
      inputTokens: 488,
      outputTokens: 15,
      cacheReadTokens: 940,
      cacheWriteTokens: 32,
      cacheHitPercent: 64,
    });
    expect(snapshot.nanogpt!).toMatchObject({
      provider: "nanogpt",
      turns: 1,
      inputTokens: 900,
      outputTokens: 50,
      cacheReadTokens: 100,
      cacheWriteTokens: 0,
      cacheHitPercent: 10,
    });
    expect(snapshot.zai_codex!).toMatchObject({ turns: 0, cacheReadTokens: 0 });
    expect(snapshot.openrouter!.lastUpdatedAt).toBeTypeOf("string");
  });

  it("counts turns for dynamically observed providers and handles missing usage", () => {
    const store = new RuntimeStateStore(["openrouter"]);
    store.markTurnStart("s1", "direct");
    store.markTurnSuccess("s1", outcome("custom-provider"), 10, budgets);
    const snapshot = store.providerCacheSnapshot();
    expect(snapshot["custom-provider"]).toMatchObject({
      provider: "custom-provider",
      turns: 1,
      inputTokens: 0,
      outputTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
      cacheHitPercent: 0,
    });
    expect(snapshot.zai_codex).toBeUndefined();
  });
});
