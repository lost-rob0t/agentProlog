/**
 * Frontend-safe context-occupancy telemetry forwarded from the Prolog-RLM
 * sidecar. Values come from the canonical conversation context ledger, not
 * from a UI-side heuristic: `tokens` is the charged provider-visible context
 * and `limit` is the effective ceiling (operator cap ∩ provider window).
 */
export interface ContextTelemetry {
  readonly tokens: number;
  readonly limit: number;
  readonly remaining?: number;
  readonly percent: number;
  readonly operatorLimit?: number;
  readonly providerLimit?: number;
  readonly visibleFixedTokens?: number;
  readonly hostOnlyMetadataTokens?: number;
  readonly selectedContextTokens?: number;
  readonly reserveOutputTokens?: number;
  readonly safetyMarginTokens?: number;
  readonly pressure?: boolean;
  readonly omittedUnits?: number;
}

function finiteNonNegative(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 ? Math.trunc(value) : undefined;
}

function positive(value: unknown): number | undefined {
  const number = finiteNonNegative(value);
  return number !== undefined && number > 0 ? number : undefined;
}

function booleanValue(value: unknown): boolean | undefined {
  return typeof value === "boolean" ? value : undefined;
}

/**
 * Parse the sidecar's `context` payload into a validated telemetry record.
 * Returns undefined when the required `tokens`/`limit` pair is absent or
 * malformed so the UI never renders a fabricated occupancy reading.
 */
export function parseContextTelemetry(value: unknown): ContextTelemetry | undefined {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return undefined;
  const record = value as Record<string, unknown>;
  const tokens = finiteNonNegative(record.tokens);
  const limit = positive(record.limit);
  if (tokens === undefined || limit === undefined) return undefined;
  const remaining = finiteNonNegative(record.remaining);
  const operatorLimit = positive(record.operator_limit);
  const providerLimit = positive(record.provider_limit);
  const visibleFixedTokens = finiteNonNegative(record.visible_fixed_tokens);
  const hostOnlyMetadataTokens = finiteNonNegative(record.host_only_metadata_tokens);
  const selectedContextTokens = finiteNonNegative(record.selected_context_tokens);
  const reserveOutputTokens = finiteNonNegative(record.reserve_output_tokens);
  const safetyMarginTokens = finiteNonNegative(record.safety_margin_tokens);
  const pressure = booleanValue(record.pressure);
  const omittedUnits = finiteNonNegative(record.omitted_units);
  return {
    tokens,
    limit,
    percent: Math.min(100, Math.round((tokens * 100) / limit)),
    ...(remaining === undefined ? {} : { remaining }),
    ...(operatorLimit === undefined ? {} : { operatorLimit }),
    ...(providerLimit === undefined ? {} : { providerLimit }),
    ...(visibleFixedTokens === undefined ? {} : { visibleFixedTokens }),
    ...(hostOnlyMetadataTokens === undefined ? {} : { hostOnlyMetadataTokens }),
    ...(selectedContextTokens === undefined ? {} : { selectedContextTokens }),
    ...(reserveOutputTokens === undefined ? {} : { reserveOutputTokens }),
    ...(safetyMarginTokens === undefined ? {} : { safetyMarginTokens }),
    ...(pressure === undefined ? {} : { pressure }),
    ...(omittedUnits === undefined ? {} : { omittedUnits }),
  };
}
