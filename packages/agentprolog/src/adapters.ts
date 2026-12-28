import { parseContextTelemetry } from "./context.js";
import { ProtocolError } from "./errors.js";
import type { AgentPrologMode } from "./modes.js";
import type { Bridge } from "./bridge.js";
import { PROTOCOL_VERSION, type ResponseFrame } from "./protocol.js";
import type { TurnOutcome } from "./router.js";
import type { TokenUsage } from "@deepseek-ai/dsh-llm";

export interface AdapterOptions {
  readonly provider?: string;
  readonly model?: string | null;
  /** Explicit recursion ceiling for symbolic-recursive turns (>= 1). */
  readonly maxRecursionDepth?: number;
  /** Explicit Prolog-RLM budget ceilings forwarded to the sidecar. */
  readonly maxIterations?: number;
  readonly maxModelCalls?: number;
  readonly maxToolCalls?: number;
  readonly maxTotalTokens?: number;
  /** Whole-turn wall-clock ceiling in seconds. */
  readonly timeLimit?: number;
  /** Snake-case budget aliases accepted from direct/TUI callers. */
  readonly max_total_tokens?: number;
  readonly max_model_calls?: number;
  readonly max_tool_calls?: number;
  readonly max_iterations?: number;
}

export interface TurnExecution {
  readonly sessionId: string;
  readonly text: string;
  readonly mode: AgentPrologMode;
  readonly options: AdapterOptions;
}

let requestCounter = 0;

function requestId(prefix: string): string {
  requestCounter += 1;
  return `${prefix}-${Date.now().toString(36)}-${requestCounter}`;
}

/**
 * Mode adapters: the typed boundary between agentProlog and the Prolog-RLM
 * sidecar. Each adapter shapes the canonical turn request for one reasoning
 * mode and classifies the structured failure modes; none of them scrape
 * terminal output or invent their own execution loop. Recursion ceilings,
 * budgets, and iteration caps are owned by the Prolog runtime and enforced
 * there; the adapter only forwards explicit ceilings and classifies replies.
 */
export async function executeTurnViaBridge(
  bridge: Bridge,
  execution: TurnExecution,
): Promise<TurnOutcome> {
  const payload: Record<string, unknown> = {
    text: execution.text,
    mode: execution.mode,
  };
  if (execution.options.provider !== undefined) payload.provider = execution.options.provider;
  if (execution.options.model !== undefined) payload.model = execution.options.model;
  for (const field of ["max_total_tokens", "max_model_calls", "max_tool_calls", "max_iterations"] as const) {
    const value = execution.options[field];
    if (value === undefined) continue;
    if (!Number.isSafeInteger(value) || value < 1) {
      throw new ProtocolError("invalid_budget_field", field + " must be a positive safe integer");
    }
    payload[field] = value;
  }
  if (execution.mode === "symbolic-recursive" || execution.mode === "direct-rlm") {
    const depth = execution.options.maxRecursionDepth;
    if (depth !== undefined && (!Number.isSafeInteger(depth) || depth < 1)) {
      throw new ProtocolError("invalid_recursion_depth", "maxRecursionDepth must be a positive integer");
    }
    if (depth !== undefined) payload.max_recursion_depth = depth;
  }
  for (const [option, field] of [
    ["maxIterations", "max_iterations"],
    ["maxModelCalls", "max_model_calls"],
    ["maxToolCalls", "max_tool_calls"],
    ["maxTotalTokens", "max_total_tokens"],
  ] as const) {
    const value = execution.options[option];
    if (value === undefined) continue;
    if (!Number.isSafeInteger(value) || value < 1) {
      throw new ProtocolError("invalid_budget", `${option} must be a positive integer`);
    }
    payload[field] = value;
  }
  if (execution.options.timeLimit !== undefined) {
    const value = execution.options.timeLimit;
    if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) {
      throw new ProtocolError("invalid_budget", "timeLimit must be a positive number of seconds");
    }
    payload.time_limit = value;
  }

  let response: ResponseFrame;
  try {
    response = (await bridge.request({
      version: PROTOCOL_VERSION,
      request_id: requestId("turn"),
      session_id: execution.sessionId,
      operation: "session.turn",
      payload,
    })) as unknown as ResponseFrame;
  } catch (error) {
    if (error instanceof ProtocolError && error.code === "runtime_cancelled") throw error;
    throw new TurnExecutionError(error instanceof ProtocolError ? error : new ProtocolError("turn_failed", String(error)));
  }
  return outcomeFromResponse(response, execution.mode);
}

/** Finite, non-negative integer token count from a provider usage field. */
function tokenCount(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? Math.max(0, Math.trunc(value)) : undefined;
}

/**
 * Normalize the sidecar's provider usage into DSH's TokenUsage shape.
 *
 * Prolog-RLM forwards OpenAI-style `prompt_tokens`/`completion_tokens`, while
 * DSH expects `inputTokens` (uncached input) / `outputTokens`. Passing the
 * provider keys through made the session token-meter projection fail
 * validation, which in turn broke `session.history` and left the Web UI with
 * an unreadable transcript.
 */
function detailTokenCount(details: unknown, key: string): number | undefined {
  return isRecord(details) ? tokenCount(details[key]) : undefined;
}

function normalizeUsage(value: unknown): TokenUsage | undefined {
  if (!isRecord(value)) return undefined;
  const promptTotal = tokenCount(value.prompt_tokens) ?? tokenCount(value.input_tokens);
  const completion = tokenCount(value.completion_tokens) ?? tokenCount(value.output_tokens);
  if (promptTotal === undefined && completion === undefined) return undefined;

  const completionDetails = isRecord(value.completion_tokens_details) ? value.completion_tokens_details : undefined;
  const cacheRead = tokenCount(value.cacheReadTokens) ??
    tokenCount(value.cache_read_tokens) ??
    tokenCount(value.prompt_cache_hit_tokens) ??
    tokenCount(value.cache_read_input_tokens) ??
    detailTokenCount(value.prompt_tokens_details, "cached_tokens") ??
    detailTokenCount(value.input_tokens_details, "cached_tokens");
  const cacheWrite = tokenCount(value.cacheWriteTokens) ??
    tokenCount(value.cache_write_tokens) ??
    tokenCount(value.cache_creation_input_tokens) ??
    detailTokenCount(value.prompt_tokens_details, "cache_creation_tokens") ??
    detailTokenCount(value.prompt_tokens_details, "cache_write_tokens") ??
    detailTokenCount(value.input_tokens_details, "cache_creation_tokens") ??
    detailTokenCount(value.input_tokens_details, "cache_write_tokens");
  const reasoning = tokenCount(value.reasoningTokens) ??
    (completionDetails === undefined ? undefined : tokenCount(completionDetails.reasoning_tokens));
  const directInput = tokenCount(value.inputTokens);
  const inputTokens = directInput ?? Math.max(0, (promptTotal ?? 0) - (cacheRead ?? 0) - (cacheWrite ?? 0));

  return {
    inputTokens,
    outputTokens: completion ?? 0,
    ...(cacheRead === undefined ? {} : { cacheReadTokens: cacheRead }),
    ...(cacheWrite === undefined ? {} : { cacheWriteTokens: cacheWrite }),
    ...(reasoning === undefined ? {} : { reasoningTokens: reasoning }),
  };
}

function outcomeFromResponse(response: ResponseFrame, mode: AgentPrologMode): TurnOutcome {
  if (response.status !== "ok") {
    throw new TurnExecutionError(
      new ProtocolError(
        response.status === "cancelled" ? "runtime_cancelled" : `runtime_${response.status}`,
        response.error?.message ?? response.status,
      ),
    );
  }
  const payload = response.payload ?? {};
  const text = payload.text;
  if (typeof text !== "string" || text.length === 0) {
    throw new TurnExecutionError(new ProtocolError("invalid_turn_response", "Prolog turn returned no assistant text"));
  }
  const provider = typeof payload.provider === "string" ? payload.provider : "unknown";
  const model = typeof payload.model === "string" ? payload.model : null;
  const usage = normalizeUsage(payload.usage);
  const meta = isRecord(payload.meta) ? payload.meta : undefined;
  const context = parseContextTelemetry(payload.context);
  return { text, provider, model, usage, ...(context === undefined ? {} : { context }), mode, meta };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** Structured turn failure carrying the bridge-level error as cause. */
export class TurnExecutionError extends ProtocolError {
  readonly cause: ProtocolError;

  constructor(cause: ProtocolError) {
    super(cause.runtimeCode ?? cause.code, cause.message);
    this.name = "TurnExecutionError";
    this.cause = cause;
    if (cause.runtimeMeta !== undefined) this.runtimeMeta = cause.runtimeMeta;
  }
}
