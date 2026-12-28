import { errorMessage } from "./http.js";
import { createNanoGptProvider } from "./nanogpt.js";
import { resolveOutputLocation } from "./output.js";
import {
  MEDIA_KINDS,
  MediaError,
  type GenerateAudioInput,
  type GenerateImageInput,
  type GenerateVideoInput,
  type MediaConfig,
  type MediaGenerationContext,
  type MediaKind,
  type MediaModel,
  type MediaModelConfig,
  type MediaProvider,
  type MediaProviderConfig,
  type MediaProviderFactory,
  type MediaRequestContext,
  type MediaResult,
  type MediaRuntimeOptions,
} from "./types.js";

const BUILTIN_PROVIDERS: Readonly<Record<string, MediaProviderFactory>> = {
  nanogpt: createNanoGptProvider,
};

export interface MediaProviderSummary {
  readonly id: string;
  readonly displayName: string;
  readonly kinds: readonly MediaKind[];
  readonly models: number;
  readonly error?: string;
}

export interface ListMediaModelsFilter {
  readonly kind?: MediaKind;
  readonly provider?: string;
  readonly query?: string;
}

export interface ResolveMediaModelRequest {
  readonly provider?: string;
  readonly model?: string;
  readonly hasImage?: boolean;
  readonly hasVideo?: boolean;
  readonly task?: string;
}

function manualModels(providerId: string, entries: readonly MediaModelConfig[] | undefined): MediaModel[] {
  if (!Array.isArray(entries)) return [];
  return entries
    .filter(entry => entry !== null && typeof entry === "object" && typeof entry.id === "string" && entry.id.length > 0)
    .map(entry => ({
      provider: providerId,
      kind: entry.kind,
      id: entry.id,
      name: entry.name ?? entry.id,
      ...(entry.description === undefined ? {} : { description: entry.description }),
      ...(entry.inputModalities === undefined ? {} : { inputModalities: entry.inputModalities }),
      ...(entry.outputModalities === undefined ? {} : { outputModalities: entry.outputModalities }),
      ...(entry.capabilities === undefined ? {} : { capabilities: entry.capabilities }),
      ...(entry.tags === undefined ? {} : { tags: entry.tags }),
    }));
}

function modelKey(model: MediaModel): string {
  return `${model.provider}\u0000${model.kind}\u0000${model.id}`;
}

function dedupeModels(models: readonly MediaModel[]): MediaModel[] {
  const seen = new Set<string>();
  const unique: MediaModel[] = [];
  for (const model of models) {
    const key = modelKey(model);
    if (seen.has(key)) continue;
    seen.add(key);
    unique.push(model);
  }
  return unique;
}

function modalities(model: MediaModel): readonly string[] {
  return model.inputModalities ?? [];
}

function scoreImage(model: MediaModel, request: ResolveMediaModelRequest): number {
  let score = 0;
  const caps = model.capabilities ?? {};
  const inputs = modalities(model);
  if (caps.image_generation === true) score += 2;
  if (caps.image_generation === false) score -= 4;
  if (request.hasImage === true && caps.image_to_image === true) score += 3;
  if (inputs.includes("text")) score += 1;
  if (request.hasImage !== true && inputs.length > 0 && !inputs.includes("text")) score -= 2;
  return score;
}

function scoreVideo(model: MediaModel, request: ResolveMediaModelRequest): number {
  let score = 0;
  const caps = model.capabilities ?? {};
  if (caps.video_generation === true) score += 1;
  if (caps.video_generation === false) score -= 4;
  if (request.task !== undefined && model.supportedTasks?.includes(request.task)) score += 2;
  if (request.hasVideo === true) {
    if (caps.video_to_video === true) score += 4;
    if (caps.image_to_video === true) score += 1;
  } else if (request.hasImage === true) {
    if (caps.image_to_video === true) score += 4;
    if (caps.text_to_video === true) score += 1;
  } else {
    if (caps.text_to_video === true) score += 4;
    if (caps.image_to_video === true) score += 1;
  }
  return score;
}

function scoreAudio(model: MediaModel): number {
  const caps = model.capabilities ?? {};
  let score = 0;
  if (caps.text_to_speech === true) score += 4;
  if (caps.text_to_audio === true) score += 2;
  if (caps.speech_to_text === true || caps.audio_to_text === true) score -= 2;
  return score;
}

function pickBest(models: readonly MediaModel[], score: (model: MediaModel) => number): MediaModel | undefined {
  let best: MediaModel | undefined;
  let bestScore = Number.NEGATIVE_INFINITY;
  for (const model of models) {
    const value = score(model);
    if (best === undefined || value > bestScore) {
      best = model;
      bestScore = value;
    }
  }
  return best;
}

export class MediaRegistry {
  private readonly providers: readonly MediaProvider[];
  private readonly manualModelsByProvider = new Map<string, MediaModel[]>();
  private readonly skipDiscovery = new Set<string>();
  private readonly runtime: MediaRuntimeOptions;
  private models: MediaModel[] = [];
  private readonly errors = new Map<string, string>();
  private discovered = false;

  constructor(providers: readonly MediaProvider[], options: MediaRuntimeOptions = {}) {
    this.providers = providers;
    this.runtime = options;
  }

  static fromConfig(config: MediaConfig | undefined, options: MediaRuntimeOptions = {}): MediaRegistry {
    const runtime: MediaRuntimeOptions = {
      ...options,
      ...(config?.outputDir === undefined ? {} : { outputDir: config.outputDir }),
      ...(config?.requestTimeoutMs === undefined ? {} : { requestTimeoutMs: config.requestTimeoutMs }),
      ...(config?.videoTimeoutMs === undefined ? {} : { videoTimeoutMs: config.videoTimeoutMs }),
      ...(config?.pollIntervalMs === undefined ? {} : { pollIntervalMs: config.pollIntervalMs }),
      ...(config?.maxDownloadBytes === undefined ? {} : { maxDownloadBytes: config.maxDownloadBytes }),
    };
    const providers: MediaProvider[] = [];
    const manualByProvider = new Map<string, MediaModel[]>();
    const skipDiscovery: string[] = [];
    const entries = Object.entries(config?.providers ?? {});
    for (const [id, entry] of entries) {
      const providerConfig: MediaProviderConfig = entry ?? {};
      if (providerConfig.enabled === false) continue;
      const type = providerConfig.type ?? id;
      const factory = BUILTIN_PROVIDERS[type];
      if (factory === undefined) {
        throw new MediaError(
          "unknown_provider_type",
          `media provider "${id}" uses unknown type "${type}" (known: ${Object.keys(BUILTIN_PROVIDERS).join(", ")})`,
        );
      }
      const provider = factory(id, providerConfig, runtime);
      providers.push(provider);
      if (providerConfig.discover === false) skipDiscovery.push(id);
      const manual = manualModels(id, providerConfig.models);
      if (manual.length > 0) manualByProvider.set(id, manual);
    }
    const registry = new MediaRegistry(providers, runtime);
    for (const [id, models] of manualByProvider) registry.manualModelsByProvider.set(id, models);
    for (const id of skipDiscovery) registry.skipDiscovery.add(id);
    return registry;
  }

  get providerIds(): readonly string[] {
    return this.providers.map(provider => provider.id);
  }

  get hasProviders(): boolean {
    return this.providers.length > 0;
  }

  get isDiscovered(): boolean {
    return this.discovered;
  }

  providerSummary(): MediaProviderSummary[] {
    return this.providers.map(provider => ({
      id: provider.id,
      displayName: provider.displayName,
      kinds: provider.kinds,
      models: this.models.filter(model => model.provider === provider.id).length,
      ...(this.errors.has(provider.id) ? { error: this.errors.get(provider.id) } : {}),
    }));
  }

  private requestContext(context: MediaRequestContext = {}): MediaRequestContext {
    return {
      ...(context.signal === undefined ? {} : { signal: context.signal }),
      ...(context.cwd === undefined ? {} : { cwd: context.cwd }),
      fetch: context.fetch ?? this.runtime.fetch,
      env: context.env ?? this.runtime.env ?? process.env,
      logger: context.logger ?? this.runtime.logger,
    };
  }

  async discover(signal?: AbortSignal): Promise<readonly MediaModel[]> {
    const context = this.requestContext({ ...(signal === undefined ? {} : { signal }) });
    const found: MediaModel[] = [];
    const errors = new Map<string, string>();
    for (const provider of this.providers) {
      if (!this.skipDiscovery.has(provider.id)) {
        try {
          const discovered = await provider.discoverModels(context);
          found.push(...discovered);
        } catch (error) {
          const message = errorMessage(error);
          errors.set(provider.id, message);
          this.runtime.logger?.warn?.(`media provider ${provider.id}: discovery failed: ${message}`);
        }
      }
      found.push(...(this.manualModelsByProvider.get(provider.id) ?? []));
    }
    this.errors.clear();
    for (const [provider, message] of errors) this.errors.set(provider, message);
    // Manual models override discovered entries for the same provider/kind/id.
    const byKey = new Map<string, MediaModel>();
    for (const model of found) {
      if (!byKey.has(modelKey(model))) byKey.set(modelKey(model), model);
    }
    for (const manual of [...this.manualModelsByProvider.values()].flat()) {
      byKey.set(modelKey(manual), manual);
    }
    this.models = dedupeModels([...byKey.values()]);
    this.discovered = true;
    return this.models;
  }

  async ensureDiscovered(signal?: AbortSignal): Promise<void> {
    if (!this.discovered) await this.discover(signal);
  }

  listModels(filter: ListMediaModelsFilter = {}): MediaModel[] {
    const query = filter.query?.trim().toLowerCase();
    return this.models.filter(model => {
      if (filter.kind !== undefined && model.kind !== filter.kind) return false;
      if (filter.provider !== undefined && model.provider !== filter.provider) return false;
      if (query !== undefined && query.length > 0) {
        const haystack = [
          model.id,
          model.name,
          model.description ?? "",
          ...(model.tags ?? []),
        ].join(" ").toLowerCase();
        if (!haystack.includes(query)) return false;
      }
      return true;
    });
  }

  private providerFor(id: string): MediaProvider {
    const provider = this.providers.find(candidate => candidate.id === id);
    if (provider === undefined) {
      throw new MediaError(
        "unknown_provider",
        `unknown media provider "${id}" (configured: ${this.providers.map(p => p.id).join(", ") || "none"})`,
      );
    }
    return provider;
  }

  private resolveModel(kind: MediaKind, request: ResolveMediaModelRequest): MediaModel {
    const provider = request.provider === undefined ? undefined : this.providerFor(request.provider);
    if (request.model !== undefined && request.model.length > 0) {
      const exact = this.models.find(model =>
        model.kind === kind &&
        model.id === request.model &&
        (provider === undefined || model.provider === provider.id),
      );
      if (exact !== undefined) return exact;
      if (provider !== undefined) {
        return { provider: provider.id, kind, id: request.model, name: request.model };
      }
      if (this.providers.length === 1) {
        const only = this.providers[0]!;
        return { provider: only.id, kind, id: request.model, name: request.model };
      }
      throw new MediaError(
        "unknown_model",
        `model "${request.model}" is not a discovered ${kind} model; pass provider or call media_list_models`,
      );
    }
    const candidates = this.models.filter(model =>
      model.kind === kind && (provider === undefined || model.provider === provider.id),
    );
    if (candidates.length === 0) {
      const summaries = this.providerSummary()
        .map(summary => `${summary.id}(${summary.kinds.join("/")}${summary.error === undefined ? "" : `: ${summary.error}`})`)
        .join(", ");
      throw new MediaError(
        "no_models",
        `no discovered ${kind} models${provider === undefined ? "" : ` for provider ${provider.id}`}${summaries.length > 0 ? `; providers: ${summaries}` : "; no media providers configured"}`,
      );
    }
    const selected = kind === "image"
      ? pickBest(candidates, model => scoreImage(model, request))
      : kind === "video"
        ? pickBest(candidates, model => scoreVideo(model, request))
        : pickBest(candidates, scoreAudio);
    return selected ?? candidates[0]!;
  }

  private async generationContext(context: MediaRequestContext = {}): Promise<MediaGenerationContext> {
    const location = await resolveOutputLocation(context.cwd, this.runtime.outputDir);
    return {
      ...this.requestContext(context),
      outputDir: location.outputDir,
      cwd: location.baseDir,
      requestTimeoutMs: this.runtime.requestTimeoutMs ?? 60_000,
      videoTimeoutMs: this.runtime.videoTimeoutMs ?? 600_000,
      pollIntervalMs: this.runtime.pollIntervalMs ?? 2_000,
      maxDownloadBytes: this.runtime.maxDownloadBytes ?? 100 * 1024 * 1024,
    };
  }

  async generateImage(input: GenerateImageInput, context: MediaRequestContext = {}): Promise<MediaResult> {
    await this.ensureDiscovered(context.signal);
    const model = this.resolveModel("image", {
      ...(input.provider === undefined ? {} : { provider: input.provider }),
      ...(input.model === undefined ? {} : { model: input.model }),
      hasImage: (input.inputReferences?.length ?? 0) > 0,
    });
    const provider = this.providerFor(model.provider);
    if (provider.generateImage === undefined) {
      throw new MediaError("unsupported_kind", `provider ${provider.id} cannot generate images`);
    }
    return provider.generateImage(input, model, await this.generationContext(context));
  }

  async generateVideo(input: GenerateVideoInput, context: MediaRequestContext = {}): Promise<MediaResult> {
    await this.ensureDiscovered(context.signal);
    const model = this.resolveModel("video", {
      ...(input.provider === undefined ? {} : { provider: input.provider }),
      ...(input.model === undefined ? {} : { model: input.model }),
      hasImage: input.imageUrl !== undefined || input.imageDataUrl !== undefined,
      hasVideo: input.videoUrl !== undefined || input.videoDataUrl !== undefined,
      ...(input.task === undefined ? {} : { task: input.task }),
    });
    const provider = this.providerFor(model.provider);
    if (provider.generateVideo === undefined) {
      throw new MediaError("unsupported_kind", `provider ${provider.id} cannot generate video`);
    }
    return provider.generateVideo(input, model, await this.generationContext(context));
  }

  async generateAudio(input: GenerateAudioInput, context: MediaRequestContext = {}): Promise<MediaResult> {
    await this.ensureDiscovered(context.signal);
    const model = this.resolveModel("audio", {
      ...(input.provider === undefined ? {} : { provider: input.provider }),
      ...(input.model === undefined ? {} : { model: input.model }),
    });
    const provider = this.providerFor(model.provider);
    if (provider.generateAudio === undefined) {
      throw new MediaError("unsupported_kind", `provider ${provider.id} cannot generate audio`);
    }
    return provider.generateAudio(input, model, await this.generationContext(context));
  }
}

export { MEDIA_KINDS };
