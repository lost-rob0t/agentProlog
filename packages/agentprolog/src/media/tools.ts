import type { MediaRegistry } from "./registry.js";
import {
  MEDIA_KINDS,
  MediaError,
  isMediaKind,
  isRecord,
  type GenerateAudioInput,
  type GenerateImageInput,
  type GenerateVideoInput,
  type MediaKind,
  type MediaModel,
} from "./types.js";

export interface MediaToolSpec {
  readonly name: string;
  readonly description: string;
  readonly parameters: Record<string, unknown>;
  readonly effect: "read" | "network_write";
  readonly timeLimitSeconds: number;
  readonly maxOutputBytes: number;
}

export interface MediaToolContext {
  readonly sessionId?: string;
  readonly cwd?: string;
  readonly signal?: AbortSignal;
}

export interface MediaTool {
  readonly spec: MediaToolSpec;
  execute(args: Record<string, unknown>, context?: MediaToolContext): Promise<Record<string, unknown>>;
}

const OUTPUT_FILE_SCHEMA = {
  type: "object",
  properties: {
    path: { type: "string" },
    absolutePath: { type: "string" },
    bytes: { type: "integer" },
    mimeType: { type: "string" },
    url: { type: "string" },
  },
  required: ["path", "absolutePath", "bytes", "mimeType"],
  additionalProperties: false,
} as const;

const MEDIA_RESULT_SCHEMA = {
  type: "object",
  properties: {
    provider: { type: "string" },
    model: { type: "string" },
    kind: { type: "string" },
    files: { type: "array", items: OUTPUT_FILE_SCHEMA },
    cost: { type: "number" },
    metadata: { type: "object" },
  },
  required: ["provider", "model", "kind", "files"],
  additionalProperties: false,
} as const;

const LIST_RESULT_SCHEMA = {
  type: "object",
  properties: {
    models: {
      type: "array",
      items: {
        type: "object",
        properties: {
          provider: { type: "string" },
          kind: { type: "string" },
          id: { type: "string" },
          name: { type: "string" },
          description: { type: "string" },
          capabilities: { type: "object" },
          tags: { type: "array", items: { type: "string" } },
          input_modalities: { type: "array", items: { type: "string" } },
          output_modalities: { type: "array", items: { type: "string" } },
        },
        required: ["provider", "kind", "id", "name"],
        additionalProperties: false,
      },
    },
    total: { type: "integer" },
    providers: { type: "array" },
  },
  required: ["models", "total", "providers"],
  additionalProperties: false,
} as const;

function invalid(message: string): never {
  throw new MediaError("invalid_arguments", message);
}

function rejectUnknownKeys(args: Record<string, unknown>, allowed: readonly string[]): void {
  for (const key of Object.keys(args)) {
    if (!allowed.includes(key)) invalid(`unknown argument "${key}"`);
  }
}

function optionalString(args: Record<string, unknown>, key: string): string | undefined {
  const value = args[key];
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "string") invalid(`"${key}" must be a string`);
  return value.length > 0 ? value : undefined;
}

function requiredString(args: Record<string, unknown>, key: string): string {
  const value = optionalString(args, key);
  if (value === undefined) invalid(`"${key}" is required and must be a non-empty string`);
  return value;
}

function optionalInteger(args: Record<string, unknown>, key: string, min?: number, max?: number): number | undefined {
  const value = args[key];
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "number" || !Number.isSafeInteger(value)) invalid(`"${key}" must be an integer`);
  if (min !== undefined && value < min) invalid(`"${key}" must be >= ${min}`);
  if (max !== undefined && value > max) invalid(`"${key}" must be <= ${max}`);
  return value;
}

function optionalNumber(args: Record<string, unknown>, key: string): number | undefined {
  const value = args[key];
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "number" || !Number.isFinite(value)) invalid(`"${key}" must be a number`);
  return value;
}

function optionalBoolean(args: Record<string, unknown>, key: string): boolean | undefined {
  const value = args[key];
  if (value === undefined || value === null) return undefined;
  if (typeof value !== "boolean") invalid(`"${key}" must be a boolean`);
  return value;
}

function optionalStringArray(args: Record<string, unknown>, key: string): string[] | undefined {
  const value = args[key];
  if (value === undefined || value === null) return undefined;
  if (!Array.isArray(value) || value.some(item => typeof item !== "string")) {
    invalid(`"${key}" must be an array of strings`);
  }
  return value as string[];
}

function optionalObject(args: Record<string, unknown>, key: string): Record<string, unknown> | undefined {
  const value = args[key];
  if (value === undefined || value === null) return undefined;
  if (!isRecord(value)) invalid(`"${key}" must be an object`);
  return value;
}

function truncate(text: string | undefined, max: number): string | undefined {
  if (text === undefined) return undefined;
  return text.length > max ? `${text.slice(0, max)}…` : text;
}

function summarizeModel(model: MediaModel): Record<string, unknown> {
  const description = truncate(model.description, 240);
  return {
    provider: model.provider,
    kind: model.kind,
    id: model.id,
    name: model.name,
    ...(description === undefined ? {} : { description }),
    ...(model.capabilities === undefined ? {} : { capabilities: model.capabilities }),
    ...(model.tags === undefined ? {} : { tags: model.tags }),
    ...(model.inputModalities === undefined ? {} : { input_modalities: model.inputModalities }),
    ...(model.outputModalities === undefined ? {} : { output_modalities: model.outputModalities }),
  };
}

function providerDescription(registry: MediaRegistry): string {
  const summaries = registry.providerSummary();
  if (summaries.length === 0) return "no media providers configured";
  return summaries
    .map(summary => `${summary.id} (${summary.kinds.join("/")}, ${summary.models} models${summary.error === undefined ? "" : `, discovery error: ${summary.error}`})`)
    .join("; ");
}

function imageInput(args: Record<string, unknown>): GenerateImageInput {
  rejectUnknownKeys(args, [
    "prompt", "provider", "model", "n", "resolution", "size", "aspect_ratio", "quality",
    "output_format", "seed", "input_references", "params",
  ]);
  const prompt = requiredString(args, "prompt");
  const n = optionalInteger(args, "n", 1, 16);
  const seed = optionalInteger(args, "seed");
  const inputReferences = optionalStringArray(args, "input_references");
  const params = optionalObject(args, "params");
  const provider = optionalString(args, "provider");
  const model = optionalString(args, "model");
  const resolution = optionalString(args, "resolution");
  const size = optionalString(args, "size");
  const aspectRatio = optionalString(args, "aspect_ratio");
  const quality = optionalString(args, "quality");
  const outputFormat = optionalString(args, "output_format");
  return {
    prompt,
    ...(provider === undefined ? {} : { provider }),
    ...(model === undefined ? {} : { model }),
    ...(n === undefined ? {} : { n }),
    ...(resolution === undefined ? {} : { resolution }),
    ...(size === undefined ? {} : { size }),
    ...(aspectRatio === undefined ? {} : { aspectRatio }),
    ...(quality === undefined ? {} : { quality }),
    ...(outputFormat === undefined ? {} : { outputFormat }),
    ...(seed === undefined ? {} : { seed }),
    ...(inputReferences === undefined ? {} : { inputReferences }),
    ...(params === undefined ? {} : { params }),
  };
}

function videoInput(args: Record<string, unknown>): GenerateVideoInput {
  rejectUnknownKeys(args, [
    "prompt", "provider", "model", "task", "image_url", "image_data_url", "video_url",
    "video_data_url", "duration", "aspect_ratio", "resolution", "negative_prompt", "seed", "params",
  ]);
  const prompt = optionalString(args, "prompt");
  const provider = optionalString(args, "provider");
  const model = optionalString(args, "model");
  const task = optionalString(args, "task");
  const imageUrl = optionalString(args, "image_url");
  const imageDataUrl = optionalString(args, "image_data_url");
  const videoUrl = optionalString(args, "video_url");
  const videoDataUrl = optionalString(args, "video_data_url");
  const durationRaw = args.duration;
  if (durationRaw !== undefined && durationRaw !== null && typeof durationRaw !== "string" && typeof durationRaw !== "number") {
    invalid('"duration" must be a string or number');
  }
  const duration = durationRaw === null ? undefined : durationRaw as string | number | undefined;
  const aspectRatio = optionalString(args, "aspect_ratio");
  const resolution = optionalString(args, "resolution");
  const negativePrompt = optionalString(args, "negative_prompt");
  const seed = optionalInteger(args, "seed");
  const params = optionalObject(args, "params");
  if (prompt === undefined && imageUrl === undefined && imageDataUrl === undefined && videoUrl === undefined && videoDataUrl === undefined) {
    invalid('generate_video requires at least one of "prompt", "image_url", "image_data_url", "video_url", or "video_data_url"');
  }
  return {
    ...(prompt === undefined ? {} : { prompt }),
    ...(provider === undefined ? {} : { provider }),
    ...(model === undefined ? {} : { model }),
    ...(task === undefined ? {} : { task }),
    ...(imageUrl === undefined ? {} : { imageUrl }),
    ...(imageDataUrl === undefined ? {} : { imageDataUrl }),
    ...(videoUrl === undefined ? {} : { videoUrl }),
    ...(videoDataUrl === undefined ? {} : { videoDataUrl }),
    ...(duration === undefined ? {} : { duration }),
    ...(aspectRatio === undefined ? {} : { aspectRatio }),
    ...(resolution === undefined ? {} : { resolution }),
    ...(negativePrompt === undefined ? {} : { negativePrompt }),
    ...(seed === undefined ? {} : { seed }),
    ...(params === undefined ? {} : { params }),
  };
}

function audioInput(args: Record<string, unknown>): GenerateAudioInput {
  rejectUnknownKeys(args, [
    "input", "provider", "model", "voice", "response_format", "speed", "instructions", "params",
  ]);
  const input = requiredString(args, "input");
  const provider = optionalString(args, "provider");
  const model = optionalString(args, "model");
  const voice = optionalString(args, "voice");
  const responseFormat = optionalString(args, "response_format");
  const speed = optionalNumber(args, "speed");
  const instructions = optionalString(args, "instructions");
  const params = optionalObject(args, "params");
  return {
    input,
    ...(provider === undefined ? {} : { provider }),
    ...(model === undefined ? {} : { model }),
    ...(voice === undefined ? {} : { voice }),
    ...(responseFormat === undefined ? {} : { responseFormat }),
    ...(speed === undefined ? {} : { speed }),
    ...(instructions === undefined ? {} : { instructions }),
    ...(params === undefined ? {} : { params }),
  };
}

/**
 * The generic media tools. Each tool dispatches to whichever configured
 * provider owns the requested kind, so adding a provider adds models without
 * adding tools; the tool surface stays small and stable.
 */
export function createMediaTools(registry: MediaRegistry): MediaTool[] {
  const providers = providerDescription(registry);
  const kindList = MEDIA_KINDS.join(", ");
  return [
    {
      spec: {
        name: "media_list_models",
        description:
          `List discovered media models (${kindList}) across configured providers. ` +
          `Call this before generating when you need a model id, capability or pricing context. Providers: ${providers}.`,
        parameters: {
          type: "object",
          properties: {
            kind: { type: "string", enum: [...MEDIA_KINDS], description: "Optional media kind filter." },
            provider: { type: "string", description: "Optional provider route id filter." },
            query: { type: "string", description: "Optional case-insensitive substring filter over id, name, description and tags." },
            limit: { type: "integer", description: "Maximum models to return (1-100, default 25)." },
            refresh: { type: "boolean", description: "Re-run provider model discovery before listing." },
          },
          required: [],
          additionalProperties: false,
        },
        effect: "read",
        timeLimitSeconds: 30,
        maxOutputBytes: 131_072,
      },
      async execute(args, context = {}) {
        rejectUnknownKeys(args, ["kind", "provider", "query", "limit", "refresh"]);
        const kindRaw = args.kind;
        if (kindRaw !== undefined && kindRaw !== null && !isMediaKind(kindRaw)) {
          invalid(`"kind" must be one of ${MEDIA_KINDS.join(", ")}`);
        }
        const kind = kindRaw === undefined || kindRaw === null ? undefined : kindRaw as MediaKind;
        const provider = optionalString(args, "provider");
        const query = optionalString(args, "query");
        const limit = optionalInteger(args, "limit", 1, 100) ?? 25;
        const refresh = optionalBoolean(args, "refresh") ?? false;
        if (refresh) await registry.discover(context.signal);
        else await registry.ensureDiscovered(context.signal);
        const all = registry.listModels({
          ...(kind === undefined ? {} : { kind }),
          ...(provider === undefined ? {} : { provider }),
          ...(query === undefined ? {} : { query }),
        });
        return {
          models: all.slice(0, limit).map(summarizeModel),
          total: all.length,
          providers: registry.providerSummary(),
        };
      },
    },
    {
      spec: {
        name: "generate_image",
        description:
          `Generate one or more images from a prompt using a configured media provider and save the files in the workspace. ` +
          `Model is auto-selected from discovered models when omitted; call media_list_models(kind="image") for ids. Providers: ${providers}.`,
        parameters: {
          type: "object",
          properties: {
            prompt: { type: "string", description: "Text prompt describing the image." },
            provider: { type: "string", description: "Optional media provider route id." },
            model: { type: "string", description: "Optional discovered image model id." },
            n: { type: "integer", description: "Number of images (model dependent)." },
            resolution: { type: "string", description: "Resolution token or size, e.g. 1k, 1024x1024." },
            size: { type: "string", description: "Alias for resolution / pixel size." },
            aspect_ratio: { type: "string", description: "Aspect ratio, e.g. 16:9." },
            quality: { type: "string", description: "Quality tier when supported by the model." },
            output_format: { type: "string", description: "Output format, e.g. png, jpeg, webp." },
            seed: { type: "integer", description: "Optional model-specific seed." },
            input_references: { type: "array", items: { type: "string" }, description: "Optional reference image URLs or data URLs for image-to-image." },
            params: { type: "object", description: "Additional model-specific parameters passed through to the provider." },
          },
          required: ["prompt"],
          additionalProperties: false,
        },
        effect: "network_write",
        timeLimitSeconds: 180,
        maxOutputBytes: 65_536,
      },
      async execute(args, context = {}) {
        const input = imageInput(args);
        const result = await registry.generateImage(input, {
          ...(context.cwd === undefined ? {} : { cwd: context.cwd }),
          ...(context.signal === undefined ? {} : { signal: context.signal }),
        });
        return { ...result };
      },
    },
    {
      spec: {
        name: "generate_video",
        description:
          `Generate a video from text and/or a source image/video using a configured media provider; waits for the job to finish and saves the file in the workspace. ` +
          `Model is auto-selected from discovered models when omitted; call media_list_models(kind="video") for ids. Providers: ${providers}.`,
        parameters: {
          type: "object",
          properties: {
            prompt: { type: "string", description: "Text prompt describing the video or edit." },
            provider: { type: "string", description: "Optional media provider route id." },
            model: { type: "string", description: "Optional discovered video model id." },
            task: { type: "string", enum: ["generate", "edit", "extend"], description: "Unified video task selector when supported by the model." },
            image_url: { type: "string", description: "Public image URL for image-to-video." },
            image_data_url: { type: "string", description: "Base64 image data URL for image-to-video." },
            video_url: { type: "string", description: "Public source video URL for edit/extend/upscale." },
            video_data_url: { type: "string", description: "Base64 source video data URL." },
            duration: { type: "string", description: "Clip duration in seconds as a string, model dependent." },
            aspect_ratio: { type: "string", description: "Aspect ratio, e.g. 16:9." },
            resolution: { type: "string", description: "Resolution token, e.g. 720p." },
            negative_prompt: { type: "string", description: "Optional negative prompt." },
            seed: { type: "integer", description: "Optional model-specific seed." },
            params: { type: "object", description: "Additional model-specific parameters passed through to the provider." },
          },
          required: [],
          additionalProperties: false,
        },
        effect: "network_write",
        timeLimitSeconds: 900,
        maxOutputBytes: 65_536,
      },
      async execute(args, context = {}) {
        const input = videoInput(args);
        const result = await registry.generateVideo(input, {
          ...(context.cwd === undefined ? {} : { cwd: context.cwd }),
          ...(context.signal === undefined ? {} : { signal: context.signal }),
        });
        return { ...result };
      },
    },
    {
      spec: {
        name: "generate_audio",
        description:
          `Generate speech/audio from text using a configured text-to-speech model and save the file in the workspace. ` +
          `Model is auto-selected from discovered models when omitted; call media_list_models(kind="audio") for ids. Providers: ${providers}.`,
        parameters: {
          type: "object",
          properties: {
            input: { type: "string", description: "Text to speak." },
            provider: { type: "string", description: "Optional media provider route id." },
            model: { type: "string", description: "Optional discovered audio model id." },
            voice: { type: "string", description: "Optional voice name/id supported by the model." },
            response_format: { type: "string", description: "Audio format, e.g. mp3, wav, opus." },
            speed: { type: "number", description: "Optional playback speed." },
            instructions: { type: "string", description: "Optional style/voice instructions." },
            params: { type: "object", description: "Additional model-specific parameters passed through to the provider." },
          },
          required: ["input"],
          additionalProperties: false,
        },
        effect: "network_write",
        timeLimitSeconds: 180,
        maxOutputBytes: 65_536,
      },
      async execute(args, context = {}) {
        const input = audioInput(args);
        const result = await registry.generateAudio(input, {
          ...(context.cwd === undefined ? {} : { cwd: context.cwd }),
          ...(context.signal === undefined ? {} : { signal: context.signal }),
        });
        return { ...result };
      },
    },
  ];
}

/** Convert JSON-Schema-style tool params into the subset rlm_tool validates. */
export function toSidecarSchema(node: unknown): unknown {
  if (Array.isArray(node)) return node.map(toSidecarSchema);
  if (!isRecord(node)) return node;
  const out: Record<string, unknown> = {};
  for (const [key, value] of Object.entries(node)) {
    if (key === "additionalProperties") {
      out.additional_properties = value;
    } else if (key === "enum") {
      out.enum = value;
    } else if (key === "properties" && isRecord(value)) {
      out.properties = Object.fromEntries(Object.entries(value).map(([name, schema]) => [name, toSidecarSchema(schema)]));
    } else if (key === "items") {
      out.items = toSidecarSchema(value);
    } else {
      out[key] = toSidecarSchema(value);
    }
  }
  return out;
}

export function mediaToolResultSchema(): Record<string, unknown> {
  return { ...MEDIA_RESULT_SCHEMA } as Record<string, unknown>;
}

export function mediaListResultSchema(): Record<string, unknown> {
  return { ...LIST_RESULT_SCHEMA } as Record<string, unknown>;
}
