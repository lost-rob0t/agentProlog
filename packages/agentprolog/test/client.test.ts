import { readFileSync } from "node:fs";

import { afterEach, describe, expect, it, vi } from "vitest";

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("AgentProlog browser plugin bundle", () => {
  it("registers the settings section, context dock, and mode controls through the plugin slot API", async () => {
    const code = readFileSync(new URL("../client.js", import.meta.url), "utf8");
    let registration: { id: string; factory: (require: (id: string) => unknown) => Record<string, unknown> } | undefined;
    const fakeWindow = {
      __ModuleLoader__: {
        load(value: typeof registration) {
          registration = value;
        },
      },
    };
    vi.stubGlobal("window", fakeWindow);
    new Function("window", code)(fakeWindow);
    expect(registration?.id).toBe("@agentprolog/dsh");

    const reactStub = {
      createElement: () => null,
      useState: (initial: unknown) => [initial, () => undefined],
      useEffect: () => undefined,
      useMemo: (factory: () => unknown) => factory(),
    };
    const exports = registration!.factory((specifier: string) => {
      if (specifier === "react") return reactStub;
      throw new Error(`unexpected require: ${specifier}`);
    });
    expect(typeof exports.apply).toBe("function");
    expect(exports.inject).toEqual(["slots", "sessions", "connection", "settingsScope", "remote"]);

    const registrations: Array<{ def: { name: string; id?: string; inject?: (sessionId?: string) => unknown }; component: unknown }> = [];
    const injectedSlots: string[] = [];
    const scope = {
      getSnapshot: () => ({ status: "ready", value: { maxIterations: 4 }, base: { maxIterations: 2 }, user: { maxIterations: 4 }, writable: true, mode: "host", revision: 1 }),
      subscribe: () => () => undefined,
      set: async () => undefined,
      unset: async () => undefined,
    };
    const fakeFetch = vi.fn(async () => new Response(JSON.stringify({
      ok: true,
      state: {
        runtime: { runtime: "prolog-rlm", default_mode: "direct", modes: ["direct", "symbolic", "symbolic-recursive"], protocol_version: 1, capabilities: {} },
        budgets: { maxIterations: 4 },
        skills: [{ name: "rlm-operate", description: "core" }],
        roots: [],
        sessions: {},
        providerCache: { openrouter: { provider: "openrouter", turns: 1, cacheReadTokens: 64, cacheWriteTokens: 0, cacheHitPercent: 64 } },
        updated_at: "2026-12-28T00:00:00Z",
      },
    }), { status: 200, headers: { "content-type": "application/json" } }));
    vi.stubGlobal("fetch", fakeFetch);

    const ctx = {
      effect: (body: () => unknown) => {
        body();
      },
      settingsScope: {
        bind: () => scope,
      },
      slots: {
        inject: (key: string, callback: () => () => void) => {
          injectedSlots.push(key);
          callback();
          return () => undefined;
        },
        register: (def: { name: string; id?: string; inject?: (sessionId?: string) => unknown }, component: unknown) => {
          registrations.push({ def, component });
          return () => undefined;
        },
      },
      sessions: {},
    };

    (exports.apply as (context: unknown) => void)(ctx);
    expect(injectedSlots).toEqual([
      "settings.section",
      "conversation.composer.dock",
      "conversation.session.header.actions",
    ]);
    expect(registrations.map(entry => [entry.def.name, entry.def.id])).toEqual([
      ["settings.section", "agentprolog"],
      ["conversation.composer.dock", "agentprolog-context"],
      ["conversation.session.header.actions", "agentprolog-mode"],
    ]);

    const sectionFace = registrations[0]!.def.inject?.() as {
      refresh: () => Promise<void>;
      saveBudgets: (edits: unknown[]) => Promise<boolean>;
      loadDir: (path: string) => Promise<boolean>;
      hooks: { app: { getSnapshot: () => { budgets: Record<string, number>; skills: Array<{ name: string }>; providerCache: Record<string, { cacheReadTokens: number }> } } };
    };
    await sectionFace.refresh();
    expect(fakeFetch).toHaveBeenCalledWith("/agentprolog/state", expect.anything());
    expect(sectionFace.hooks.app.getSnapshot().budgets).toEqual({ maxIterations: 4 });
    expect(sectionFace.hooks.app.getSnapshot().skills.map(skill => skill.name)).toEqual(["rlm-operate"]);
    expect(sectionFace.hooks.app.getSnapshot().providerCache.openrouter?.cacheReadTokens).toBe(64);

    const dockFace = registrations[1]!.def.inject?.() as { hooks: { app: unknown }; refresh: () => Promise<void> };
    expect(dockFace.hooks.app).toBe(sectionFace.hooks.app);
    const modeFace = registrations[2]!.def.inject?.("session-1") as { setMode: (mode: string) => Promise<void> };
    await expect(modeFace.setMode("symbolic")).resolves.toBeUndefined();
  });
});
