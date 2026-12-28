import type { Context } from "@deepseek-ai/cordis";
import type { CommandRuntime } from "@deepseek-ai/dsh-commands";

import { executeTurnViaBridge } from "./adapters.js";
import {
  AGENTPROLOG_SETTINGS_NAMESPACE,
  AgentPrologSettingsSchema,
  applyBudgets,
  pickBudgets,
  type BudgetValues,
  type MutableTurnOptions,
} from "./budgets.js";
import { assertHarnessCompatibility, type HarnessIdentity } from "./compatibility.js";
import { modeCommandDefinitions } from "./commands.js";
import { PrologAgentFactory } from "./agent-factory.js";
import { registerAgentPrologGui } from "./gui.js";
import {
  MediaRegistry,
  createMediaTools,
  startHostToolBridge,
  toSidecarSchema,
  type MediaConfig,
  type MediaTool,
  type RunningHostToolBridge,
} from "./media/index.js";
import { isRecord } from "./media/types.js";
import { AGENTPROLOG_MODES, DEFAULT_MODE, parseMode, type AgentPrologMode } from "./modes.js";
import { PROTOCOL_VERSION } from "./protocol.js";
import { ModeRouter } from "./router.js";
import { RuntimeStateStore } from "./runtime-state.js";
import { SidecarTransport } from "./sidecar.js";
import { loadSkillRoots, type SkillRoot } from "./skills.js";
import { SkillSourceManager } from "./skills-manager.js";

export const name = "agentprolog";
export const inject = ["agents", "sessions", "commands"] as const;
export const SERVICE_NAME = "agentprolog";

export interface AgentPrologDefaults {
  readonly mode?: AgentPrologMode;
  readonly provider?: string;
  readonly model?: string | null;
  readonly maxRecursionDepth?: number;
  readonly maxIterations?: number;
  readonly maxModelCalls?: number;
  readonly maxToolCalls?: number;
  readonly maxTotalTokens?: number;
  readonly timeLimit?: number;
}

export interface SkillRootsConfig {
  readonly roots: readonly SkillRoot[];
}

export interface AgentPrologPluginConfig {
  /** Nix-pinned sidecar command, e.g. the flake's agentprolog-sidecar wrapper. */
  readonly command: string;
  readonly args?: readonly string[];
  readonly cwd?: string;
  readonly env?: Readonly<Record<string, string>>;
  readonly shutdownMs?: number;
  readonly harness: HarnessIdentity;
  readonly defaults?: AgentPrologDefaults;
  /** Skill roots admitted into the runtime catalog before any turn runs. */
  readonly skills?: SkillRootsConfig;
  /** Media provider routes (image/audio/video) auto-discovered into tools. */
  readonly media?: MediaConfig;
}

export interface AgentPrologService {
  readonly request: (frame: Parameters<SidecarTransport["request"]>[0]) => ReturnType<SidecarTransport["request"]>;
  readonly describe: () => unknown;
  readonly capabilities: () => Record<string, unknown>;
  readonly router: ModeRouter;
  /** JSON-safe GUI state snapshot: runtime, budgets, skills, session meters. */
  readonly state: () => Record<string, unknown>;
}

/**
 * The AgentProlog DSH plugin: one out-of-tree plugin owns the persistent
 * Prolog bridge, the session-scoped mode router, the /direct, /symbolic and
 * /symbolic-recursive commands, and the single authoritative AgentFactory.
 * DSH stays the harness (sessions, tools, approvals, events); Prolog-RLM owns
 * canonical execution semantics. Symbolic failures propagate fail-closed —
 * there is no silent fallback to direct mode.
 */
export interface PluginDeps {
  /** Injectable for tests; production uses the real sidecar transport. */
  readonly Transport?: typeof SidecarTransport;
}

export async function apply(
  ctx: Context,
  config: AgentPrologPluginConfig,
  deps: PluginDeps = {},
): Promise<void> {
  if (!ctx || typeof (ctx as { effect?: unknown }).effect !== "function") {
    throw new Error("cordis context with effect() is required");
  }
  const agents = (ctx as unknown as { agents?: { setFactory?: unknown } }).agents;
  const sessions = (ctx as unknown as { sessions?: unknown }).sessions;
  if (!agents || typeof agents.setFactory !== "function" || !sessions) {
    throw new Error("DSH agents and sessions services are required");
  }
  if (!config.command) {
    throw new Error("Nix-pinned sidecar command is required");
  }
  assertHarnessCompatibility(config.harness);

  const defaults = config.defaults ?? {};
  const defaultMode = defaults.mode === undefined ? DEFAULT_MODE : parseMode(defaults.mode);
  const baseBudgets: BudgetValues = pickBudgets(defaults);
  const turnOptions: MutableTurnOptions = {
    ...(defaults.provider === undefined ? {} : { provider: defaults.provider }),
    ...(defaults.model === undefined ? {} : { model: defaults.model }),
  };
  applyBudgets(turnOptions, baseBudgets);
  const sessionCwds = new Map<string, string>();
  const runtimeState = new RuntimeStateStore();
  runtimeState.setBudgets(baseBudgets);

  const hostLogger = (ctx as unknown as { logger?: { info?: (message: string) => void; warn?: (message: string) => void } }).logger;
  const logger = {
    info: (message: string) => hostLogger?.info?.(message),
    warn: (message: string) => hostLogger?.warn?.(message),
  };
  const hostEmit = (ctx as unknown as { emit?: (event: string, ...args: unknown[]) => void }).emit;
  const emit = (event: string, ...args: unknown[]) => hostEmit?.(event, ...args);
  const observeModeChange = (event: { sessionId: string; from: string; to: string }): void => {
    emit("agentprolog/mode/change", event);
    logger.info(`agentprolog mode session=${event.sessionId} from=${event.from} to=${event.to}`);
  };

  const Transport = deps.Transport ?? SidecarTransport;
  const transport = new Transport({
    command: config.command,
    args: config.args ?? [],
    cwd: config.cwd,
    env: { ...config.env },
    shutdownMs: config.shutdownMs,
  });
  ctx.effect(() => () => void transport.stop("Cordis plugin unload"));
  const removeEvents = transport.onEvent(event => {
    emit("agentprolog/runtime/event", event);
    logger.info(`agentprolog runtime event session=${String(event.session_id)} run=${String(event.run_id)} event=${String(event.event)} sequence=${String(event.sequence)}`);
  });
  const skillsManager = new SkillSourceManager({ transport, logger });

  const attachSettings = (sctx: { settings?: { register?: (...args: unknown[]) => unknown } }): void => {
    const settings = sctx.settings;
    if (settings === undefined || typeof settings.register !== "function") return;
    try {
      const scope = settings.register(AGENTPROLOG_SETTINGS_NAMESPACE, AgentPrologSettingsSchema, {
        base: baseBudgets,
        applies: "live",
      }) as {
        get: () => unknown;
        watch: (callback: (next: unknown) => void) => () => void;
      };
      const applyResolved = (value: unknown): void => {
        const budgets = pickBudgets(value);
        applyBudgets(turnOptions, budgets);
        runtimeState.setBudgets(budgets);
      };
      applyResolved(scope.get());
      scope.watch(next => applyResolved(next));
    } catch (error) {
      logger.warn(`agentprolog settings namespace registration failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  };
  const injectFn = (ctx as unknown as { inject?: (deps: readonly string[], callback: (sctx: unknown) => void) => unknown }).inject;
  if (typeof injectFn === "function") {
    injectFn.call(ctx, ["settings"], sctx => attachSettings(sctx as { settings?: { register?: (...args: unknown[]) => unknown } }));
  } else {
    const settings = (ctx as unknown as { get?: (name: string) => unknown }).get?.call(ctx, "settings");
    if (settings !== undefined) attachSettings({ settings: settings as { register?: (...args: unknown[]) => unknown } });
  }

  let removeCommands: (() => void) | undefined;
  let removeService: (() => void) | undefined;
  let removeFactory: (() => void) | undefined;
  let disposeGui: (() => void) | undefined;
  let mediaBridge: RunningHostToolBridge | undefined;
  const mediaDisposers: Array<() => void> = [];
  let mediaCleaned = false;
  const cleanupMedia = async (): Promise<void> => {
    if (mediaCleaned) return;
    mediaCleaned = true;
    for (const dispose of mediaDisposers.splice(0)) {
      try {
        dispose();
      } catch {
        // disposal best-effort during failed startup/unload
      }
    }
    const bridge = mediaBridge;
    mediaBridge = undefined;
    if (bridge !== undefined) {
      try {
        await bridge.close();
      } catch {
        // disposal best-effort during failed startup/unload
      }
    }
  };

  try {
    const description = await transport.start();

    // Fail-closed skill admission: an explicit but invalid skills config
    // aborts startup instead of silently running without skills.
    if (config.skills?.roots?.length) {
      const skills = await loadSkillRoots(transport, config.skills.roots);
      await skillsManager.seed(skills, config.skills.roots);
      logger.info(`agentprolog skills loaded count=${skills.length}`);
    } else {
      try {
        await skillsManager.refresh();
      } catch (error) {
        logger.warn(`agentprolog skill catalog refresh failed: ${error instanceof Error ? error.message : String(error)}`);
      }
    }

    if (config.media?.providers && Object.keys(config.media.providers).length > 0) {
      const registry = MediaRegistry.fromConfig(config.media, { logger });
      let discoveryTimer: ReturnType<typeof setTimeout> | undefined;
      try {
        await Promise.race([
          registry.discover(),
          new Promise<void>(resolve => {
            discoveryTimer = setTimeout(() => {
              logger.warn("agentprolog media discovery timed out; tools will use the empty catalog until refresh");
              resolve();
            }, 15_000);
          }),
        ]);
      } catch (error) {
        logger.warn(`agentprolog media discovery failed: ${error instanceof Error ? error.message : String(error)}`);
      } finally {
        if (discoveryTimer !== undefined) clearTimeout(discoveryTimer);
      }
      const tools: MediaTool[] = createMediaTools(registry);
      const handlers = new Map(tools.map(tool => [
        tool.spec.name,
        async (args: Record<string, unknown>, call: { sessionId?: string; cwd?: string; signal?: AbortSignal }) =>
          tool.execute(args, {
            ...(call.sessionId === undefined ? {} : { sessionId: call.sessionId }),
            ...(call.cwd === undefined ? {} : { cwd: call.cwd }),
            ...(call.signal === undefined ? {} : { signal: call.signal }),
          }),
      ] as const));
      mediaBridge = await startHostToolBridge({
        handlers,
        resolveCwd: sessionId => (sessionId === undefined ? undefined : sessionCwds.get(sessionId)),
        logger,
      });
      ctx.effect(() => () => void cleanupMedia());

      const toolsService = (ctx as unknown as { get?: (name: string) => unknown }).get?.call(ctx, "tools") as
        | { register: (definition: unknown) => () => void }
        | undefined;
      if (toolsService !== undefined && typeof toolsService.register === "function") {
        for (const tool of tools) {
          const dispose = toolsService.register({
            name: tool.spec.name,
            description: tool.spec.description,
            parameters: tool.spec.parameters,
            output: {
              schema: {},
              render: (_args: unknown, value: unknown) => [{
                type: "text",
                text: typeof value === "string" ? value : JSON.stringify(value),
              }],
            },
            timeoutMs: tool.spec.timeLimitSeconds * 1000,
            execute: async (args: unknown, exec: unknown) => {
              const execRecord = isRecord(exec) ? exec : {};
              const agent = isRecord(execRecord.agent) ? execRecord.agent : undefined;
              const sessionId = agent !== undefined && typeof agent.id === "string" ? agent.id : undefined;
              const session = agent !== undefined && isRecord(agent.session) ? agent.session : undefined;
              const header = session !== undefined && isRecord(session.header) ? session.header : undefined;
              const cwd = header !== undefined && typeof header.cwd === "string"
                ? header.cwd
                : sessionId === undefined
                  ? undefined
                  : sessionCwds.get(sessionId);
              const signal = typeof AbortSignal !== "undefined" && execRecord.signal instanceof AbortSignal
                ? execRecord.signal
                : undefined;
              return tool.execute(isRecord(args) ? args : {}, {
                ...(sessionId === undefined ? {} : { sessionId }),
                ...(cwd === undefined ? {} : { cwd }),
                ...(signal === undefined ? {} : { signal }),
              });
            },
          });
          mediaDisposers.push(dispose);
        }
      }
      await transport.request({
        version: PROTOCOL_VERSION,
        request_id: `tools-configure-${Date.now().toString(36)}`,
        session_id: "bridge",
        operation: "tools.configure",
        payload: {
          bridge: { url: mediaBridge.url, token: mediaBridge.token },
          tools: tools.map(tool => ({
            name: tool.spec.name,
            description: tool.spec.description,
            parameters: toSidecarSchema(tool.spec.parameters),
            effect: tool.spec.effect,
            time_limit_seconds: tool.spec.timeLimitSeconds,
            max_output_bytes: tool.spec.maxOutputBytes,
          })),
        },
      });
      logger.info(
        `agentprolog media tools ready tools=${tools.map(tool => tool.spec.name).join(",")} ` +
        `providers=${registry.providerSummary().map(summary => `${summary.id}:${summary.models}`).join(",")}`,
      );
    }

    const buildState = (): Record<string, unknown> => ({
      runtime: {
        protocol_version: description.payload.protocol_version,
        runtime: description.payload.runtime,
        capabilities: transport.capabilities(),
        default_mode: defaultMode,
        modes: [...AGENTPROLOG_MODES],
      },
      budgets: pickBudgets(turnOptions),
      skills: skillsManager.listSkills(),
      roots: skillsManager.listRoots(),
      sessions: runtimeState.snapshot(),
      providerCache: runtimeState.providerCacheSnapshot(),
      updated_at: new Date().toISOString(),
    });
    const service: AgentPrologService = {
      request: frame => transport.request(frame),
      describe: () => description,
      capabilities: () => transport.capabilities(),
      router: undefined as never,
      state: buildState,
    };
    disposeGui = registerAgentPrologGui(ctx, { state: buildState, skills: skillsManager, logger });
    if (disposeGui !== undefined) {
      const disposeRoute = disposeGui;
      ctx.effect(() => disposeRoute, "agentprolog.gui.route");
    }

    const router = new ModeRouter({
      defaultMode,
      onModeChange: event => {
        runtimeState.setMode(event.sessionId, event.to as AgentPrologMode);
        observeModeChange(event);
      },
      onTurnSettled: record => {
        emit("agentprolog/turn/settled", record);
        logger.info(
          `agentprolog turn session=${record.sessionId} mode=${record.mode} backend=${record.backend} ` +
          `duration_ms=${record.durationMs} cancelled=${record.cancelled}${record.error === undefined ? "" : ` error=${record.error}`}`,
        );
      },
      execute: async (request, mode) => {
        const startedAt = Date.now();
        runtimeState.markTurnStart(request.sessionId, mode);
        try {
          const outcome = await executeTurnViaBridge(transport.activeBridge!, {
            sessionId: request.sessionId,
            text: request.text,
            mode,
            options: turnOptions,
          });
          runtimeState.markTurnSuccess(request.sessionId, outcome, Date.now() - startedAt, pickBudgets(turnOptions));
          return outcome;
        } catch (error) {
          runtimeState.markTurnFailure(
            request.sessionId,
            mode,
            error instanceof Error ? error.message : String(error),
            Date.now() - startedAt,
            pickBudgets(turnOptions),
          );
          throw error;
        }
      },
    });
    (service as { router: ModeRouter }).router = router;

    const factory = new PrologAgentFactory(
      ctx,
      transport.activeBridge!,
      router,
      {
        prepareSession: (id, sessionOptions) => (sessions as {
          prepare: (id: string, options: unknown) => never;
        }).prepare(id, sessionOptions),
      },
      {
        turn: turnOptions,
        onSessionCwd: (id, cwd) => {
          if (cwd === undefined) {
            sessionCwds.delete(id);
            runtimeState.forgetSession(id);
          } else {
            sessionCwds.set(id, cwd);
            runtimeState.setCwd(id, cwd);
          }
        },
      },
    );

    // AgentRegistry.setFactory fails while the stock agent-loop is mounted —
    // the Prolog profile must have exactly one factory.
    removeFactory = (agents as { setFactory: (factory: PrologAgentFactory) => () => void }).setFactory(factory);

    const commands = (ctx as unknown as { commands?: CommandRuntime }).commands;
    if (commands && typeof commands.register === "function") {
      for (const definition of modeCommandDefinitions({
        router,
        sessionIdFor: agent => agent.id,
      })) {
        const remove = commands.register(definition);
        const previous = removeCommands;
        removeCommands = () => {
          previous?.();
          remove();
        };
      }
    } else {
      logger.warn("agentprolog: ctx.commands is unavailable; mode commands were not registered");
    }

    removeService = (ctx as unknown as { provide: (name: string, service: AgentPrologService) => () => void }).provide(SERVICE_NAME, service);
    logger.info(`agentprolog plugin ready default_mode=${defaultMode} sidecar_protocol=${description.payload.protocol_version}`);
    // Cordis treats an async apply() resolution as a dispose effect; the
    // service is exposed through ctx.provide() above, so return void.
    return;
  } catch (error) {
    try {
      removeCommands?.();
    } catch {
      // disposal best-effort during failed startup
    }
    try {
      removeService?.();
    } catch {
      // disposal best-effort during failed startup
    }
    try {
      removeFactory?.();
    } catch {
      // disposal best-effort during failed startup
    }
    try {
      disposeGui?.();
    } catch {
      // disposal best-effort during failed startup
    }
    try {
      removeEvents?.();
    } catch {
      // disposal best-effort during failed startup
    }
    await cleanupMedia();
    await transport.stop("plugin startup failed");
    throw error;
  }
}
