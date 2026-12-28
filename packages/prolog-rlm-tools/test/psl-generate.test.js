import assert from "node:assert/strict";
import test from "node:test";
import { generateToolDefinitions, validateGeneratedDefinitions } from "../src/psl.js";

function argumentsSchema() {
  return {
    type: "object",
    properties: { path: { type: "string" } },
    required: ["path"],
    additionalProperties: false,
  };
}

function resultSchema() {
  return {
    type: "object",
    properties: { bytes: { type: "integer" } },
    required: ["bytes"],
    additionalProperties: false,
  };
}

test("generateToolDefinitions maps catalog verbatim", () => {
  const parameters = { arguments: argumentsSchema(), result: resultSchema() };
  const catalog = {
    pack: "filesystem",
    library: "filesystem",
    category: "coding",
    tools: [
      {
        name: "read_file",
        description: "Read a workspace file",
        parameters,
        effect: "read:filesystem",
        max_output_bytes: 65536,
        timeout_ms: 5000,
      },
    ],
  };
  const defs = generateToolDefinitions(catalog);
  assert.equal(defs.length, 1);
  assert.equal(Object.isFrozen(defs[0]), true);
  // verbatim — same object references, nothing added or dropped
  assert.equal(defs[0].parameters, parameters);
  assert.equal(defs[0].name, "read_file");
  assert.deepEqual(defs[0], {
    name: "read_file",
    description: "Read a workspace file",
    parameters,
    effect: "read:filesystem",
    max_output_bytes: 65536,
    timeout_ms: 5000,
  });
});

test("validateGeneratedDefinitions rejects duplicate names", () => {
  const def = { name: "read_file", description: "", parameters: { arguments: argumentsSchema(), result: resultSchema() }, effect: "read:filesystem", max_output_bytes: 1, timeout_ms: 1 };
  assert.throws(
    () => validateGeneratedDefinitions([def, { ...def }]),
    error => error.code === "malformed_frame" && /duplicate/.test(error.message),
  );
});

test("validateGeneratedDefinitions rejects capability mismatch", () => {
  const badCapability = { name: "read_file", capability: "write_file", description: "", parameters: { arguments: argumentsSchema(), result: resultSchema() }, effect: "read:filesystem", max_output_bytes: 1, timeout_ms: 1 };
  assert.throws(
    () => validateGeneratedDefinitions([badCapability]),
    error => error.code === "malformed_frame",
  );
});

test("validateGeneratedDefinitions rejects unknown effect class", () => {
  const badEffect = { name: "read_file", description: "", parameters: { arguments: argumentsSchema(), result: resultSchema() }, effect: "magic:filesystem", max_output_bytes: 1, timeout_ms: 1 };
  assert.throws(
    () => validateGeneratedDefinitions([badEffect]),
    error => error.code === "malformed_frame" && /unknown effect class/i.test(error.message),
  );
});

test("validateGeneratedDefinitions rejects missing arguments/result and empty names", () => {
  const missingArgs = { name: "t", description: "", parameters: { result: resultSchema() }, effect: "read:x", max_output_bytes: 1, timeout_ms: 1 };
  assert.throws(() => validateGeneratedDefinitions([missingArgs]), error => error.code === "malformed_frame");

  const missingResult = { name: "t", description: "", parameters: { arguments: argumentsSchema() }, effect: "read:x", max_output_bytes: 1, timeout_ms: 1 };
  assert.throws(() => validateGeneratedDefinitions([missingResult]), error => error.code === "malformed_frame");

  const emptyName = { name: "", description: "", parameters: { arguments: argumentsSchema(), result: resultSchema() }, effect: "read:x", max_output_bytes: 1, timeout_ms: 1 };
  assert.throws(() => validateGeneratedDefinitions([emptyName]), error => error.code === "malformed_frame");
});
