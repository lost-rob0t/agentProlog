import { ProtocolError } from "./tools-protocol.js";
import { createToolsClient } from "./bridge-client.js";
import { generateToolDefinitions } from "./psl.js";

export const TOOLS_SERVICE_NAME = "agentPrologRlmTools";
export const BRIDGE_SERVICE_NAME = "agentPrologRlm";

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

async function discoverCatalog(client, config) {
  if (config.catalog) return config.catalog;
  if (config.pslCatalog) return config.pslCatalog;
  if (typeof client.list === "function") {
    const response = await client.list({ sessionId: config.sessionId ?? "plugin", requestId: config.requestId ?? "plugin-1" });
    if (Array.isArray(response?.tools)) return { tools: response.tools };
    if (Array.isArray(response?.payload?.tools)) return { tools: response.payload.tools };
    if (Array.isArray(response?.catalog)) return response.catalog;
  }
  throw new ProtocolError("malformed_frame", "tools catalog could not be discovered");
}

export async function applyTools(ctx, config = {}, { client: injectedClient } = {}) {
  if (!ctx || typeof ctx.effect !== "function") {
    throw new ProtocolError("cordis_context_required", "Cordis context with effect() is required");
  }

  let client = injectedClient;
  if (!client) {
    let bridge = null;
    if (typeof ctx.get === "function") {
      try {
        bridge = ctx.get(BRIDGE_SERVICE_NAME);
      } catch {
        bridge = null;
      }
    }
    if (!bridge && config.bridge) bridge = config.bridge;
    if (!bridge && typeof ctx.get === "function") {
      throw new ProtocolError("bridge_service_required", "agentPrologRlm bridge service is required");
    }
    if (bridge) {
      if (typeof bridge.request !== "function" && typeof bridge.list !== "function") {
        throw new ProtocolError("bridge_service_required", "bridge service must expose request() or list()");
      }
      client = typeof bridge.list === "function" && typeof bridge.request !== "function"
        ? bridge
        : createToolsClient(bridge, { capabilities: config.capabilities ?? { tools: true } });
    }
  }

  if (!client) {
    throw new ProtocolError("bridge_service_required", "agentPrologRlm bridge service is required");
  }

  if (typeof ctx.provide !== "function" && typeof ctx.set !== "function") {
    throw new ProtocolError("cordis_service_api_required", "Cordis context cannot publish tools service");
  }

  const catalog = await discoverCatalog(client, config);
  const descriptors = generateToolDefinitions(catalog);

  const tools = Object.freeze(descriptors.map(d => Object.freeze({ ...d })));

  const service = Object.freeze({ client, tools });

  let removeService = null;
  let published = false;

  const dispose = ctx.effect(async () => {
    if (published) {
      try {
        await removeService?.();
      } finally {
        published = false;
      }
    }
  });

  if (typeof ctx.provide === "function") {
    removeService = await ctx.provide(TOOLS_SERVICE_NAME, service);
  } else {
    ctx.set(TOOLS_SERVICE_NAME, service);
    removeService = () => ctx.set(TOOLS_SERVICE_NAME, undefined);
  }
  published = true;

  const register = ctx.get?.("tools")?.register ?? (typeof ctx.registerTool === "function" ? (def) => ctx.registerTool(def) : null);
  if (register) {
    for (const tool of descriptors) {
      try {
        await register(tool);
      } catch (error) {
        if (typeof config.onRegisterError === "function") {
          try {
            await config.onRegisterError(error, tool);
          } catch {
            // headless: ignore hook errors
          }
        } else if (config.strictRegister !== true) {
          // headless: skip silently if registration fails
        } else {
          throw error;
        }
      }
    }
  }

  return { service, dispose, tools };
}
