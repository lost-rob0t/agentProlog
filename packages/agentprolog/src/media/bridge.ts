import { randomBytes } from "node:crypto";
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";

import { MediaError, isRecord } from "./types.js";

export interface HostToolCallContext {
  readonly sessionId?: string;
  readonly cwd?: string;
  readonly signal?: AbortSignal;
}

export type HostToolHandler = (
  args: Record<string, unknown>,
  context: HostToolCallContext,
) => Promise<unknown>;

export interface HostToolBridgeOptions {
  readonly handlers: ReadonlyMap<string, HostToolHandler>;
  /** Map a sidecar session id to its workspace cwd for output confinement. */
  readonly resolveCwd?: (sessionId: string | undefined) => string | undefined;
  readonly logger?: { info?: (message: string) => void; warn?: (message: string) => void };
  readonly maxBodyBytes?: number;
}

export interface RunningHostToolBridge {
  readonly url: string;
  readonly token: string;
  readonly port: number;
  close(): Promise<void>;
}

const DEFAULT_MAX_BODY_BYTES = 1024 * 1024;

function sendJson(response: ServerResponse, status: number, payload: unknown): void {
  const body = JSON.stringify(payload);
  response.writeHead(status, {
    "Content-Type": "application/json",
    "Content-Length": Buffer.byteLength(body),
  });
  response.end(body);
}

async function readBody(request: IncomingMessage, maxBytes: number): Promise<string> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let total = 0;
    request.on("data", (chunk: Buffer) => {
      total += chunk.byteLength;
      if (total > maxBytes) {
        reject(new MediaError("body_too_large", `request body exceeds ${maxBytes} bytes`));
        request.destroy();
        return;
      }
      chunks.push(chunk);
    });
    request.on("end", () => resolve(Buffer.concat(chunks, total).toString("utf8")));
    request.on("error", error => reject(error));
  });
}

/**
 * Loopback HTTP bridge that lets the Prolog sidecar call host-owned tools
 * (media generation first). Bound to 127.0.0.1 with a per-process bearer token;
 * the sidecar is a child process and receives both values via `tools.configure`.
 */
export async function startHostToolBridge(options: HostToolBridgeOptions): Promise<RunningHostToolBridge> {
  const token = randomBytes(24).toString("hex");
  const maxBodyBytes = options.maxBodyBytes ?? DEFAULT_MAX_BODY_BYTES;
  const server: Server = createServer((request, response) => {
    void handle(request, response).catch(error => {
      options.logger?.warn?.(`agentprolog host tool bridge error: ${error instanceof Error ? error.message : String(error)}`);
      if (!response.headersSent) sendJson(response, 500, { ok: false, error: { code: "bridge_error", message: "internal bridge error" } });
      else response.end();
    });
  });

  async function handle(request: IncomingMessage, response: ServerResponse): Promise<void> {
    if (request.method !== "POST" || request.url !== "/invoke") {
      sendJson(response, 404, { ok: false, error: { code: "not_found", message: "unknown bridge route" } });
      return;
    }
    const authorization = request.headers.authorization;
    if (authorization !== `Bearer ${token}`) {
      sendJson(response, 401, { ok: false, error: { code: "unauthorized", message: "invalid bridge token" } });
      return;
    }
    let parsed: unknown;
    try {
      parsed = JSON.parse(await readBody(request, maxBodyBytes));
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      sendJson(response, 400, { ok: false, error: { code: "invalid_request", message } });
      return;
    }
    if (!isRecord(parsed) || typeof parsed.name !== "string" || parsed.name.length === 0) {
      sendJson(response, 400, { ok: false, error: { code: "invalid_request", message: "name must be a non-empty string" } });
      return;
    }
    const args = isRecord(parsed.args) ? parsed.args : {};
    const sessionId = typeof parsed.session_id === "string" && parsed.session_id.length > 0 ? parsed.session_id : undefined;
    const handler = options.handlers.get(parsed.name);
    if (handler === undefined) {
      sendJson(response, 200, { ok: false, error: { code: "unknown_tool", message: `unknown host tool: ${parsed.name}` } });
      return;
    }
    try {
      const cwd = options.resolveCwd?.(sessionId);
      const value = await handler(args, {
        ...(sessionId === undefined ? {} : { sessionId }),
        ...(cwd === undefined ? {} : { cwd }),
      });
      sendJson(response, 200, { ok: true, value });
    } catch (error) {
      const code = error instanceof MediaError ? error.code : "tool_failed";
      const message = error instanceof Error ? error.message : String(error);
      sendJson(response, 200, { ok: false, error: { code, message } });
    }
  }

  await new Promise<void>((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => resolve());
  });
  const address = server.address();
  if (address === null || typeof address === "string") {
    server.close();
    throw new MediaError("bridge_bind_failed", "host tool bridge did not receive a TCP port");
  }
  return {
    url: `http://127.0.0.1:${address.port}/invoke`,
    token,
    port: address.port,
    close: () => new Promise<void>((resolve, reject) => {
      server.close(error => (error === undefined ? resolve() : reject(error)));
    }),
  };
}
