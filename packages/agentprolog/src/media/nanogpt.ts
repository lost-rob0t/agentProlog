import path from "node:path";

import { errorMessage, fetchBytes, fetchJson, joinUrl, sleep } from "./http.js";
import {
  decodeBase64Payload,
  extensionForUrl,
  extensionForMime,
  writeMediaBytes,
  type OutputLocation,
} from "./output.js";
import {
  MediaError,
  asString,
  isRecord,
  type GenerateAudioInput,
  type GenerateImageInput,
  type GenerateVideoInput,
  type MediaGenerationContext,
  type MediaKind,
  type MediaModel,
  type MediaProvider,
  type MediaProviderConfig,
  type MediaRequestContext,
  type MediaResult,
  type MediaRuntimeOptions,
} from "./types.js";

const DEFAULT_BASE_URL = "https://api.nano-gpt.com";
const DEFAULT_API_KEY_ENV = "NANOGPT_API_KEY";

interface NanoGptOptions {
  readonly baseURL: string;
  readonly apiKeyEnv: string;
  readonly apiKey?: string;
  readonly displayName: string;
  readonly imageEndpoint: string;
  readonly legacyImages: boolean;
  readonly videoEndpoint: string;
  readonly videoStatusEndpoint: string;
  readonly audioEndpoint: string;
  readonly imageModelsPath: string;
  readonly videoModelsPath: string;
  readonly audioModelsPath: string;
  readonly runtime: MediaRuntimeOptions;
}

function normalizeBaseURL(raw: string): string {
  let base = raw.replace(/\/+$/u, "");
  if (base.endsWith("/api/v1")) base = base.slice(0, -"/api/v1".length);
  else if (base.endsWith("/api")) base = base.slice(0, -"/api".length);
  return base.length > 0 ? base : DEFAULT_BASE_URL;
}

function stringArray(value: unknown): string[] | undefined {
  if (!Array.isArray(value)) return undefined;
  const items = value.filter((item): item is string => typeof item === "string");
  return items.length > 0 ? items : undefined;
}

function booleanMap(value: unknown): Record<string, boolean> | undefined {
  if (!isRecord(value)) return undefined;
  const entries = Object.entries(value).filter((entry): entry is [string, boolean] => typeof entry[1] === "boolean");
  return entries.length > 0 ? Object.fromEntries(entries) : undefined;
}

function configString(config: MediaProviderConfig, key: string, fallback: string): string {
  const value = config[key];
  return typeof value === "string" && value.length > 0 ? value : fallback;
}

function configBoolean(config: MediaProviderConfig, key: string, fallback: boolean): boolean {
  const value = config[key];
  return typeof value === "boolean" ? value : fallback;
}

function resolveApiKey(options: NanoGptOptions, context: MediaRequestContext): string | undefined {
  const direct = options.apiKey;
  if (direct !== undefined && direct.trim().length > 0) return direct.trim();
  const env = context.env ?? options.runtime.env ?? process.env;
  const candidate = env[options.apiKeyEnv];
  return typeof candidate === "string" && candidate.trim().length > 0 ? candidate.trim() : undefined;
}

function authHeaders(key: string | undefined): Record<string, string> {
  return key === undefined ? {} : { Authorization: `Bearer ${key}` };
}

function timeoutMs(context: MediaRequestContext, options: NanoGptOptions): number {
  return options.runtime.requestTimeoutMs ?? 60_000;
}

function normalizeModel(
  providerId: string,
  kind: MediaKind,
  raw: unknown,
): MediaModel | undefined {
  if (!isRecord(raw)) return undefined;
  const id = asString(raw.id) ?? asString(raw.model);
  if (id === undefined) return undefined;
  const name = asString(raw.name) ?? id;
  const description = asString(raw.description);
  const architecture = isRecord(raw.architecture) ? raw.architecture : undefined;
  const inputModalities = stringArray(architecture?.input_modalities) ?? stringArray(raw.input_modalities);
  const outputModalities = stringArray(architecture?.output_modalities) ?? stringArray(raw.output_modalities);
  const capabilities = booleanMap(raw.capabilities);
  const tags = stringArray(raw.tags);
  const supportedTasks = stringArray(raw.supported_tasks);
  const supportedParameters = isRecord(raw.supported_parameters)
    ? raw.supported_parameters
    : isRecord(raw.supportedParameters)
      ? raw.supportedParameters
      : undefined;
  return {
    provider: providerId,
    kind,
    id,
    name,
    ...(description === undefined ? {} : { description }),
    ...(inputModalities === undefined ? {} : { inputModalities }),
    ...(outputModalities === undefined ? {} : { outputModalities }),
    ...(capabilities === undefined ? {} : { capabilities }),
    ...(tags === undefined ? {} : { tags }),
    ...(supportedTasks === undefined ? {} : { supportedTasks }),
    ...(supportedParameters === undefined ? {} : { supportedParameters }),
    ...(raw.pricing === undefined ? {} : { pricing: raw.pricing }),
  };
}

function entriesOf(payload: unknown): readonly unknown[] {
  if (Array.isArray(payload)) return payload;
  if (isRecord(payload)) {
    if (Array.isArray(payload.data)) return payload.data;
    if (Array.isArray(payload.models)) return payload.models;
  }
  return [];
}

async function fetchModels(
  url: string,
  providerId: string,
  kind: MediaKind,
  context: MediaRequestContext,
  options: NanoGptOptions,
): Promise<readonly MediaModel[]> {
  const key = resolveApiKey(options, context);
  const payload = await fetchJson<unknown>(url, {
    headers: { Accept: "application/json", ...authHeaders(key) },
    signal: context.signal,
    timeoutMs: timeoutMs(context, options),
    fetch: context.fetch ?? options.runtime.fetch,
  });
  const models = entriesOf(payload)
    .map(entry => normalizeModel(providerId, kind, entry))
    .filter((model): model is MediaModel => model !== undefined);
  if (models.length === 0) {
    throw new MediaError("empty_catalog", `model listing ${url} returned no ${kind} models`);
  }
  return models;
}

function mergeParams(
  base: Record<string, unknown>,
  params: Readonly<Record<string, unknown>> | undefined,
  reserved: readonly string[],
): Record<string, unknown> {
  if (params === undefined) return base;
  const merged: Record<string, unknown> = { ...base };
  for (const [key, value] of Object.entries(params)) {
    if (value === undefined) continue;
    if (reserved.includes(key)) continue;
    if (base[key] !== undefined) continue;
    merged[key] = value;
  }
  return merged;
}

function requireKey(options: NanoGptOptions, context: MediaRequestContext): string {
  const key = resolveApiKey(options, context);
  if (key === undefined) {
    throw new MediaError(
      "missing_credential",
      `NanoGPT credential is not set; configure apiKeyEnv (${options.apiKeyEnv}) or provide an API key`,
    );
  }
  return key;
}

function generationContext(context: MediaGenerationContext, options: NanoGptOptions) {
  return {
    fetch: context.fetch ?? options.runtime.fetch,
    signal: context.signal,
    timeoutMs: context.requestTimeoutMs,
  };
}

function locationFor(context: MediaGenerationContext): OutputLocation {
  return { baseDir: path.resolve(context.cwd ?? process.cwd()), outputDir: context.outputDir };
}

async function saveImageData(
  data: Record<string, unknown>,
  model: MediaModel,
  context: MediaGenerationContext,
  options: NanoGptOptions,
): Promise<MediaResult> {
  const location = locationFor(context);
  const entries = Array.isArray(data.data) ? data.data : [];
  const files = [];
  for (const entry of entries) {
    if (!isRecord(entry)) continue;
    const url = asString(entry.url);
    const base64 = asString(entry.b64_json) ?? asString(entry.b64) ?? asString(entry.image);
    let bytes: Buffer;
    let mimeType: string;
    if (base64 !== undefined) {
      bytes = decodeBase64Payload(base64);
      mimeType = "image/png";
    } else if (url !== undefined) {
      const fetched = await fetchBytes(url, {
        ...generationContext(context, options),
        maxBytes: context.maxDownloadBytes,
      });
      bytes = fetched.bytes;
      mimeType = fetched.contentType;
    } else {
      continue;
    }
    const extension = extensionForUrl(url, extensionForMime(mimeType, "png"));
    files.push(await writeMediaBytes(location, "image", model.id, bytes, mimeType, {
      extension,
      ...(url === undefined ? {} : { url }),
    }));
  }
  if (files.length === 0) {
    throw new MediaError("empty_image_response", "NanoGPT returned no image data");
  }
  const cost = typeof data.cost === "number" ? data.cost : undefined;
  return {
    provider: model.provider,
    model: model.id,
    kind: "image",
    files,
    ...(cost === undefined ? {} : { cost }),
    metadata: {
      ...(typeof data.created === "number" ? { created: data.created } : {}),
      ...(typeof data.paymentSource === "string" ? { paymentSource: data.paymentSource } : {}),
      ...(typeof data.remainingBalance === "number" ? { remainingBalance: data.remainingBalance } : {}),
    },
  };
}

function findVideoUrl(payload: unknown): string | undefined {
  if (!isRecord(payload)) return undefined;
  const data = isRecord(payload.data) ? payload.data : payload;
  const output = isRecord(data.output) ? data.output : undefined;
  const video = output !== undefined && isRecord(output.video) ? output.video : undefined;
  const dataVideo = isRecord(data.video) ? data.video : undefined;
  const candidates: unknown[] = [
    video?.url,
    output?.video_url,
    output?.videoUrl,
    output?.url,
    dataVideo?.url,
    data.video_url,
    data.videoUrl,
    data.url,
    payload.video_url,
    payload.videoUrl,
  ];
  for (const candidate of candidates) {
    if (typeof candidate === "string" && /^https?:\/\//iu.test(candidate)) return candidate;
  }
  if (Array.isArray(output?.videos)) {
    for (const item of output.videos) {
      if (isRecord(item) && typeof item.url === "string" && /^https?:\/\//iu.test(item.url)) return item.url;
    }
  }
  return undefined;
}

function jobStatus(payload: unknown): string | undefined {
  if (!isRecord(payload)) return undefined;
  const data = isRecord(payload.data) ? payload.data : payload;
  const status = asString(data.status) ?? asString(payload.status);
  return status?.toLowerCase();
}

function jobError(payload: unknown): string {
  if (!isRecord(payload)) return "video job failed";
  const data = isRecord(payload.data) ? payload.data : payload;
  const error = data.error ?? payload.error;
  if (typeof error === "string") return error;
  if (isRecord(error)) {
    return asString(error.message) ?? asString(error.detail) ?? JSON.stringify(error);
  }
  return asString(data.message) ?? asString(payload.message) ?? "video job failed";
}

export function createNanoGptProvider(
  id: string,
  config: MediaProviderConfig,
  runtime: MediaRuntimeOptions,
): MediaProvider {
  const options: NanoGptOptions = {
    baseURL: normalizeBaseURL(config.baseURL ?? DEFAULT_BASE_URL),
    apiKeyEnv: config.apiKeyEnv ?? DEFAULT_API_KEY_ENV,
    ...(config.apiKey === undefined ? {} : { apiKey: config.apiKey }),
    displayName: config.displayName ?? "NanoGPT",
    imageEndpoint: configString(config, "imageEndpoint", "/api/v1/images"),
    legacyImages: configBoolean(config, "legacyImages", false),
    videoEndpoint: configString(config, "videoEndpoint", "/api/generate-video"),
    videoStatusEndpoint: configString(config, "videoStatusEndpoint", "/api/video/status"),
    audioEndpoint: configString(config, "audioEndpoint", "/api/v1/audio/speech"),
    imageModelsPath: configString(config, "imageModelsPath", "/api/v1/images/models"),
    videoModelsPath: configString(config, "videoModelsPath", "/api/v1/video-models"),
    audioModelsPath: configString(config, "audioModelsPath", "/api/v1/audio-models?type=all"),
    runtime,
  };

  return {
    id,
    displayName: options.displayName,
    kinds: ["image", "video", "audio"],

    async discoverModels(context: MediaRequestContext): Promise<readonly MediaModel[]> {
      const requests: Array<{ readonly kind: MediaKind; readonly url: string; readonly fallback?: string }> = [
        {
          kind: "image",
          url: joinUrl(options.baseURL, options.imageModelsPath),
          fallback: joinUrl(options.baseURL, "/api/v1/image-models"),
        },
        { kind: "video", url: joinUrl(options.baseURL, options.videoModelsPath) },
        { kind: "audio", url: joinUrl(options.baseURL, options.audioModelsPath) },
      ];
      const results = await Promise.allSettled(requests.map(async request => {
        try {
          return await fetchModels(request.url, id, request.kind, context, options);
        } catch (error) {
          if (request.fallback === undefined) throw error;
          return await fetchModels(request.fallback, id, request.kind, context, options);
        }
      }));
      const models: MediaModel[] = [];
      const failures: string[] = [];
      results.forEach((result, index) => {
        if (result.status === "fulfilled") {
          models.push(...result.value);
        } else {
          const request = requests[index]!;
          const message = errorMessage(result.reason);
          failures.push(`${request.kind}: ${message}`);
          context.logger?.warn?.(`media provider ${id}: failed to discover ${request.kind} models: ${message}`);
        }
      });
      if (models.length === 0) {
        throw new MediaError("discovery_failed", `NanoGPT model discovery failed: ${failures.join("; ")}`);
      }
      return models;
    },

    async generateImage(
      input: GenerateImageInput,
      model: MediaModel,
      context: MediaGenerationContext,
    ): Promise<MediaResult> {
      const key = requireKey(options, context);
      const legacy = options.legacyImages || options.imageEndpoint.endsWith("/images/generations");
      const reserved = legacy
        ? ["model", "prompt", "n", "size", "response_format", "imageDataUrl", "imageDataUrls"]
        : ["model", "prompt", "n", "resolution", "aspect_ratio", "quality", "output_format", "seed", "input_references"];
      let body: Record<string, unknown> = mergeParams({}, input.params, reserved);
      if (legacy) {
        body = {
          ...body,
          model: model.id,
          prompt: input.prompt,
          ...(input.n === undefined ? {} : { n: input.n }),
          ...((input.size ?? input.resolution) === undefined ? {} : { size: input.size ?? input.resolution }),
          response_format: "url",
        };
        const firstRef = input.inputReferences?.find((ref): ref is string => typeof ref === "string");
        if (firstRef !== undefined) body.imageDataUrl = firstRef;
      } else {
        body = {
          ...body,
          model: model.id,
          prompt: input.prompt,
          ...(input.n === undefined ? {} : { n: input.n }),
          ...((input.resolution ?? input.size) === undefined ? {} : { resolution: input.resolution ?? input.size }),
          ...(input.aspectRatio === undefined ? {} : { aspect_ratio: input.aspectRatio }),
          ...(input.quality === undefined ? {} : { quality: input.quality }),
          ...(input.outputFormat === undefined ? {} : { output_format: input.outputFormat }),
          ...(input.seed === undefined ? {} : { seed: input.seed }),
          ...(input.inputReferences === undefined ? {} : { input_references: input.inputReferences }),
        };
      }
      const url = joinUrl(options.baseURL, options.imageEndpoint);
      const response = await fetchJson<unknown>(url, {
        method: "POST",
        headers: {
          Accept: "application/json",
          "Content-Type": "application/json",
          ...authHeaders(key),
        },
        body: JSON.stringify(body),
        ...generationContext(context, options),
      });
      if (!isRecord(response)) {
        throw new MediaError("invalid_image_response", "NanoGPT image response was not a JSON object");
      }
      return saveImageData(response, model, context, options);
    },

    async generateVideo(
      input: GenerateVideoInput,
      model: MediaModel,
      context: MediaGenerationContext,
    ): Promise<MediaResult> {
      const key = requireKey(options, context);
      const reserved = [
        "model", "prompt", "task", "negative_prompt", "duration", "aspect_ratio", "resolution", "seed",
        "imageUrl", "image_url", "image", "imageDataUrl", "videoUrl", "video_url", "video", "videoDataUrl",
      ];
      let body: Record<string, unknown> = mergeParams({}, input.params, reserved);
      body = {
        ...body,
        model: model.id,
        ...(input.prompt === undefined ? {} : { prompt: input.prompt }),
        ...(input.task === undefined ? {} : { task: input.task }),
        ...(input.negativePrompt === undefined ? {} : { negative_prompt: input.negativePrompt }),
        ...(input.duration === undefined ? {} : { duration: input.duration }),
        ...(input.aspectRatio === undefined ? {} : { aspect_ratio: input.aspectRatio }),
        ...(input.resolution === undefined ? {} : { resolution: input.resolution }),
        ...(input.seed === undefined ? {} : { seed: input.seed }),
        ...(input.imageUrl === undefined ? {} : { imageUrl: input.imageUrl }),
        ...(input.imageDataUrl === undefined ? {} : { imageDataUrl: input.imageDataUrl }),
        ...(input.videoUrl === undefined ? {} : { videoUrl: input.videoUrl }),
        ...(input.videoDataUrl === undefined ? {} : { videoDataUrl: input.videoDataUrl }),
      };
      const submitUrl = joinUrl(options.baseURL, options.videoEndpoint);
      const submitted = await fetchJson<unknown>(submitUrl, {
        method: "POST",
        headers: {
          Accept: "application/json",
          "Content-Type": "application/json",
          ...authHeaders(key),
        },
        body: JSON.stringify(body),
        ...generationContext(context, options),
      });
      if (!isRecord(submitted)) {
        throw new MediaError("invalid_video_response", "NanoGPT video response was not a JSON object");
      }
      const runId = asString(submitted.runId) ?? asString(submitted.id);
      const submittedStatus = jobStatus(submitted);
      const submittedCost = typeof submitted.cost === "number" ? submitted.cost : undefined;
      const metadata: Record<string, unknown> = {
        ...(runId === undefined ? {} : { runId }),
        ...(submittedCost === undefined ? {} : { cost: submittedCost }),
        ...(typeof submitted.seed === "number" ? { seed: submitted.seed } : {}),
      };
      const immediateUrl = findVideoUrl(submitted);
      if (immediateUrl !== undefined && (submittedStatus === undefined || ["completed", "success", "succeeded"].includes(submittedStatus))) {
        return downloadVideo(immediateUrl, model, context, options, metadata);
      }
      if (runId === undefined) {
        throw new MediaError("missing_video_run_id", "NanoGPT accepted the video job without a runId");
      }
      const deadline = Date.now() + context.videoTimeoutMs;
      let useLegacyStatus = false;
      let lastStatus: string | undefined = submittedStatus;
      for (;;) {
        if (context.signal?.aborted) {
          throw new MediaError("aborted", "video generation aborted");
        }
        if (Date.now() > deadline) {
          throw new MediaError(
            "video_timeout",
            `video job ${runId} did not finish within ${context.videoTimeoutMs}ms (last status: ${lastStatus ?? "unknown"})`,
            { runId, model: model.id, status: lastStatus },
          );
        }
        await sleep(Math.min(context.pollIntervalMs, Math.max(1, deadline - Date.now())), context.signal);
        const statusUrl = useLegacyStatus
          ? joinUrl(options.baseURL, `/api/generate-video/status?runId=${encodeURIComponent(runId)}&modelSlug=${encodeURIComponent(model.id)}`)
          : joinUrl(options.baseURL, `${options.videoStatusEndpoint}?requestId=${encodeURIComponent(runId)}`);
        let statusPayload: unknown;
        try {
          statusPayload = await fetchJson<unknown>(statusUrl, {
            headers: { Accept: "application/json", ...authHeaders(key) },
            signal: context.signal,
            timeoutMs: context.requestTimeoutMs,
            fetch: context.fetch ?? options.runtime.fetch,
          });
        } catch (error) {
          if (!useLegacyStatus && error instanceof MediaError && error.code === "http_error" && error.details?.status === 404) {
            useLegacyStatus = true;
            continue;
          }
          throw error;
        }
        lastStatus = jobStatus(statusPayload) ?? lastStatus;
        if (lastStatus !== undefined && ["completed", "success", "succeeded"].includes(lastStatus)) {
          const videoUrl = findVideoUrl(statusPayload);
          if (videoUrl === undefined) {
            throw new MediaError("missing_video_url", `video job ${runId} completed without a video URL`, { runId, model: model.id });
          }
          return downloadVideo(videoUrl, model, context, options, { ...metadata, status: lastStatus });
        }
        if (lastStatus !== undefined && ["failed", "error", "cancelled", "canceled"].includes(lastStatus)) {
          throw new MediaError("video_failed", `video job ${runId} ${lastStatus}: ${jobError(statusPayload)}`, {
            runId,
            model: model.id,
            status: lastStatus,
          });
        }
      }
    },

    async generateAudio(
      input: GenerateAudioInput,
      model: MediaModel,
      context: MediaGenerationContext,
    ): Promise<MediaResult> {
      const key = requireKey(options, context);
      const reserved = ["model", "input", "voice", "response_format", "speed", "instructions"];
      let body: Record<string, unknown> = mergeParams({}, input.params, reserved);
      body = {
        ...body,
        model: model.id,
        input: input.input,
        ...(input.voice === undefined ? {} : { voice: input.voice }),
        ...(input.responseFormat === undefined ? {} : { response_format: input.responseFormat }),
        ...(input.speed === undefined ? {} : { speed: input.speed }),
        ...(input.instructions === undefined ? {} : { instructions: input.instructions }),
      };
      const url = joinUrl(options.baseURL, options.audioEndpoint);
      const fetched = await fetchBytes(url, {
        method: "POST",
        headers: {
          Accept: "audio/*, application/json",
          "Content-Type": "application/json",
          ...authHeaders(key),
        },
        body: JSON.stringify(body),
        ...generationContext(context, options),
        maxBytes: context.maxDownloadBytes,
      });
      const location = locationFor(context);
      let bytes = fetched.bytes;
      let mimeType = fetched.contentType;
      if (mimeType.toLowerCase().includes("application/json")) {
        const parsed: unknown = JSON.parse(bytes.toString("utf8"));
        const audio = isRecord(parsed) && isRecord(parsed.audio) ? parsed.audio : undefined;
        const base64 = isRecord(parsed) ? asString(parsed.audio_base64) ?? asString(parsed.b64_json) : undefined;
        const nested = audio !== undefined ? asString(audio.data) ?? asString(audio.base64) : undefined;
        const data = base64 ?? nested;
        if (data === undefined) {
          throw new MediaError("invalid_audio_response", "audio endpoint returned JSON without base64 audio");
        }
        bytes = decodeBase64Payload(data);
        const format = audio !== undefined ? asString(audio.format) : undefined;
        const contentType = audio !== undefined ? asString(audio.content_type) : undefined;
        mimeType = contentType ?? (format === "wav" ? "audio/wav" : format === "mp3" ? "audio/mpeg" : "audio/mpeg");
      }
      const extension = extensionForMime(mimeType, input.responseFormat ?? "mp3");
      const file = await writeMediaBytes(location, "audio", model.id, bytes, mimeType, { extension });
      return {
        provider: model.provider,
        model: model.id,
        kind: "audio",
        files: [file],
        metadata: { ...(input.voice === undefined ? {} : { voice: input.voice }) },
      };
    },
  };
}

async function downloadVideo(
  url: string,
  model: MediaModel,
  context: MediaGenerationContext,
  options: NanoGptOptions,
  metadata: Record<string, unknown>,
): Promise<MediaResult> {
  const fetched = await fetchBytes(url, {
    ...generationContext(context, options),
    maxBytes: context.maxDownloadBytes,
  });
  const location = locationFor(context);
  const extension = extensionForUrl(url, extensionForMime(fetched.contentType, "mp4"));
  const file = await writeMediaBytes(location, "video", model.id, fetched.bytes, fetched.contentType, {
    extension,
    url,
  });
  const cost = typeof metadata.cost === "number" ? metadata.cost : undefined;
  return {
    provider: model.provider,
    model: model.id,
    kind: "video",
    files: [file],
    ...(cost === undefined ? {} : { cost }),
    metadata,
  };
}
