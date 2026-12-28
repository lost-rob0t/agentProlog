import { mkdtemp, readFile, rm } from "node:fs/promises";
import os from "node:os";
import path from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import {
  MediaRegistry,
  createMediaTools,
  startHostToolBridge,
  toSidecarSchema,
  type MediaConfig,
} from "../src/media/index.js";

const tempDirs: string[] = [];

async function tempDir(): Promise<string> {
  const dir = await mkdtemp(path.join(os.tmpdir(), "agentprolog-media-test-"));
  tempDirs.push(dir);
  return dir;
}

afterEach(async () => {
  for (const dir of tempDirs.splice(0)) {
    await rm(dir, { recursive: true, force: true });
  }
});

function jsonResponse(value: unknown, status = 200): Response {
  return new Response(JSON.stringify(value), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function bytesResponse(bytes: Uint8Array, contentType: string, status = 200): Response {
  return new Response(bytes, { status, headers: { "content-type": contentType } });
}

function pngBytes(): Uint8Array {
  return new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 1, 2, 3, 4]);
}

const discoveryPayloads = {
  images: {
    object: "list",
    data: [
      {
        id: "kling-image-v4",
        name: "Kling Image V4",
        description: "Text to image model",
        architecture: { input_modalities: ["text"], output_modalities: ["image"] },
        capabilities: { image_generation: true, image_to_image: false },
        tags: ["text-to-image"],
      },
      {
        id: "bria/upscale-exact",
        name: "Bria Upscale",
        description: "Image upscaler",
        architecture: { input_modalities: ["image"], output_modalities: ["image"] },
        capabilities: { image_generation: true, image_to_image: true },
      },
    ],
  },
  videos: {
    object: "list",
    data: [
      {
        id: "vidu/q3-turbo",
        name: "Vidu Q3 Turbo",
        description: "Image to video",
        capabilities: { video_generation: true, text_to_video: false, image_to_video: true },
        supported_tasks: ["generate"],
      },
      {
        id: "runway/text-video",
        name: "Text Video",
        description: "Text to video",
        capabilities: { video_generation: true, text_to_video: true, image_to_video: false },
        supported_tasks: ["generate"],
      },
    ],
  },
  audio: {
    object: "list",
    data: [
      {
        id: "voxtral-mini-tts-3-0",
        name: "Voxtral TTS 3",
        description: "Text to speech",
        capabilities: { text_to_speech: true },
      },
    ],
  },
};

function discoveryFetch(requests: Array<{ url: string; init?: RequestInit }> = []): typeof fetch {
  return (async (input: string | URL | Request, init?: RequestInit) => {
    const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
    requests.push({ url, ...(init === undefined ? {} : { init }) });
    if (url.endsWith("/api/v1/images/models")) return jsonResponse(discoveryPayloads.images);
    if (url.endsWith("/api/v1/video-models")) return jsonResponse(discoveryPayloads.videos);
    if (url.includes("/api/v1/audio-models")) return jsonResponse(discoveryPayloads.audio);
    throw new Error(`unexpected fetch ${url}`);
  }) as typeof fetch;
}

function nanoConfig(): MediaConfig {
  return {
    providers: {
      nanogpt: {
        type: "nanogpt",
        baseURL: "https://api.nano-gpt.test",
        apiKey: "test-key",
      },
    },
    outputDir: "generated/media",
  };
}

describe("media provider discovery", () => {
  it("auto-discovers image, video and audio models for a configured provider", async () => {
    const requests: Array<{ url: string }> = [];
    const registry = MediaRegistry.fromConfig(nanoConfig(), {
      fetch: discoveryFetch(requests),
      env: {},
    });
    const models = await registry.discover();
    expect(models.map(model => `${model.kind}:${model.id}`)).toEqual([
      "image:kling-image-v4",
      "image:bria/upscale-exact",
      "video:vidu/q3-turbo",
      "video:runway/text-video",
      "audio:voxtral-mini-tts-3-0",
    ]);
    expect(requests.map(request => request.url).sort()).toEqual([
      "https://api.nano-gpt.test/api/v1/audio-models?type=all",
      "https://api.nano-gpt.test/api/v1/images/models",
      "https://api.nano-gpt.test/api/v1/video-models",
    ]);
    expect(registry.listModels({ kind: "video", query: "q3" }).map(model => model.id)).toEqual(["vidu/q3-turbo"]);
    expect(registry.providerSummary()).toEqual([
      { id: "nanogpt", displayName: "NanoGPT", kinds: ["image", "video", "audio"], models: 5 },
    ]);
  });

  it("falls back to the legacy image listing when the normalized one fails", async () => {
    const registry = MediaRegistry.fromConfig(nanoConfig(), {
      fetch: (async (input: string | URL | Request) => {
        const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
        if (url.endsWith("/api/v1/images/models")) return jsonResponse({ error: "missing" }, 404);
        if (url.endsWith("/api/v1/image-models")) return jsonResponse(discoveryPayloads.images);
        if (url.endsWith("/api/v1/video-models")) return jsonResponse({ object: "list", data: [] });
        if (url.includes("/api/v1/audio-models")) return jsonResponse({ object: "list", data: [] });
        throw new Error(`unexpected ${url}`);
      }) as typeof fetch,
      env: {},
    });
    const models = await registry.discover();
    expect(models.filter(model => model.kind === "image").map(model => model.id)).toEqual([
      "kling-image-v4",
      "bria/upscale-exact",
    ]);
  });

  it("rejects unknown provider types and keeps manual models", async () => {
    expect(() => MediaRegistry.fromConfig({
      providers: { mystery: { type: "does-not-exist" } },
    })).toThrow(/unknown type/);

    const registry = MediaRegistry.fromConfig({
      providers: {
        nanogpt: {
          type: "nanogpt",
          enabled: true,
          discover: false,
          models: [{ id: "manual-image", kind: "image", name: "Manual Image" }],
        },
      },
    }, { fetch: discoveryFetch(), env: {} });
    const models = await registry.discover();
    expect(models.some(model => model.id === "manual-image" && model.kind === "image")).toBe(true);
  });
});

describe("media generation", () => {
  it("generates an image via the normalized endpoint and writes b64 output into the workspace", async () => {
    const cwd = await tempDir();
    const requests: Array<{ url: string; init?: RequestInit }> = [];
    const fetchMock = (async (input: string | URL | Request, init?: RequestInit) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      requests.push({ url, ...(init === undefined ? {} : { init }) });
      if (url.endsWith("/api/v1/images/models")) return jsonResponse(discoveryPayloads.images);
      if (url.endsWith("/api/v1/video-models")) return jsonResponse({ object: "list", data: [] });
      if (url.includes("/api/v1/audio-models")) return jsonResponse({ object: "list", data: [] });
      if (url.endsWith("/api/v1/images")) {
        return jsonResponse({
          created: 123,
          data: [{ b64_json: Buffer.from(pngBytes()).toString("base64") }],
          cost: 0.063,
        });
      }
      throw new Error(`unexpected ${url}`);
    }) as typeof fetch;
    const registry = MediaRegistry.fromConfig(nanoConfig(), { fetch: fetchMock, env: {} });
    const result = await registry.generateImage({
      prompt: "a cat",
      resolution: "1k",
      aspectRatio: "16:9",
      n: 1,
    }, { cwd });
    expect(result.provider).toBe("nanogpt");
    expect(result.model).toBe("kling-image-v4");
    expect(result.kind).toBe("image");
    expect(result.cost).toBe(0.063);
    expect(result.files).toHaveLength(1);
    const file = result.files[0]!;
    expect(file.path.startsWith("generated/media/image-kling-image-v4-")).toBe(true);
    expect(file.path.endsWith(".png")).toBe(true);
    expect(await readFile(file.absolutePath)).toEqual(Buffer.from(pngBytes()));
    const post = requests.find(request => request.url.endsWith("/api/v1/images"))!;
    expect(post.init?.method).toBe("POST");
    expect(JSON.parse(String(post.init?.body))).toMatchObject({
      model: "kling-image-v4",
      prompt: "a cat",
      n: 1,
      resolution: "1k",
      aspect_ratio: "16:9",
    });
    const headers = post.init?.headers as Record<string, string>;
    expect(headers.Authorization).toBe("Bearer test-key");
  });

  it("downloads a URL image into the output directory", async () => {
    const cwd = await tempDir();
    const fetchMock = (async (input: string | URL | Request, init?: RequestInit) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      if (url.endsWith("/api/v1/images/models")) return jsonResponse(discoveryPayloads.images);
      if (url.endsWith("/api/v1/video-models")) return jsonResponse({ object: "list", data: [] });
      if (url.includes("/api/v1/audio-models")) return jsonResponse({ object: "list", data: [] });
      if (url.endsWith("/api/v1/images")) return jsonResponse({ data: [{ url: "https://cdn.test/cat.png" }] });
      if (url === "https://cdn.test/cat.png") return bytesResponse(pngBytes(), "image/png");
      throw new Error(`unexpected ${url} ${String(init?.method)}`);
    }) as typeof fetch;
    const registry = MediaRegistry.fromConfig(nanoConfig(), { fetch: fetchMock, env: {} });
    const result = await registry.generateImage({ prompt: "a cat" }, { cwd });
    expect(result.files[0]?.url).toBe("https://cdn.test/cat.png");
    expect(await readFile(result.files[0]!.absolutePath)).toEqual(Buffer.from(pngBytes()));
  });

  it("submits a video job, polls status and downloads the completed file", async () => {
    const cwd = await tempDir();
    const requests: Array<{ url: string; init?: RequestInit }> = [];
    let polls = 0;
    const fetchMock = (async (input: string | URL | Request, init?: RequestInit) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      requests.push({ url, ...(init === undefined ? {} : { init }) });
      if (url.endsWith("/api/v1/images/models")) return jsonResponse({ object: "list", data: [] });
      if (url.endsWith("/api/v1/video-models")) return jsonResponse(discoveryPayloads.videos);
      if (url.includes("/api/v1/audio-models")) return jsonResponse({ object: "list", data: [] });
      if (url.endsWith("/api/generate-video")) {
        return jsonResponse({ runId: "vid_123", status: "pending", model: "vidu/q3-turbo", cost: 0.3 });
      }
      if (url.startsWith("https://api.nano-gpt.test/api/video/status?requestId=vid_123")) {
        polls += 1;
        if (polls === 1) return jsonResponse({ data: { status: "IN_PROGRESS" } });
        return jsonResponse({ data: { status: "COMPLETED", output: { video: { url: "https://cdn.test/out.mp4" } } } });
      }
      if (url === "https://cdn.test/out.mp4") return bytesResponse(new Uint8Array([0, 1, 2, 3]), "video/mp4");
      throw new Error(`unexpected ${url}`);
    }) as typeof fetch;
    const registry = MediaRegistry.fromConfig({
      ...nanoConfig(),
      pollIntervalMs: 1,
      videoTimeoutMs: 5_000,
    }, { fetch: fetchMock, env: {} });
    const result = await registry.generateVideo({
      prompt: "waves",
      imageUrl: "https://cdn.test/start.png",
      resolution: "720p",
    }, { cwd });
    expect(result.kind).toBe("video");
    expect(result.model).toBe("vidu/q3-turbo");
    expect(result.cost).toBe(0.3);
    expect(result.files[0]?.path.endsWith(".mp4")).toBe(true);
    expect(polls).toBe(2);
    const submit = requests.find(request => request.url.endsWith("/api/generate-video"))!;
    expect(JSON.parse(String(submit.init?.body))).toMatchObject({
      model: "vidu/q3-turbo",
      prompt: "waves",
      imageUrl: "https://cdn.test/start.png",
      resolution: "720p",
    });
  });

  it("generates audio bytes and saves them with the right extension", async () => {
    const cwd = await tempDir();
    const fetchMock = (async (input: string | URL | Request) => {
      const url = typeof input === "string" ? input : input instanceof URL ? input.toString() : input.url;
      if (url.endsWith("/api/v1/images/models")) return jsonResponse({ object: "list", data: [] });
      if (url.endsWith("/api/v1/video-models")) return jsonResponse({ object: "list", data: [] });
      if (url.includes("/api/v1/audio-models")) return jsonResponse(discoveryPayloads.audio);
      if (url.endsWith("/api/v1/audio/speech")) return bytesResponse(new Uint8Array([0xff, 0xfb, 1, 2]), "audio/mpeg");
      throw new Error(`unexpected ${url}`);
    }) as typeof fetch;
    const registry = MediaRegistry.fromConfig(nanoConfig(), { fetch: fetchMock, env: {} });
    const result = await registry.generateAudio({ input: "hello", voice: "Kore" }, { cwd });
    expect(result.kind).toBe("audio");
    expect(result.model).toBe("voxtral-mini-tts-3-0");
    expect(result.files[0]?.path.endsWith(".mp3")).toBe(true);
  });

  it("fails closed on missing credentials and output-directory escapes", async () => {
    const cwd = await tempDir();
    const registry = MediaRegistry.fromConfig({
      providers: { nanogpt: { type: "nanogpt", baseURL: "https://api.nano-gpt.test" } },
      outputDir: "generated/media",
    }, { fetch: discoveryFetch(), env: {} });
    await registry.discover();
    await expect(registry.generateImage({ prompt: "x" }, { cwd })).rejects.toMatchObject({
      code: "missing_credential",
    });
    await expect(registry.generateImage({ prompt: "x" }, { cwd })).rejects.toThrow(/NANOGPT_API_KEY/);

    const escaped = MediaRegistry.fromConfig({
      providers: { nanogpt: { type: "nanogpt", apiKey: "k" } },
      outputDir: "../escape",
    }, { fetch: discoveryFetch(), env: {} });
    await expect(escaped.generateImage({ prompt: "x" }, { cwd })).rejects.toMatchObject({
      code: "invalid_output_dir",
    });
  });
});

describe("media tools", () => {
  it("exposes a stable tool surface that lists discovered models", async () => {
    const registry = MediaRegistry.fromConfig(nanoConfig(), { fetch: discoveryFetch(), env: {} });
    await registry.discover();
    const tools = createMediaTools(registry);
    expect(tools.map(tool => tool.spec.name)).toEqual([
      "media_list_models",
      "generate_image",
      "generate_video",
      "generate_audio",
    ]);
    expect(tools.map(tool => tool.spec.effect)).toEqual([
      "read",
      "network_write",
      "network_write",
      "network_write",
    ]);
    const listTool = tools.find(tool => tool.spec.name === "media_list_models")!;
    const listed = await listTool.execute({ kind: "video" });
    expect(listed.total).toBe(2);
    expect((listed.models as Array<{ id: string }>).map(model => model.id)).toEqual([
      "vidu/q3-turbo",
      "runway/text-video",
    ]);
    await expect(listTool.execute({ kind: "bogus" })).rejects.toMatchObject({ code: "invalid_arguments" });
    await expect(listTool.execute({ surprise: true })).rejects.toThrow(/unknown argument/);

    const imageTool = tools.find(tool => tool.spec.name === "generate_image")!;
    await expect(imageTool.execute({})).rejects.toThrow(/prompt/);
    const sidecarSchema = toSidecarSchema(tools[0]!.spec.parameters) as Record<string, unknown>;
    expect(sidecarSchema.additional_properties).toBe(false);
  });
});

describe("host tool bridge", () => {
  it("authenticates calls, resolves session cwd and returns structured errors", async () => {
    const cwd = await tempDir();
    const bridge = await startHostToolBridge({
      handlers: new Map([
        ["echo", async (args, context) => ({ args, cwd: context.cwd ?? null, session: context.sessionId ?? null })],
        ["boom", async () => {
          throw new Error("kaboom");
        }],
      ]),
      resolveCwd: sessionId => (sessionId === "s1" ? cwd : undefined),
    });
    try {
      const ok = await fetch(bridge.url, {
        method: "POST",
        headers: { "Content-Type": "application/json", Authorization: `Bearer ${bridge.token}` },
        body: JSON.stringify({ name: "echo", args: { x: 1 }, session_id: "s1" }),
      });
      expect(ok.status).toBe(200);
      expect(await ok.json()).toEqual({
        ok: true,
        value: { args: { x: 1 }, cwd, session: "s1" },
      });

      const unauthorized = await fetch(bridge.url, {
        method: "POST",
        headers: { "Content-Type": "application/json", Authorization: "Bearer wrong" },
        body: JSON.stringify({ name: "echo", args: {} }),
      });
      expect(unauthorized.status).toBe(401);

      const failed = await fetch(bridge.url, {
        method: "POST",
        headers: { "Content-Type": "application/json", Authorization: `Bearer ${bridge.token}` },
        body: JSON.stringify({ name: "boom", args: {} }),
      });
      expect(await failed.json()).toMatchObject({ ok: false, error: { code: "tool_failed", message: "kaboom" } });
    } finally {
      await bridge.close();
    }
  });
});
