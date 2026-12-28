import { describe, expect, it } from "vitest";

import {
  AGENTPROLOG_SETTINGS_NAMESPACE,
  AgentPrologSettingsSchema,
  applyBudgets,
  pickBudgets,
  type MutableTurnOptions,
} from "../src/budgets.js";

describe("AgentProlog budgets", () => {
  it("uses the canonical agentprolog settings namespace and optional numeric schema", () => {
    expect(AGENTPROLOG_SETTINGS_NAMESPACE).toBe("agentprolog");
    expect(AgentPrologSettingsSchema({ maxIterations: 4, timeLimit: 30.5 })).toEqual({
      maxIterations: 4,
      timeLimit: 30.5,
    });
    expect(() => AgentPrologSettingsSchema({ maxIterations: 0 })).toThrow(/>= 1/u);
  });

  it("picks only well-formed budget fields from mixed input", () => {
    expect(pickBudgets({
      maxRecursionDepth: 2,
      maxIterations: 3,
      maxModelCalls: 0,
      maxToolCalls: "4",
      maxTotalTokens: 32768,
      timeLimit: 900,
      provider: "nanogpt",
    })).toEqual({
      maxRecursionDepth: 2,
      maxIterations: 3,
      maxTotalTokens: 32768,
      timeLimit: 900,
    });
  });

  it("applies and clears budget fields in place on the shared turn options", () => {
    const options: MutableTurnOptions = { provider: "nanogpt", maxIterations: 2, maxToolCalls: 8 };
    applyBudgets(options, { maxIterations: 5, maxTotalTokens: 4096 });
    expect(options).toEqual({
      provider: "nanogpt",
      maxIterations: 5,
      maxTotalTokens: 4096,
    });
    applyBudgets(options, {});
    expect(options).toEqual({ provider: "nanogpt" });
  });
});
