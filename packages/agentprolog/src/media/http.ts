import { MediaError, isRecord } from "./types.js";

export function joinUrl(base: string, path: string): string {
  if (/^https?:\/\//i.test(path)) return path;
  const trimmedBase = base.replace(/\/+$/u, "");
  const trimmedPath = path.replace(/^\/+/u, "");
  return `${trimmedBase}/${trimmedPath}`;
}

export interface HttpOptions {
  readonly method?: string;
  readonly headers?: Readonly<Record<string, string>>;
  readonly body?: string;
  readonly signal?: AbortSignal;
  readonly timeoutMs?: number;
  readonly fetch?: typeof fetch;
}

function combineSignals(timeoutMs: number | undefined, signal: AbortSignal | undefined): {
  readonly signal: AbortSignal;
  readonly cleanup: () => void;
} {
  const controller = new AbortController();
  const onAbort = (): void => controller.abort(signal?.reason);
  if (signal !== undefined) {
    if (signal.aborted) controller.abort(signal.reason);
    else signal.addEventListener("abort", onAbort, { once: true });
  }
  let timer: ReturnType<typeof setTimeout> | undefined;
  if (timeoutMs !== undefined && timeoutMs > 0) {
    timer = setTimeout(() => controller.abort(new MediaError("timeout", `request timed out after ${timeoutMs}ms`)), timeoutMs);
  }
  return {
    signal: controller.signal,
    cleanup: () => {
      if (timer !== undefined) clearTimeout(timer);
      signal?.removeEventListener("abort", onAbort);
    },
  };
}

async function request(url: string, options: HttpOptions): Promise<Response> {
  const fetchFn = options.fetch ?? globalThis.fetch;
  if (typeof fetchFn !== "function") {
    throw new MediaError("fetch_unavailable", "no fetch implementation is available");
  }
  const combined = combineSignals(options.timeoutMs, options.signal);
  try {
    return await fetchFn(url, {
      method: options.method ?? "GET",
      headers: { ...options.headers },
      ...(options.body === undefined ? {} : { body: options.body }),
      signal: combined.signal,
    });
  } catch (error) {
    if (error instanceof MediaError) throw error;
    const aborted = combined.signal.aborted;
    if (aborted) {
      const reason = combined.signal.reason;
      if (reason instanceof MediaError) throw reason;
      throw new MediaError("aborted", `request aborted: ${url}`);
    }
    throw new MediaError("network_error", `request failed for ${url}: ${error instanceof Error ? error.message : String(error)}`);
  } finally {
    combined.cleanup();
  }
}

export async function readErrorBody(response: Response, limit = 4096): Promise<string> {
  try {
    const text = await response.text();
    return text.length > limit ? `${text.slice(0, limit)}…` : text;
  } catch {
    return "";
  }
}

export async function fetchJson<T = unknown>(
  url: string,
  options: HttpOptions & { readonly maxBytes?: number } = {},
): Promise<T> {
  const response = await request(url, options);
  if (!response.ok) {
    const body = await readErrorBody(response);
    throw new MediaError(
      "http_error",
      `HTTP ${response.status} from ${url}${body ? `: ${body}` : ""}`,
      { status: response.status, url },
    );
  }
  const text = await response.text();
  try {
    return JSON.parse(text) as T;
  } catch (error) {
    throw new MediaError(
      "invalid_json",
      `invalid JSON response from ${url}: ${error instanceof Error ? error.message : String(error)}`,
      { url },
    );
  }
}

export async function fetchBytes(
  url: string,
  options: HttpOptions & { readonly maxBytes?: number } = {},
): Promise<{ readonly bytes: Buffer; readonly contentType: string }> {
  const maxBytes = options.maxBytes ?? 100 * 1024 * 1024;
  const response = await request(url, options);
  if (!response.ok) {
    const body = await readErrorBody(response);
    throw new MediaError(
      "download_failed",
      `HTTP ${response.status} downloading ${url}${body ? `: ${body}` : ""}`,
      { status: response.status, url },
    );
  }
  const contentType = response.headers.get("content-type") ?? "application/octet-stream";
  const declared = Number(response.headers.get("content-length") ?? "");
  if (Number.isFinite(declared) && declared > maxBytes) {
    throw new MediaError("download_too_large", `download from ${url} exceeds ${maxBytes} bytes`);
  }
  if (response.body === null) {
    const buffer = Buffer.from(await response.arrayBuffer());
    if (buffer.byteLength > maxBytes) {
      throw new MediaError("download_too_large", `download from ${url} exceeds ${maxBytes} bytes`);
    }
    return { bytes: buffer, contentType };
  }
  const reader = response.body.getReader();
  const chunks: Buffer[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    if (value !== undefined) {
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => undefined);
        throw new MediaError("download_too_large", `download from ${url} exceeds ${maxBytes} bytes`);
      }
      chunks.push(Buffer.from(value));
    }
  }
  return { bytes: Buffer.concat(chunks, total), contentType };
}

export function sleep(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve, reject) => {
    if (signal?.aborted) {
      reject(new MediaError("aborted", "request aborted"));
      return;
    }
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", onAbort);
      resolve();
    }, ms);
    const onAbort = (): void => {
      clearTimeout(timer);
      reject(new MediaError("aborted", "request aborted"));
    };
    signal?.addEventListener("abort", onAbort, { once: true });
  });
}

export function errorMessage(error: unknown): string {
  if (error instanceof Error) return error.message;
  if (isRecord(error) && typeof error.message === "string") return error.message;
  return String(error);
}
