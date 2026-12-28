import { mkdtemp, mkdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import { PROTOCOL_VERSION, type RequestFrame } from "../src/protocol.js";
import { SkillSourceError, SkillSourceManager, type GitRunner } from "../src/skills-manager.js";

const cleanup: string[] = [];

afterEach(async () => {
  for (const path of cleanup.splice(0)) await rm(path, { recursive: true, force: true });
});

async function tempDir(prefix: string): Promise<string> {
  const path = await mkdtemp(join(tmpdir(), prefix));
  cleanup.push(path);
  return path;
}

async function makeSkillDir(name = "demo-skill"): Promise<string> {
  const root = await tempDir("agentprolog-skills-");
  const skill = join(root, name);
  await mkdir(skill, { recursive: true });
  await writeFile(join(skill, "SKILL.md"), "---\nname: demo-skill\ndescription: demo\n---\n# Demo\n", "utf8");
  return root;
}

function makeTransport(skills = [{ name: "demo-skill", description: "demo" }]) {
  const frames: RequestFrame[] = [];
  return {
    frames,
    transport: {
      async request(frame: RequestFrame) {
        frames.push(frame);
        if (frame.operation === "skill.load") return { payload: { loaded: skills.length, skills } };
        if (frame.operation === "skill.list") return { payload: { skills } };
        if (frame.operation === "skill.reset") return { payload: { skills: [{ name: "rlm-operate", description: "core" }] } };
        throw new Error(`unexpected operation: ${frame.operation}`);
      },
    },
  };
}

describe("SkillSourceManager", () => {
  it("loads a local directory through the canonical skill.load boundary", async () => {
    const root = await makeSkillDir();
    const cacheDir = await tempDir("agentprolog-cache-");
    const { transport, frames } = makeTransport();
    const manager = new SkillSourceManager({ transport, cacheDir });

    const skills = await manager.loadDirectory(root);
    expect(skills).toEqual([{ name: "demo-skill", description: "demo" }]);
    expect(manager.listRoots()).toEqual([{ source: "external", path: root }]);
    expect(frames[0]).toMatchObject({
      version: PROTOCOL_VERSION,
      operation: "skill.load",
      payload: { roots: [{ source: "external", path: root }] },
    });
  });

  it("rejects missing directories and directories without SKILL.md", async () => {
    const cacheDir = await tempDir("agentprolog-cache-");
    const empty = await tempDir("agentprolog-empty-");
    const { transport } = makeTransport();
    const manager = new SkillSourceManager({ transport, cacheDir });

    await expect(manager.loadDirectory(join(empty, "missing"))).rejects.toMatchObject({ code: "skill_dir_not_found" });
    await expect(manager.loadDirectory(empty)).rejects.toMatchObject({ code: "no_skills_found" });
    await expect(manager.loadDirectory("")).rejects.toMatchObject({ code: "invalid_skill_path" });
  });

  it("clones a git repository into the managed cache and loads it", async () => {
    const cacheDir = await tempDir("agentprolog-cache-");
    const { transport, frames } = makeTransport();
    const calls: string[][] = [];
    const gitRunner: GitRunner = async (args) => {
      calls.push([...args]);
      const target = args[args.length - 1]!;
      await mkdir(join(target, "skill"), { recursive: true });
      await writeFile(join(target, "skill", "SKILL.md"), "---\nname: git-skill\ndescription: git\n---\n# Git\n", "utf8");
    };
    const manager = new SkillSourceManager({ transport, cacheDir, gitRunner });

    await manager.loadGit("https://example.com/org/repo.git", "main");
    expect(calls).toHaveLength(1);
    expect(calls[0]?.slice(0, 6)).toEqual(["clone", "--depth", "1", "--branch", "main", "--"]);
    expect(calls[0]?.[6]).toBe("https://example.com/org/repo.git");
    expect(manager.listRoots()).toHaveLength(1);
    expect(manager.listRoots()[0]?.path).toMatch(/git-repo-[0-9a-f]{10}$/u);
    expect(frames[0]?.operation).toBe("skill.load");
  });

  it("rejects unsafe git URLs and refs before invoking git", async () => {
    const cacheDir = await tempDir("agentprolog-cache-");
    const { transport } = makeTransport();
    let called = false;
    const manager = new SkillSourceManager({
      transport,
      cacheDir,
      gitRunner: async () => { called = true; },
    });

    await expect(manager.loadGit("--upload-pack=evil")).rejects.toMatchObject({ code: "invalid_git_url" });
    await expect(manager.loadGit("https://user:token@example.com/repo.git")).rejects.toMatchObject({ code: "invalid_git_url" });
    await expect(manager.loadGit("https://example.com/repo.git", "-c evil")).rejects.toMatchObject({ code: "invalid_git_ref" });
    expect(called).toBe(false);
  });

  it("fetches a raw SKILL.md URL and loads the materialized package", async () => {
    const cacheDir = await tempDir("agentprolog-cache-");
    const { transport, frames } = makeTransport();
    const fetchImpl = (async () => new Response("---\nname: url-skill\ndescription: url\n---\n# URL\n", {
      status: 200,
      headers: { "content-type": "text/markdown" },
    })) as typeof fetch;
    const manager = new SkillSourceManager({ transport, cacheDir, fetchImpl });

    await manager.loadUrl("https://example.com/skills/demo.md", "custom");
    const root = manager.listRoots()[0];
    expect(root?.path).toMatch(/url-custom-[0-9a-f]{10}$/u);
    const written = await readFile(join(root!.path, "SKILL.md"), "utf8");
    expect(written).toContain("name: url-skill");
    expect(frames[0]?.operation).toBe("skill.load");
  });

  it("rejects non-SKILL.md URL responses and oversized documents", async () => {
    const cacheDir = await tempDir("agentprolog-cache-");
    const { transport } = makeTransport();
    const htmlManager = new SkillSourceManager({
      transport,
      cacheDir,
      fetchImpl: (async () => new Response("<html>not a skill</html>", { status: 200 })) as typeof fetch,
    });
    await expect(htmlManager.loadUrl("https://example.com/SKILL.md")).rejects.toMatchObject({ code: "invalid_skill_document" });

    const bigManager = new SkillSourceManager({
      transport,
      cacheDir,
      fetchImpl: (async () => new Response("---\nname: big\n---\n" + "x".repeat(200_000), { status: 200 })) as typeof fetch,
    });
    await expect(bigManager.loadUrl("https://example.com/big.md")).rejects.toMatchObject({ code: "skill_url_too_large" });

    const badUrlManager = new SkillSourceManager({ transport, cacheDir });
    await expect(badUrlManager.loadUrl("file:///etc/passwd")).rejects.toMatchObject({ code: "invalid_skill_url" });
  });

  it("resets the catalog and clears loaded roots", async () => {
    const cacheDir = await tempDir("agentprolog-cache-");
    const { transport, frames } = makeTransport();
    const manager = new SkillSourceManager({ transport, cacheDir });
    await manager.seed([{ name: "demo-skill", description: "demo" }], [{ source: "external", path: "/tmp/demo" }]);

    const skills = await manager.reset();
    expect(skills).toEqual([{ name: "rlm-operate", description: "core" }]);
    expect(manager.listRoots()).toEqual([]);
    expect(frames[0]?.operation).toBe("skill.reset");
    expect(new SkillSourceError("x", "y", 418).status).toBe(418);
  });
});
