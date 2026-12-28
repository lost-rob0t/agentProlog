import type { TokenUsage } from "@deepseek-ai/dsh-llm";

import type { BudgetValues } from "./budgets.js";
import type { ContextTelemetry } from "./context.js";
import type { AgentPrologMode } from "./modes.js";
import type { TurnOutcome } from "./router.js";

/** Provider families supported by the pinned Prolog-RLM runtime. */
export const SUPPORTED_PROVIDERS = [
  "openrouter",
  "nanogpt",
  "openai_compatible",
  "zai_coding",
  "zai_codex",
  "zai_claude",
] as const;

/** Cumulative per-provider prompt cache accounting exposed to the GUI. */
export interface ProviderCacheStats {
  readonly provider: string;
  readonly turns: number;
  readonly inputTokens: number;
  readonly outputTokens: number;
  readonly cacheReadTokens: number;
  readonly cacheWriteTokens: number;
  readonly cacheHitPercent: number;
  readonly lastUpdatedAt?: string;
}

interface MutableProviderCacheStats {
  provider: string;
  turns: number;
  inputTokens: number;
  outputTokens: number;
  cacheReadTokens: number;
  cacheWriteTokens: number;
  lastUpdatedAt?: string;
}

function usageCount(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) ? Math.max(0, Math.trunc(value)) : 0;
}

/** Public, JSON-safe view of one session's AgentProlog runtime state. */
export interface SessionRuntimeState {
  readonly sessionId: string;
  readonly cwd?: string;
  readonly mode: AgentPrologMode;
  readonly busy: boolean;
  readonly turns: number;
  readonly provider?: string;
  readonly model?: string | null;
  readonly usage?: TokenUsage;
  readonly context?: ContextTelemetry;
  readonly budgets?: BudgetValues;
  readonly durationMs?: number;
  readonly lastTurnAt?: string;
  readonly lastError?: string;
}

interface MutableSessionState {
  sessionId: string;
  cwd?: string;
  mode: AgentPrologMode;
  busy: boolean;
  turns: number;
  provider?: string;
  model?: string | null;
  usage?: TokenUsage;
  context?: ContextTelemetry;
  budgets?: BudgetValues;
  durationMs?: number;
  lastTurnAt?: string;
  lastError?: string;
}

/**
 * In-memory per-session runtime projection for the GUI plugin route.
 * Mode, usage, context ledger, and turn status are all observational copies of
 * state the router/sidecar already own; this store never executes a turn.
 */
export class RuntimeStateStore {
  private readonly sessions = new Map<string, MutableSessionState>();
  private readonly providerCache = new Map<string, MutableProviderCacheStats>();

  constructor(providers: readonly string[] = SUPPORTED_PROVIDERS) {
    for (const provider of providers) this.ensureProvider(provider);
  }

  private ensureProvider(provider: string): MutableProviderCacheStats {
    let stats = this.providerCache.get(provider);
    if (stats === undefined) {
      stats = {
        provider,
        turns: 0,
        inputTokens: 0,
        outputTokens: 0,
        cacheReadTokens: 0,
        cacheWriteTokens: 0,
      };
      this.providerCache.set(provider, stats);
    }
    return stats;
  }

  private recordProviderUsage(provider: string, usage: TokenUsage | undefined): void {
    const stats = this.ensureProvider(provider);
    stats.turns += 1;
    if (usage !== undefined) {
      stats.inputTokens += usageCount(usage.inputTokens);
      stats.outputTokens += usageCount(usage.outputTokens);
      stats.cacheReadTokens += usageCount(usage.cacheReadTokens);
      stats.cacheWriteTokens += usageCount(usage.cacheWriteTokens);
    }
    stats.lastUpdatedAt = new Date().toISOString();
  }

  private ensure(sessionId: string): MutableSessionState {
    let state = this.sessions.get(sessionId);
    if (state === undefined) {
      state = { sessionId, mode: "direct", busy: false, turns: 0 };
      this.sessions.set(sessionId, state);
    }
    return state;
  }

  setSession(sessionId: string, patch: Partial<Pick<MutableSessionState, "cwd" | "mode" | "busy" | "budgets">>): void {
    const state = this.ensure(sessionId);
    if (patch.cwd !== undefined) state.cwd = patch.cwd;
    if (patch.mode !== undefined) state.mode = patch.mode;
    if (patch.busy !== undefined) state.busy = patch.busy;
    if (patch.budgets !== undefined) state.budgets = patch.budgets;
  }

  setCwd(sessionId: string, cwd: string | undefined): void {
    const state = this.ensure(sessionId);
    if (cwd === undefined) delete state.cwd;
    else state.cwd = cwd;
  }

  setMode(sessionId: string, mode: AgentPrologMode): void {
    this.ensure(sessionId).mode = mode;
  }

  setBudgets(budgets: BudgetValues): void {
    for (const state of this.sessions.values()) state.budgets = budgets;
  }

  markTurnStart(sessionId: string, mode: AgentPrologMode): void {
    const state = this.ensure(sessionId);
    state.mode = mode;
    state.busy = true;
    delete state.lastError;
  }

  markTurnSuccess(sessionId: string, outcome: TurnOutcome, durationMs: number, budgets: BudgetValues): void {
    const state = this.ensure(sessionId);
    this.recordProviderUsage(outcome.provider, outcome.usage);
    state.busy = false;
    state.turns += 1;
    state.mode = outcome.mode;
    state.provider = outcome.provider;
    state.model = outcome.model;
    if (outcome.usage !== undefined) state.usage = outcome.usage;
    if (outcome.context !== undefined) state.context = outcome.context;
    state.budgets = budgets;
    state.durationMs = durationMs;
    state.lastTurnAt = new Date().toISOString();
    delete state.lastError;
  }

  markTurnFailure(sessionId: string, mode: AgentPrologMode, error: string, durationMs: number, budgets: BudgetValues): void {
    const state = this.ensure(sessionId);
    state.busy = false;
    state.mode = mode;
    state.budgets = budgets;
    state.durationMs = durationMs;
    state.lastTurnAt = new Date().toISOString();
    state.lastError = error;
  }

  forgetSession(sessionId: string): void {
    this.sessions.delete(sessionId);
  }

  snapshot(): Record<string, SessionRuntimeState> {
    const result: Record<string, SessionRuntimeState> = {};
    for (const [sessionId, state] of this.sessions) {
      result[sessionId] = { ...state };
    }
    return result;
  }

  providerCacheSnapshot(): Record<string, ProviderCacheStats> {
    const result: Record<string, ProviderCacheStats> = {};
    for (const [provider, stats] of this.providerCache) {
      const totalInput = stats.inputTokens + stats.cacheReadTokens + stats.cacheWriteTokens;
      const cacheHitPercent = totalInput > 0 ? Math.round((stats.cacheReadTokens * 100) / totalInput) : 0;
      result[provider] = {
        provider,
        turns: stats.turns,
        inputTokens: stats.inputTokens,
        outputTokens: stats.outputTokens,
        cacheReadTokens: stats.cacheReadTokens,
        cacheWriteTokens: stats.cacheWriteTokens,
        cacheHitPercent,
        ...(stats.lastUpdatedAt === undefined ? {} : { lastUpdatedAt: stats.lastUpdatedAt }),
      };
    }
    return result;
  }
}
