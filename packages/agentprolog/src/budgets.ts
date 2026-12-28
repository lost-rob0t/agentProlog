import Schema from "@deepseek-ai/schemastery";

import type { AgentPrologMode } from "./modes.js";

/** Settings namespace exposed by the AgentProlog host plugin to the DSH GUI. */
export const AGENTPROLOG_SETTINGS_NAMESPACE = "agentprolog";

export interface BudgetValues {
  readonly maxRecursionDepth?: number;
  readonly maxIterations?: number;
  readonly maxModelCalls?: number;
  readonly maxToolCalls?: number;
  readonly maxTotalTokens?: number;
  readonly timeLimit?: number;
}

export const BUDGET_FIELDS = [
  "maxRecursionDepth",
  "maxIterations",
  "maxModelCalls",
  "maxToolCalls",
  "maxTotalTokens",
  "timeLimit",
] as const;

export type BudgetField = (typeof BUDGET_FIELDS)[number];

/**
 * Durable budget schema. Every field is optional so the composition base
 * (plugin `defaults`) supplies the deployment defaults and the user layer can
 * override individual ceilings; clearing a field re-inherits the base.
 */
export const AgentPrologSettingsSchema = Schema.object({
  maxRecursionDepth: Schema.number().step(1).min(1).required(false),
  maxIterations: Schema.number().step(1).min(1).required(false),
  maxModelCalls: Schema.number().step(1).min(1).required(false),
  maxToolCalls: Schema.number().step(1).min(1).required(false),
  maxTotalTokens: Schema.number().step(1).min(1).required(false),
  timeLimit: Schema.number().min(0.001).required(false),
});

function positiveInteger(value: unknown): number | undefined {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 1 ? value : undefined;
}

function positiveNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) && value > 0 ? value : undefined;
}

/** Keep only well-formed budget fields from a settings section or defaults object. */
export function pickBudgets(value: unknown): BudgetValues {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return {};
  const record = value as Record<string, unknown>;
  const maxRecursionDepth = positiveInteger(record.maxRecursionDepth);
  const maxIterations = positiveInteger(record.maxIterations);
  const maxModelCalls = positiveInteger(record.maxModelCalls);
  const maxToolCalls = positiveInteger(record.maxToolCalls);
  const maxTotalTokens = positiveInteger(record.maxTotalTokens);
  const timeLimit = positiveNumber(record.timeLimit);
  return {
    ...(maxRecursionDepth === undefined ? {} : { maxRecursionDepth }),
    ...(maxIterations === undefined ? {} : { maxIterations }),
    ...(maxModelCalls === undefined ? {} : { maxModelCalls }),
    ...(maxToolCalls === undefined ? {} : { maxToolCalls }),
    ...(maxTotalTokens === undefined ? {} : { maxTotalTokens }),
    ...(timeLimit === undefined ? {} : { timeLimit }),
  };
}

/** Mutable per-turn options carrier whose budget fields follow live settings. */
export interface MutableTurnOptions extends BudgetValues {
  provider?: string;
  model?: string | null;
}

/** Replace the budget fields on one shared options object in place. */
export function applyBudgets(target: MutableTurnOptions, budgets: BudgetValues): void {
  for (const field of BUDGET_FIELDS) {
    const value = budgets[field];
    if (value === undefined) delete target[field];
    else (target as Record<string, unknown>)[field] = value;
  }
}

export interface AgentPrologRuntimeInfo {
  readonly protocolVersion?: number;
  readonly runtime?: string;
  readonly capabilities?: Record<string, unknown>;
  readonly defaultMode: AgentPrologMode;
  readonly modes: readonly AgentPrologMode[];
}
