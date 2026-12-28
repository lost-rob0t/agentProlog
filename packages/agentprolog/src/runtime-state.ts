import type { TokenUsage } from "@deepseek-ai/dsh-llm";

import type { BudgetValues } from "./budgets.js";
import type { ContextTelemetry } from "./context.js";
import type { AgentPrologMode } from "./modes.js";
import type { TurnOutcome } from "./router.js";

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
}
