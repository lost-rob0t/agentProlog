import type { IncomingMessage, ServerResponse } from "node:http";

import type { Context } from "@deepseek-ai/cordis";

import { SkillSourceError, type SkillSourceManager } from "./skills-manager.js";

export interface AgentPrologGuiStateProvider {
  state(): Record<string, unknown>;
  readonly skills: SkillSourceManager;
  readonly logger?: { info?: (message: string) => void; warn?: (message: string) => void };
}

const MAX_BODY_BYTES = 64 * 1024;

function sendJson(response: ServerResponse, status: number, payload: unknown): void {
  const body = JSON.stringify(payload);
  response.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(body),
    "Cache-Control": "no-store",
  });
  response.end(body);
}

function isLoopbackHostname(host: string): boolean {
  const trimmed = host.trim().toLowerCase();
  const bracket = /^\[([^\]]+)\](?::\d+)?$/u.exec(trimmed);
  if (bracket !== null) return bracket[1] === "::1";
  const colon = trimmed.lastIndexOf(":");
  const name = colon > 0 && /^\d+$/u.test(trimmed.slice(colon + 1)) ? trimmed.slice(0, colon) : trimmed;
  return name === "localhost" || name === "127.0.0.1" || name === "::1";
}

function isLoopbackRemote(address: string | undefined): boolean {
  if (address === undefined || address.length === 0) return true;
  return address === "127.0.0.1" || address === "::1" || address === "::ffff:127.0.0.1";
}

function isLoopbackRequest(request: IncomingMessage): boolean {
  const host = request.headers.host;
  if (typeof host !== "string" || !isLoopbackHostname(host)) return false;
  return isLoopbackRemote(request.socket?.remoteAddress);
}

async function readJsonBody(request: IncomingMessage): Promise<Record<string, unknown>> {
  const chunks: Buffer[] = [];
  let total = 0;
  for await (const chunk of request) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk));
    total += buffer.byteLength;
    if (total > MAX_BODY_BYTES) throw new SkillSourceError("body_too_large", `request body exceeds ${MAX_BODY_BYTES} bytes`, 413);
    chunks.push(buffer);
  }
  if (total === 0) return {};
  let parsed: unknown;
  try {
    parsed = JSON.parse(Buffer.concat(chunks, total).toString("utf8"));
  } catch {
    throw new SkillSourceError("invalid_json", "request body must be valid JSON", 400);
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    throw new SkillSourceError("invalid_json", "request body must be a JSON object", 400);
  }
  return parsed as Record<string, unknown>;
}

/**
 * HTTP handler for the plugin-owned `/agentprolog` route. State reads and
 * skill-source management are loopback-only because the latter can touch the
 * filesystem and network.
 */
export function createAgentPrologGuiHandler(provider: AgentPrologGuiStateProvider) {
  return async (request: IncomingMessage, response: ServerResponse): Promise<void> => {
    if (!isLoopbackRequest(request)) {
      sendJson(response, 403, { ok: false, error: { code: "forbidden", message: "AgentProlog GUI route is loopback-only" } });
      return;
    }
    const pathname = new URL(request.url ?? "/", "http://127.0.0.1").pathname;
    const method = request.method ?? "GET";
    try {
      if (pathname === "/agentprolog/state" && method === "GET") {
        sendJson(response, 200, { ok: true, state: provider.state() });
        return;
      }
      if (pathname === "/agentprolog/skills/reset" && method === "POST") {
        await readJsonBody(request);
        await provider.skills.reset();
        sendJson(response, 200, { ok: true, state: provider.state() });
        return;
      }
      if (method === "POST") {
        const body = await readJsonBody(request);
        if (pathname === "/agentprolog/skills/load-dir") {
          await provider.skills.loadDirectory(body.path);
          sendJson(response, 200, { ok: true, state: provider.state() });
          return;
        }
        if (pathname === "/agentprolog/skills/load-git") {
          await provider.skills.loadGit(body.url, body.ref);
          sendJson(response, 200, { ok: true, state: provider.state() });
          return;
        }
        if (pathname === "/agentprolog/skills/load-url") {
          await provider.skills.loadUrl(body.url, body.name);
          sendJson(response, 200, { ok: true, state: provider.state() });
          return;
        }
      }
      sendJson(response, 404, { ok: false, error: { code: "not_found", message: `unknown AgentProlog route: ${method} ${pathname}` } });
    } catch (error) {
      if (error instanceof SkillSourceError) {
        sendJson(response, error.status, { ok: false, error: { code: error.code, message: error.message } });
        return;
      }
      provider.logger?.warn?.(`agentprolog gui route failed: ${error instanceof Error ? error.message : String(error)}`);
      sendJson(response, 500, { ok: false, error: { code: "gui_route_failed", message: "AgentProlog GUI request failed" } });
    }
  };
}

interface WebServerLike {
  register(route: { kind: "prefix"; path: string; handler: (req: IncomingMessage, res: ServerResponse) => void | Promise<void> }): () => void;
}

/**
 * Register the plugin-owned GUI route on the DSH web server when the web
 * composition provides one. Headless/TUI compositions simply skip it.
 */
export function registerAgentPrologGui(ctx: Context, provider: AgentPrologGuiStateProvider): (() => void) | undefined {
  // Cordis only exposes injected services as properties; read the optional
  // webServer through ctx.get() so headless/TUI compositions without an
  // injected webServer still start instead of throwing.
  const get = (ctx as unknown as { get?: (name: string) => unknown }).get;
  const webServer = get?.call(ctx, "webServer") as WebServerLike | undefined;
  if (webServer === undefined || typeof webServer.register !== "function") return undefined;
  return webServer.register({
    kind: "prefix",
    path: "/agentprolog",
    handler: createAgentPrologGuiHandler(provider),
  });
}
