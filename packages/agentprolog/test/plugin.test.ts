import { describe, expect, it } from "vitest";

import { apply, type AgentPrologPluginConfig, type AgentPrologService, type PluginDeps } from "../src/plugin.js";
import type { SidecarTransport } from "../src/sidecar.js";
import { HARNESS, makeFakeContext, type FakeContext } from "./fakes.js";

function config(overrides: Partial<AgentPrologPluginConfig> = {}): AgentPrologPluginConfig {
  return {
    command: "/nix/store/fake-agentprolog-sidecar",
    harness: HARNESS,
    ...overrides,
  };
}

interface FakeTransportControls {
  readonly instances: FakeTransport[];
}

class FakeTransport {
  started = 0;
  stopped: string[] = [];
  constructor(_options: Record<string, unknown>) {
    controls.instances.push(this);
  }
  async start(): Promise<unknown> {
    this.started += 1;
    throw new Error("use startOk in tests");
  }
  async request(_frame?: { operation?: string }): Promise<Record<string, unknown>> {
    throw new Error("not wired");
  }
  onEvent(): () => void {
    return () => undefined;
  }
  async stop(reason: string): Promise<void> {
    this.stopped.push(reason);
  }
  capabilities(): Record<string, unknown> {
    return {};
  }
  activeBridge = null;
}

let controls: FakeTransportControls;

function makeTransportDeps(): PluginDeps & { controls: FakeTransportControls } {
  controls = { instances: [] };
  return { Transport: FakeTransport as unknown as typeof SidecarTransport, controls };
}

function fakeTransportFactory() {
  const deps = makeTransportDeps();
  const instances = deps.controls.instances;
  class FakeOkTransport extends FakeTransport {
    override capabilities(): Record<string, unknown> {
      return { modes: true };
    }
    override async request(frame: { operation?: string }): Promise<Record<string, unknown>> {
      if (frame.operation === "skill.load") {
        return { payload: { loaded: 1, skills: [{ name: "demo-skill", description: "a demo" }] } };
      }
      if (frame.operation === "skill.list") {
        return { payload: { skills: [{ name: "rlm-operate", description: "core skill" }] } };
      }
      if (frame.operation === "skill.reset") {
        return { payload: { skills: [{ name: "rlm-operate", description: "core skill" }] } };
      }
      throw new Error(`not wired: ${frame.operation}`);
    }
    override async start(): Promise<unknown> {
      this.started += 1;
      return {
        version: 1,
        request_id: "describe-1",
        session_id: "bridge",
        status: "ok",
        payload: { protocol_version: 1, runtime: "prolog-rlm", capabilities: { modes: true } },
      };
    }
  }
  return { Transport: FakeOkTransport as unknown as typeof SidecarTransport, instances };
}

describe("agentProlog DSH plugin", () => {
  it("mounts exactly one factory, the service, and the four commands", async () => {
    const ctx = makeFakeContext();
    const { Transport, instances } = fakeTransportFactory();
    await apply(ctx as unknown as never, config(), { Transport });
    const service = ctx.services.get("agentprolog") as AgentPrologService;
    expect(service).toBeDefined();
    expect(ctx.agents?.factories).toHaveLength(1);
    expect(ctx.services.get("agentprolog")).toBe(service);
    expect(ctx.commands?.registered.map(command => command.name)).toEqual([
      "direct",
      "direct-rlm",
      "symbolic",
      "symbolic-recursive",
    ]);
    expect(ctx.effects.length).toBeGreaterThan(0);
    expect(instances).toHaveLength(1);
  });

  it("service router is session-safe and exposed for inspection", async () => {
    const ctx = makeFakeContext();
    const { Transport } = fakeTransportFactory();
    await apply(ctx as unknown as never, config(), { Transport });
    const service = ctx.services.get("agentprolog") as AgentPrologService;
    expect(service.router.resolveMode("s1")).toBe("symbolic");
    service.router.setMode("s1", "direct");
    expect(service.router.resolveMode("s1")).toBe("direct");
    expect(service.router.resolveMode("s2")).toBe("symbolic");
    expect(service.capabilities()).toMatchObject({ modes: true });
  });

  it("rejects the CVE-2026-82533 vulnerable Harness before transport construction or activation", async () => {
    const ctx = makeFakeContext();
    const deps = makeTransportDeps();
    await expect(
      apply(ctx as unknown as never, config({
        harness: {
          version: "0.1.1-rc.2",
          revision: "b150a551b8d465e31e418e1b2eaf5e79bbb7d28e",
        },
      }), deps),
    ).rejects.toMatchObject({ code: "harness_version_mismatch" });
    expect(deps.controls.instances).toHaveLength(0);
    expect(ctx.agents?.factories).toHaveLength(0);
    expect(ctx.commands?.registered).toHaveLength(0);
    expect(ctx.services.size).toBe(0);
  });

  it("fails closed on harness revision mismatch", async () => {
    const ctx = makeFakeContext();
    const { Transport } = fakeTransportFactory();
    await expect(
      apply(ctx as unknown as never, config({ harness: { version: HARNESS.version, revision: "not-the-rev" } }), { Transport }),
    ).rejects.toMatchObject({ message: /unsupported DeepSeek Harness revision/ });
  });

  it("requires the nix-pinned sidecar command", async () => {
    const ctx = makeFakeContext();
    const { Transport } = fakeTransportFactory();
    await expect(apply(ctx as unknown as never, config({ command: "" }), { Transport })).rejects.toThrow(/sidecar command/);
  });

  it("degrades to a router-only plugin when ctx.commands is unavailable", async () => {
    const ctx = makeFakeContext({ withCommands: false });
    const { Transport } = fakeTransportFactory();
    await apply(ctx as unknown as never, config(), { Transport });
    const service = ctx.services.get("agentprolog") as AgentPrologService;
    expect(ctx.commands).toBeUndefined();
    expect(service.router.resolveMode("s1")).toBe("symbolic");
  });

  it("stops the transport when a Cordis effect disposer runs", async () => {
    const ctx = makeFakeContext();
    const { Transport, instances } = fakeTransportFactory();
    await apply(ctx as unknown as never, config(), { Transport });
    for (const cleanup of ctx.effects) cleanup();
    expect(instances[0]?.stopped).toEqual(["Cordis plugin unload"]);
  });

  it("rolls back registrations when startup fails mid-way", async () => {
    const ctx: FakeContext = makeFakeContext();
    const deps = makeTransportDeps();
    await expect(apply(ctx as unknown as never, config(), deps)).rejects.toThrow("use startOk in tests");
    expect(ctx.agents?.factories).toHaveLength(0);
    expect(ctx.services.size).toBe(0);
  });

  it("loads configured skill roots during startup, fail-closed", async () => {
    const ctx = makeFakeContext();
    const { Transport } = fakeTransportFactory();
    await apply(ctx as unknown as never, config({ skills: { roots: [{ source: "project", path: "skills" }] } }), { Transport });
    const logs: string[] = [];
    expect(ctx.services.get("agentprolog")).toBeDefined();
    void logs;

    const broken = makeFakeContext();
    class FailingSkillTransport extends FakeTransport {
      override async request(): Promise<Record<string, unknown>> {
        throw new Error("skill root missing");
      }
      override async start(): Promise<unknown> {
        this.started += 1;
        return {
          version: 1,
          request_id: "describe-1",
          session_id: "bridge",
          status: "ok",
          payload: { protocol_version: 1, runtime: "prolog-rlm", capabilities: {} },
        };
      }
    }
    await expect(
      apply(broken as unknown as never, config({ skills: { roots: [{ source: "external", path: "/missing" }] } }), {
        Transport: FailingSkillTransport as unknown as typeof SidecarTransport,
      }),
    ).rejects.toThrow("skill root missing");
    expect(broken.services.size).toBe(0);
    expect(broken.agents?.factories).toHaveLength(0);
  });

  it("discovers media models, registers tools, configures the sidecar bridge, and cleans up", async () => {
    const ctx = makeFakeContext();
    const registered: Array<{
      name: string;
      description: string;
      execute: (args: unknown, exec: unknown) => Promise<unknown>;
    }> = [];
    const toolsService = {
      register(definition: { name: string; description: string; execute: (args: unknown, exec: unknown) => Promise<unknown> }) {
        registered.push(definition);
        return () => {
          const index = registered.indexOf(definition);
          if (index >= 0) registered.splice(index, 1);
        };
      },
    };
    (ctx as unknown as { get: (name: string) => unknown }).get = name => (name === "tools" ? toolsService : undefined);

    const requests: Array<{ operation?: string; payload?: unknown }> = [];
    class MediaTransport extends FakeTransport {
      override async start(): Promise<unknown> {
        this.started += 1;
        return {
          version: 1,
          request_id: "describe-1",
          session_id: "bridge",
          status: "ok",
          payload: { protocol_version: 1, runtime: "prolog-rlm", capabilities: { modes: true } },
        };
      }
      override async request(frame: { operation?: string; payload?: unknown }): Promise<Record<string, unknown>> {
        requests.push(frame);
        if (frame.operation === "tools.configure") return { status: "ok", payload: {} };
        throw new Error(`not wired: ${frame.operation}`);
      }
    }

    const deps = makeTransportDeps();
    await apply(ctx as unknown as never, config({
      media: {
        providers: {
          nanogpt: {
            type: "nanogpt",
            discover: false,
            models: [
              { id: "manual-image", kind: "image", name: "Manual Image" },
              { id: "manual-video", kind: "video", name: "Manual Video" },
            ],
          },
        },
        outputDir: "generated/media",
      },
    }), { Transport: MediaTransport as unknown as typeof SidecarTransport });

    expect(registered.map(tool => tool.name)).toEqual([
      "media_list_models",
      "generate_image",
      "generate_video",
      "generate_audio",
    ]);
    const configure = requests.find(request => request.operation === "tools.configure");
    expect(configure).toBeDefined();
    const payload = configure?.payload as {
      bridge: { url: string; token: string };
      tools: Array<{ name: string; effect: string; parameters: { additional_properties?: boolean } }>;
    };
    expect(payload.bridge.url).toMatch(/^http:\/\/127\.0\.0\.1:\d+\/invoke$/u);
    expect(payload.bridge.token).toMatch(/^[0-9a-f]{48}$/u);
    expect(payload.tools.map(tool => tool.name)).toEqual([
      "media_list_models",
      "generate_image",
      "generate_video",
      "generate_audio",
    ]);
    expect(payload.tools.map(tool => tool.effect)).toEqual([
      "read",
      "network_write",
      "network_write",
      "network_write",
    ]);
    expect(payload.tools[1]?.parameters.additional_properties).toBe(false);

    const listTool = registered.find(tool => tool.name === "media_list_models");
    expect(listTool).toBeDefined();
    const listed = await listTool!.execute({ kind: "image" }, {});
    expect(listed).toMatchObject({ total: 1, models: [{ id: "manual-image", provider: "nanogpt", kind: "image" }] });

    for (const cleanup of ctx.effects) cleanup();
    expect(registered).toHaveLength(0);
    expect(deps.controls.instances[0]?.stopped).toEqual(["Cordis plugin unload"]);
    await new Promise(resolve => setTimeout(resolve, 25));
    await expect(fetch(payload.bridge.url, { method: "POST" })).rejects.toThrow();
  });

  it("registers the agentprolog settings namespace and applies live budget overrides", async () => {
    const ctx = makeFakeContext({ withSettings: true });
    const { Transport } = fakeTransportFactory();
    await apply(ctx as unknown as never, config({
      defaults: { maxIterations: 2, maxTotalTokens: 1000, timeLimit: 30 },
    }), { Transport });
    const service = ctx.services.get("agentprolog") as AgentPrologService;
    expect(ctx.settings?.registrations.has("agentprolog")).toBe(true);
    expect(service.state()).toMatchObject({
      budgets: { maxIterations: 2, maxTotalTokens: 1000, timeLimit: 30 },
      providerCache: {
        openrouter: { provider: "openrouter", turns: 0, cacheReadTokens: 0, cacheHitPercent: 0 },
        nanogpt: { provider: "nanogpt", turns: 0, cacheReadTokens: 0, cacheHitPercent: 0 },
      },
    });

    ctx.settings!.update("agentprolog", { maxIterations: 7, maxTotalTokens: 4096 });
    expect(service.state()).toMatchObject({
      budgets: { maxIterations: 7, maxTotalTokens: 4096, timeLimit: 30 },
    });
  });

  it("registers the loopback GUI route with runtime state and skill management", async () => {
    const ctx = makeFakeContext({ withSettings: true, withWebServer: true });
    const { Transport } = fakeTransportFactory();
    await apply(ctx as unknown as never, config({ defaults: { maxIterations: 2 } }), { Transport });
    const route = ctx.webServer!.routes.find(entry => entry.path === "/agentprolog");
    expect(route).toBeDefined();

    const { createServer } = await import("node:http");
    const server = createServer((req, res) => void (route!.handler as (r: unknown, s: unknown) => void)(req, res));
    await new Promise<void>(resolve => server.listen(0, "127.0.0.1", () => resolve()));
    try {
      const address = server.address() as { port: number };
      const base = `http://127.0.0.1:${address.port}`;
      const stateResponse = await fetch(`${base}/agentprolog/state`);
      expect(stateResponse.status).toBe(200);
      const stateBody = await stateResponse.json() as {
        ok: boolean;
        state: { runtime: { runtime: string }; budgets: { maxIterations: number }; skills: Array<{ name: string }> };
      };
      expect(stateBody.ok).toBe(true);
      expect(stateBody.state.runtime.runtime).toBe("prolog-rlm");
      expect(stateBody.state.budgets.maxIterations).toBe(2);
      expect(stateBody.state.skills.map(skill => skill.name)).toContain("rlm-operate");

      const { mkdtemp, mkdir, writeFile, rm } = await import("node:fs/promises");
      const { tmpdir } = await import("node:os");
      const { join } = await import("node:path");
      const root = await mkdtemp(join(tmpdir(), "agentprolog-plugin-skills-"));
      try {
        await mkdir(join(root, "demo"), { recursive: true });
        await writeFile(join(root, "demo", "SKILL.md"), "---\nname: demo-skill\ndescription: demo\n---\n# Demo\n", "utf8");
        const loadResponse = await fetch(`${base}/agentprolog/skills/load-dir`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ path: root }),
        });
        expect(loadResponse.status).toBe(200);
        const loadBody = await loadResponse.json() as { ok: boolean; state: { roots: Array<{ path: string }>; skills: Array<{ name: string }> } };
        expect(loadBody.ok).toBe(true);
        expect(loadBody.state.roots).toEqual([{ source: "external", path: root }]);
        expect(loadBody.state.skills.map(skill => skill.name)).toContain("demo-skill");
      } finally {
        await rm(root, { recursive: true, force: true });
      }
    } finally {
      await new Promise<void>(resolve => server.close(() => resolve()));
    }
    for (const cleanup of ctx.effects) cleanup();
    expect(ctx.webServer!.routes.find(entry => entry.path === "/agentprolog")).toBeUndefined();
  });

  it("rejects an invalid configured default mode", async () => {
    const ctx = makeFakeContext();
    const { Transport } = fakeTransportFactory();
    await expect(
      apply(ctx as unknown as never, config({ defaults: { mode: "auto" as never } }), { Transport }),
    ).rejects.toThrow(/unknown agentProlog mode/);
  });
});
