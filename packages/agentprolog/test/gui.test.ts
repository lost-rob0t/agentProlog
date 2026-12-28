import { createServer, request as httpRequest, type Server } from "node:http";
import type { AddressInfo } from "node:net";

import { afterEach, describe, expect, it } from "vitest";

import { createAgentPrologGuiHandler } from "../src/gui.js";
import type { SkillSourceManager } from "../src/skills-manager.js";

let server: Server | undefined;

afterEach(async () => {
  if (server !== undefined) {
    await new Promise<void>(resolve => server!.close(() => resolve()));
    server = undefined;
  }
});

async function start(handler: ReturnType<typeof createAgentPrologGuiHandler>): Promise<number> {
  server = createServer((req, res) => void handler(req, res));
  await new Promise<void>(resolve => server!.listen(0, "127.0.0.1", () => resolve()));
  return (server.address() as AddressInfo).port;
}

function fakeSkills(): SkillSourceManager {
  return {
    reset: async () => undefined,
    loadDirectory: async () => undefined,
    loadGit: async () => undefined,
    loadUrl: async () => undefined,
  } as unknown as SkillSourceManager;
}

describe("AgentProlog GUI route", () => {
  it("serves state and skill actions over loopback only", async () => {
    const calls: string[] = [];
    const skills = {
      reset: async () => { calls.push("reset"); },
      loadDirectory: async (path: unknown) => { calls.push(`dir:${String(path)}`); },
      loadGit: async (url: unknown, ref: unknown) => { calls.push(`git:${String(url)}:${String(ref)}`); },
      loadUrl: async (url: unknown, name: unknown) => { calls.push(`url:${String(url)}:${String(name)}`); },
    } as unknown as SkillSourceManager;
    const handler = createAgentPrologGuiHandler({
      state: () => ({ runtime: { runtime: "prolog-rlm" }, budgets: { maxIterations: 2 }, skills: [], roots: [], sessions: {} }),
      skills,
    });
    const port = await start(handler);
    const base = `http://127.0.0.1:${port}`;

    const state = await fetch(`${base}/agentprolog/state`);
    expect(state.status).toBe(200);
    expect(await state.json()).toMatchObject({
      ok: true,
      state: { runtime: { runtime: "prolog-rlm" }, budgets: { maxIterations: 2 } },
    });

    const dir = await fetch(`${base}/agentprolog/skills/load-dir`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ path: "/tmp/skills" }),
    });
    expect(dir.status).toBe(200);
    const git = await fetch(`${base}/agentprolog/skills/load-git`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ url: "https://example.com/repo.git", ref: "main" }),
    });
    expect(git.status).toBe(200);
    const url = await fetch(`${base}/agentprolog/skills/load-url`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ url: "https://example.com/SKILL.md", name: "demo" }),
    });
    expect(url.status).toBe(200);
    const reset = await fetch(`${base}/agentprolog/skills/reset`, { method: "POST", body: "{}" });
    expect(reset.status).toBe(200);
    expect(calls).toEqual([
      "dir:/tmp/skills",
      "git:https://example.com/repo.git:main",
      "url:https://example.com/SKILL.md:demo",
      "reset",
    ]);
  });

  it("rejects non-loopback Host headers and malformed JSON", async () => {
    const handler = createAgentPrologGuiHandler({ state: () => ({}), skills: fakeSkills() });
    const port = await start(handler);
    const status = await new Promise<number>((resolve, reject) => {
      const req = httpRequest({
        hostname: "127.0.0.1",
        port,
        path: "/agentprolog/state",
        method: "GET",
        headers: { host: "example.com" },
      }, response => {
        response.resume();
        resolve(response.statusCode ?? 0);
      });
      req.on("error", reject);
      req.end();
    });
    expect(status).toBe(403);

    const bad = await fetch(`http://127.0.0.1:${port}/agentprolog/skills/load-dir`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{not json",
    });
    expect(bad.status).toBe(400);
    expect(await bad.json()).toMatchObject({ ok: false, error: { code: "invalid_json" } });
  });

  it("returns the source error status for a rejected skill source", async () => {
    const { SkillSourceError } = await import("../src/skills-manager.js");
    const skills = {
      loadDirectory: async () => { throw new SkillSourceError("no_skills_found", "missing", 400); },
    } as unknown as SkillSourceManager;
    const handler = createAgentPrologGuiHandler({ state: () => ({}), skills });
    const port = await start(handler);
    const response = await fetch(`http://127.0.0.1:${port}/agentprolog/skills/load-dir`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ path: "/empty" }),
    });
    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({ ok: false, error: { code: "no_skills_found", message: "missing" } });
  });
});
