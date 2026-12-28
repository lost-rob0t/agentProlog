import { createHash } from "node:crypto";
import { spawn } from "node:child_process";
import { mkdtemp, mkdir, readdir, rename, rm, stat, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import { basename, isAbsolute, join, resolve } from "node:path";

import { ProtocolError } from "./errors.js";
import { loadSkillRoots, listSkills, type SkillRoot, type SkillSummary, type SkillTransport } from "./skills.js";

const DEFAULT_URL_LIMIT_BYTES = 102_400;
const GIT_TIMEOUT_MS = 60_000;
const URL_TIMEOUT_MS = 15_000;
const MAX_SKILL_SCAN_ENTRIES = 4096;
const MAX_SKILL_SCAN_DEPTH = 16;

export class SkillSourceError extends ProtocolError {
  readonly status: number;

  constructor(code: string, message: string, status = 400) {
    super(code, message);
    this.name = "SkillSourceError";
    this.status = status;
  }
}

export interface GitRunnerOptions {
  readonly timeoutMs: number;
}

export type GitRunner = (args: readonly string[], options: GitRunnerOptions) => Promise<void>;

export interface SkillSourceManagerOptions {
  readonly transport: SkillTransport;
  /** Directory where git clones and fetched SKILL.md files are cached. */
  readonly cacheDir?: string;
  readonly fetchImpl?: typeof fetch;
  readonly gitRunner?: GitRunner;
  readonly logger?: { info?: (message: string) => void; warn?: (message: string) => void };
}

function defaultCacheDir(): string {
  const env = process.env.AGENTPROLOG_SKILLS_CACHE;
  if (typeof env === "string" && env.trim().length > 0) return resolve(expandHome(env.trim()));
  const stateHome = process.env.XDG_STATE_HOME;
  const base = typeof stateHome === "string" && stateHome.trim().length > 0
    ? resolve(expandHome(stateHome.trim()))
    : join(homedir(), ".local", "state");
  return join(base, "agentprolog", "skills");
}

function expandHome(input: string): string {
  if (input === "~") return homedir();
  if (input.startsWith("~/")) return join(homedir(), input.slice(2));
  return input;
}

function shortHash(value: string): string {
  return createHash("sha256").update(value).digest("hex").slice(0, 10);
}

function safeSegment(value: string, fallback: string): string {
  const cleaned = value.toLowerCase().replace(/[^a-z0-9._-]+/gu, "-").replace(/^-+|-+$/gu, "");
  return cleaned.length > 0 ? cleaned.slice(0, 48) : fallback;
}

async function directoryHasSkillFile(root: string): Promise<boolean> {
  let seen = 0;
  const visit = async (dir: string, depth: number): Promise<boolean> => {
    if (depth > MAX_SKILL_SCAN_DEPTH) return false;
    const entries = await readdir(dir, { withFileTypes: true });
    for (const entry of entries) {
      seen += 1;
      if (seen > MAX_SKILL_SCAN_ENTRIES) return false;
      if (entry.name === ".git") continue;
      const path = join(dir, entry.name);
      if (entry.isFile() && entry.name === "SKILL.md") return true;
      if (entry.isDirectory() && await visit(path, depth + 1)) return true;
    }
    return false;
  };
  return visit(root, 0);
}

function validateGitUrl(raw: string): string {
  const url = raw.trim();
  if (url.length === 0) throw new SkillSourceError("invalid_git_url", "git repository URL is required");
  if (/[\0\r\n]/u.test(url) || url.startsWith("-")) {
    throw new SkillSourceError("invalid_git_url", "git repository URL contains unsupported characters");
  }
  const scpLike = /^[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:[^\s]+$/u;
  if (scpLike.test(url)) return url;
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    throw new SkillSourceError("invalid_git_url", "git repository URL must be an http(s), ssh, git, or file URL");
  }
  if (!["https:", "http:", "ssh:", "git:", "file:"].includes(parsed.protocol)) {
    throw new SkillSourceError("invalid_git_url", `unsupported git URL scheme: ${parsed.protocol}`);
  }
  if ((parsed.protocol === "https:" || parsed.protocol === "http:") && (parsed.username !== "" || parsed.password !== "")) {
    throw new SkillSourceError("invalid_git_url", "credential-bearing URLs are not accepted; use SSH or a credential helper");
  }
  return url;
}

function validateRef(ref: string | undefined): string | undefined {
  if (ref === undefined || ref.trim() === "") return undefined;
  const value = ref.trim();
  if (!/^[A-Za-z0-9._/-]+$/u.test(value) || value.startsWith("-") || value.includes("..")) {
    throw new SkillSourceError("invalid_git_ref", "git ref contains unsupported characters");
  }
  return value;
}

function validateHttpUrl(raw: string): URL {
  const input = raw.trim();
  if (input.length === 0) throw new SkillSourceError("invalid_skill_url", "skill URL is required");
  if (/[\0\r\n]/u.test(input)) throw new SkillSourceError("invalid_skill_url", "skill URL contains unsupported characters");
  let url: URL;
  try {
    url = new URL(input);
  } catch {
    throw new SkillSourceError("invalid_skill_url", "skill URL must be a valid http(s) URL");
  }
  if (url.protocol !== "https:" && url.protocol !== "http:") {
    throw new SkillSourceError("invalid_skill_url", `unsupported skill URL scheme: ${url.protocol}`);
  }
  return url;
}

const defaultGitRunner: GitRunner = (args, options) => new Promise<void>((resolvePromise, reject) => {
  const child = spawn("git", [...args], {
    stdio: ["ignore", "pipe", "pipe"],
    shell: false,
    env: { ...process.env, GIT_TERMINAL_PROMPT: "0" },
  });
  let stderr = "";
  const timer = setTimeout(() => {
    child.kill("SIGTERM");
    reject(new SkillSourceError("git_clone_timeout", `git clone exceeded ${Math.round(options.timeoutMs / 1000)}s`, 504));
  }, options.timeoutMs);
  child.stderr?.setEncoding("utf8");
  child.stderr?.on("data", chunk => {
    if (stderr.length < 8192) stderr += String(chunk);
  });
  child.on("error", error => {
    clearTimeout(timer);
    reject(new SkillSourceError("git_unavailable", `git could not be started: ${error.message}`, 500));
  });
  child.on("exit", (code, signal) => {
    clearTimeout(timer);
    if (code === 0) {
      resolvePromise();
      return;
    }
    const detail = stderr.trim().split("\n").slice(-3).join(" ").slice(0, 500);
    reject(new SkillSourceError("git_clone_failed", `git clone failed (${String(code ?? signal)}): ${detail}`, 400));
  });
});

/**
 * Host-side manager for user-loaded Prolog-RLM skill sources. Directory roots
 * are admitted directly; git repositories are cloned into a managed cache and
 * URL loads materialize one raw SKILL.md document. Every source is then
 * admitted through the canonical sidecar `skill.load` boundary, which owns
 * package validation, size bounds, and symlink confinement.
 */
export class SkillSourceManager {
  private readonly transport: SkillTransport;
  private readonly cacheDir: string;
  private readonly fetchImpl: typeof fetch;
  private readonly gitRunner: GitRunner;
  private readonly logger: SkillSourceManagerOptions["logger"];
  private readonly roots: SkillRoot[] = [];
  private skills: SkillSummary[] = [];

  constructor(options: SkillSourceManagerOptions) {
    this.transport = options.transport;
    this.cacheDir = options.cacheDir ?? defaultCacheDir();
    this.fetchImpl = options.fetchImpl ?? fetch;
    this.gitRunner = options.gitRunner ?? defaultGitRunner;
    this.logger = options.logger;
  }

  listSkills(): SkillSummary[] {
    return [...this.skills];
  }

  listRoots(): SkillRoot[] {
    return this.roots.map(root => ({ ...root }));
  }

  async refresh(): Promise<SkillSummary[]> {
    this.skills = await listSkills(this.transport);
    return this.listSkills();
  }

  async seed(skills: readonly SkillSummary[], roots: readonly SkillRoot[] = []): Promise<void> {
    this.skills = [...skills];
    for (const root of roots) this.admitRootRecord(root);
  }

  private admitRootRecord(root: SkillRoot): void {
    if (this.roots.some(existing => existing.path === root.path)) return;
    this.roots.push({ ...root });
  }

  private async admitRoot(root: SkillRoot, loaded: readonly SkillSummary[]): Promise<SkillSummary[]> {
    this.admitRootRecord(root);
    this.skills = [...loaded];
    return this.listSkills();
  }

  async loadDirectory(input: unknown): Promise<SkillSummary[]> {
    if (typeof input !== "string" || input.trim().length === 0) {
      throw new SkillSourceError("invalid_skill_path", "skill directory path is required");
    }
    const raw = input.trim();
    if (/[\0\r\n]/u.test(raw)) throw new SkillSourceError("invalid_skill_path", "skill directory path contains unsupported characters");
    const expanded = expandHome(raw);
    const path = isAbsolute(expanded) ? resolve(expanded) : resolve(process.cwd(), expanded);
    let info;
    try {
      info = await stat(path);
    } catch {
      throw new SkillSourceError("skill_dir_not_found", `skill directory does not exist: ${path}`, 404);
    }
    if (!info.isDirectory()) throw new SkillSourceError("skill_dir_not_found", `skill path is not a directory: ${path}`, 400);
    if (!(await directoryHasSkillFile(path))) {
      throw new SkillSourceError("no_skills_found", `no SKILL.md package found under ${path}`, 400);
    }
    const root: SkillRoot = { source: "external", path };
    const loaded = await loadSkillRoots(this.transport, [root]);
    this.logger?.info?.(`agentprolog skills loaded dir=${path} count=${loaded.length}`);
    return this.admitRoot(root, loaded);
  }

  async loadGit(input: unknown, refInput?: unknown): Promise<SkillSummary[]> {
    const url = validateGitUrl(typeof input === "string" ? input : "");
    const ref = validateRef(typeof refInput === "string" ? refInput : undefined);
    await mkdir(this.cacheDir, { recursive: true });
    const parsedPath = url.includes("://") ? new URL(url).pathname : url.split(":").slice(1).join(":");
    const repoName = basename(parsedPath).replace(/\.git$/u, "");
    const target = join(this.cacheDir, `git-${safeSegment(repoName, "repo")}-${shortHash(url)}`);
    const temp = await mkdtemp(join(this.cacheDir, ".clone-"));
    try {
      const args = ["clone", "--depth", "1"];
      if (ref !== undefined) args.push("--branch", ref);
      args.push("--", url, temp);
      await this.gitRunner(args, { timeoutMs: GIT_TIMEOUT_MS });
      await rm(target, { recursive: true, force: true });
      await rename(temp, target);
    } catch (error) {
      await rm(temp, { recursive: true, force: true }).catch(() => undefined);
      throw error;
    }
    if (!(await directoryHasSkillFile(target))) {
      throw new SkillSourceError("no_skills_found", `repository contains no SKILL.md package: ${url}`, 400);
    }
    const root: SkillRoot = { source: "external", path: target };
    const loaded = await loadSkillRoots(this.transport, [root]);
    this.logger?.info?.(`agentprolog skills loaded git=${safeSegment(repoName, "repo")} count=${loaded.length}`);
    return this.admitRoot(root, loaded);
  }

  async loadUrl(input: unknown, nameInput?: unknown): Promise<SkillSummary[]> {
    const url = validateHttpUrl(typeof input === "string" ? input : "");
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), URL_TIMEOUT_MS);
    let response: Response;
    try {
      response = await this.fetchImpl(url, { signal: controller.signal, redirect: "follow" });
    } catch (error) {
      throw new SkillSourceError(
        "skill_url_fetch_failed",
        `failed to fetch skill URL: ${error instanceof Error ? error.message : String(error)}`,
        502,
      );
    } finally {
      clearTimeout(timer);
    }
    if (!response.ok) {
      throw new SkillSourceError("skill_url_fetch_failed", `skill URL returned HTTP ${response.status}`, 502);
    }
    const lengthHeader = response.headers.get("content-length");
    if (lengthHeader !== null && Number(lengthHeader) > DEFAULT_URL_LIMIT_BYTES) {
      throw new SkillSourceError("skill_url_too_large", `skill document exceeds ${DEFAULT_URL_LIMIT_BYTES} bytes`, 413);
    }
    const body = await response.text();
    if (Buffer.byteLength(body, "utf8") > DEFAULT_URL_LIMIT_BYTES) {
      throw new SkillSourceError("skill_url_too_large", `skill document exceeds ${DEFAULT_URL_LIMIT_BYTES} bytes`, 413);
    }
    if (!/^\uFEFF?---\r?\n/u.test(body)) {
      throw new SkillSourceError(
        "invalid_skill_document",
        "URL must return a raw SKILL.md document with YAML frontmatter (use git repository load for repos)",
        400,
      );
    }
    const pathName = basename(url.pathname).replace(/\.md$/iu, "");
    const requestedName = typeof nameInput === "string" && nameInput.trim().length > 0 ? nameInput.trim() : pathName;
    const slug = `url-${safeSegment(requestedName, "skill")}-${shortHash(url.toString())}`;
    const directory = join(this.cacheDir, slug);
    await rm(directory, { recursive: true, force: true });
    await mkdir(directory, { recursive: true });
    await writeFile(join(directory, "SKILL.md"), body, { encoding: "utf8", mode: 0o600 });
    const root: SkillRoot = { source: "external", path: directory };
    const loaded = await loadSkillRoots(this.transport, [root]);
    this.logger?.info?.(`agentprolog skills loaded url=${slug} count=${loaded.length}`);
    return this.admitRoot(root, loaded);
  }

  async reset(): Promise<SkillSummary[]> {
    const reply = (await this.transport.request({
      version: 1,
      request_id: `skill-reset-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`,
      session_id: "bridge",
      operation: "skill.reset",
      payload: {},
    })) as { payload?: { skills?: SkillSummary[] } };
    this.roots.splice(0, this.roots.length);
    this.skills = reply.payload?.skills ?? [];
    return this.listSkills();
  }
}

