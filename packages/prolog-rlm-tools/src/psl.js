import { ProtocolError } from "./tools-protocol.js";

export const KNOWN_EFFECT_CLASSES = new Set(["read", "write", "execute", "network", "admin"]);

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

export function generateToolDefinitions(catalog) {
  if (!isPlainObject(catalog)) {
    throw new ProtocolError("malformed_frame", "catalog must be an object");
  }
  if (!Array.isArray(catalog.tools)) {
    throw new ProtocolError("malformed_frame", "catalog.tools must be an array");
  }

  const descriptors = catalog.tools.map(tool => {
    if (!isPlainObject(tool)) {
      throw new ProtocolError("malformed_frame", "tool entry must be an object");
    }
    const def = {
      name: tool.name,
      description: tool.description,
      parameters: tool.parameters,
      effect: tool.effect,
      max_output_bytes: tool.max_output_bytes,
      timeout_ms: tool.timeout_ms,
    };
    if (tool.capability !== undefined) def.capability = tool.capability;
    return Object.freeze(def);
  });

  validateGeneratedDefinitions(descriptors);
  return descriptors;
}

export function validateGeneratedDefinitions(defs) {
  if (!Array.isArray(defs)) {
    throw new ProtocolError("malformed_frame", "definitions must be an array");
  }
  const seen = new Set();
  for (const def of defs) {
    if (!isPlainObject(def)) {
      throw new ProtocolError("malformed_frame", "definition must be an object");
    }
    if (typeof def.name !== "string" || def.name.length === 0) {
      throw new ProtocolError("malformed_frame", "definition name must be a non-empty string");
    }
    if (seen.has(def.name)) {
      throw new ProtocolError("malformed_frame", `duplicate tool name: ${def.name}`);
    }
    seen.add(def.name);
    if (def.capability !== undefined && def.capability !== def.name) {
      throw new ProtocolError("malformed_frame", `capability ${def.capability} does not match tool name ${def.name}`);
    }
    if (!isPlainObject(def.parameters) || !isPlainObject(def.parameters.arguments) || !isPlainObject(def.parameters.result)) {
      throw new ProtocolError("malformed_frame", `tool ${def.name} must define arguments and result schemas`);
    }
    if (typeof def.effect !== "string") {
      throw new ProtocolError("malformed_frame", `tool ${def.name} effect must be a string`);
    }
    const effectClass = def.effect.split(":")[0];
    if (!KNOWN_EFFECT_CLASSES.has(effectClass)) {
      throw new ProtocolError("malformed_frame", `unknown effect class for tool ${def.name}: ${def.effect}`);
    }
  }
  return defs;
}
