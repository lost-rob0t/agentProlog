/**
 * Reusable media-provider vocabulary: image, audio and video models exposed by
 * a provider route, plus the generic generation requests tools and the LLM
 * call through.
 */

export const MEDIA_KINDS = ["image", "audio", "video"] as const;

export type MediaKind = (typeof MEDIA_KINDS)[number];

export function isMediaKind(value: unknown): value is MediaKind {
  return typeof value === "string" && (MEDIA_KINDS as readonly string[]).includes(value);
}

/** Stable machine-readable failure for provider discovery/generation. */
export class MediaError extends Error {
  readonly code: string;
  readonly details?: Record<string, unknown>;

  constructor(code: string, message: string, details?: Record<string, unknown>) {
    super(message);
    this.name = "MediaError";
    this.code = code;
    this.details = details;
  }
}

export interface MediaLogger {
  info?: (message: string) => void;
  warn?: (message: string) => void;
}

/** One discovered or manually declared media model. */
export interface MediaModel {
  readonly provider: string;
  readonly kind: MediaKind;
  readonly id: string;
  readonly name: string;
  readonly description?: string;
  readonly inputModalities?: readonly string[];
  readonly outputModalities?: readonly string[];
  readonly capabilities?: Readonly<Record<string, boolean>>;
  readonly tags?: readonly string[];
  readonly pricing?: unknown;
  readonly supportedParameters?: Readonly<Record<string, unknown>>;
  readonly supportedTasks?: readonly string[];
}

export interface MediaModelConfig {
  readonly id: string;
  readonly kind: MediaKind;
  readonly name?: string;
  readonly description?: string;
  readonly inputModalities?: readonly string[];
  readonly outputModalities?: readonly string[];
  readonly capabilities?: Readonly<Record<string, boolean>>;
  readonly tags?: readonly string[];
}

/**
 * One user-supplied provider entry. `type` selects the adapter implementation;
 * omitted, it defaults to the provider route key, so built-in routes such as
 * `nanogpt` work with a bare key. Unknown types fail at startup rather than
 * silently registering a provider with no adapter.
 */
export interface MediaProviderConfig {
  readonly type?: string;
  readonly displayName?: string;
  readonly baseURL?: string;
  readonly apiKeyEnv?: string;
  /** Direct key override (tests / trusted composition). Prefer apiKeyEnv. */
  readonly apiKey?: string;
  readonly enabled?: boolean;
  readonly discover?: boolean;
  readonly models?: readonly MediaModelConfig[];
  readonly [key: string]: unknown;
}

export interface MediaConfig {
  readonly providers?: Readonly<Record<string, MediaProviderConfig>>;
  /** Workspace-relative output directory; default `generated/media`. */
  readonly outputDir?: string;
  readonly requestTimeoutMs?: number;
  readonly videoTimeoutMs?: number;
  readonly pollIntervalMs?: number;
  readonly maxDownloadBytes?: number;
}

export interface MediaRuntimeOptions {
  readonly fetch?: typeof fetch;
  readonly env?: Readonly<Record<string, string | undefined>>;
  readonly requestTimeoutMs?: number;
  readonly videoTimeoutMs?: number;
  readonly pollIntervalMs?: number;
  readonly maxDownloadBytes?: number;
  readonly outputDir?: string;
  readonly logger?: MediaLogger;
}

export interface MediaRequestContext {
  readonly signal?: AbortSignal;
  readonly cwd?: string;
  readonly fetch?: typeof fetch;
  readonly env?: Readonly<Record<string, string | undefined>>;
  readonly logger?: MediaLogger;
}

export interface MediaGenerationContext extends MediaRequestContext {
  /** Absolute, workspace-confined output directory. */
  readonly outputDir: string;
  readonly requestTimeoutMs: number;
  readonly videoTimeoutMs: number;
  readonly pollIntervalMs: number;
  readonly maxDownloadBytes: number;
}

export interface MediaFile {
  /** Workspace-relative path when a workspace cwd was known, else absolute. */
  readonly path: string;
  readonly absolutePath: string;
  readonly bytes: number;
  readonly mimeType: string;
  readonly url?: string;
}

export interface MediaResult {
  readonly provider: string;
  readonly model: string;
  readonly kind: MediaKind;
  readonly files: readonly MediaFile[];
  readonly cost?: number;
  readonly metadata?: Readonly<Record<string, unknown>>;
}

export interface GenerateImageInput {
  readonly prompt: string;
  readonly provider?: string;
  readonly model?: string;
  readonly n?: number;
  readonly resolution?: string;
  readonly size?: string;
  readonly aspectRatio?: string;
  readonly quality?: string;
  readonly outputFormat?: string;
  readonly seed?: number;
  readonly inputReferences?: readonly unknown[];
  readonly params?: Readonly<Record<string, unknown>>;
}

export interface GenerateVideoInput {
  readonly prompt?: string;
  readonly provider?: string;
  readonly model?: string;
  readonly task?: string;
  readonly imageUrl?: string;
  readonly imageDataUrl?: string;
  readonly videoUrl?: string;
  readonly videoDataUrl?: string;
  readonly duration?: string | number;
  readonly aspectRatio?: string;
  readonly resolution?: string;
  readonly negativePrompt?: string;
  readonly seed?: number;
  readonly params?: Readonly<Record<string, unknown>>;
}

export interface GenerateAudioInput {
  readonly input: string;
  readonly provider?: string;
  readonly model?: string;
  readonly voice?: string;
  readonly responseFormat?: string;
  readonly speed?: number;
  readonly instructions?: string;
  readonly params?: Readonly<Record<string, unknown>>;
}

/** One media provider adapter (NanoGPT is the first built-in). */
export interface MediaProvider {
  readonly id: string;
  readonly displayName: string;
  readonly kinds: readonly MediaKind[];
  discoverModels(context: MediaRequestContext): Promise<readonly MediaModel[]>;
  generateImage?(
    input: GenerateImageInput,
    model: MediaModel,
    context: MediaGenerationContext,
  ): Promise<MediaResult>;
  generateVideo?(
    input: GenerateVideoInput,
    model: MediaModel,
    context: MediaGenerationContext,
  ): Promise<MediaResult>;
  generateAudio?(
    input: GenerateAudioInput,
    model: MediaModel,
    context: MediaGenerationContext,
  ): Promise<MediaResult>;
}

export type MediaProviderFactory = (
  id: string,
  config: MediaProviderConfig,
  options: MediaRuntimeOptions,
) => MediaProvider;

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function asString(value: unknown): string | undefined {
  return typeof value === "string" && value.length > 0 ? value : undefined;
}

export function asBoolean(value: unknown): boolean | undefined {
  return typeof value === "boolean" ? value : undefined;
}
