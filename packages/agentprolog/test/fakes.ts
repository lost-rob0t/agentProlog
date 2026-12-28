import { CommandId, type CommandDefinition, type CommandResult } from "@deepseek-ai/dsh-commands";

/** Minimal recording stand-in for the DSH services the plugin consumes. */
export interface FakeCommandRegistry {
  readonly registered: CommandDefinition[];
  register: (definition: CommandDefinition) => () => void;
  /** Dispatch by command name; returns the handler's result. */
  dispatch: (name: string, agent: { id: string }, rawInput?: string) => Promise<CommandResult>;
}

export interface FakeAgentRegistry {
  readonly factories: unknown[];
  setFactory: (factory: unknown) => () => void;
}

export interface FakeSessionService {
  prepare: (id: string, options?: unknown) => FakeSession;
  readonly sessions: Map<string, FakeSession>;
}

export interface FakeSession {
  readonly id: string;
  readonly header: { seedLength: number };
  readonly events: Array<{ type: string; data: unknown; seq: number }>;
  options?: unknown;
  append: (type: string, data: unknown, options?: unknown) => { type: string; data: unknown };
  snapshotEvents: () => readonly { type: string; data: unknown; seq: number }[];
  ownEvents: () => readonly { type: string; data: unknown; seq: number }[];
}

export interface FakeSettingsScope {
  readonly get: () => unknown;
  readonly watch: (callback: (next: unknown) => void) => () => void;
}

export interface FakeSettingsService {
  readonly registrations: Map<string, { base: unknown; schema: (value: unknown) => unknown; scope: FakeSettingsScope; value: unknown }>;
  register: (ns: string, schema: (value: unknown) => unknown, options?: { base?: unknown }) => FakeSettingsScope;
  update: (ns: string, patch: Record<string, unknown>) => void;
}

export interface FakeWebServer {
  readonly routes: Array<{ kind: string; path: string; handler: (req: unknown, res: unknown) => void | Promise<void> }>;
  register: (route: { kind: string; path: string; handler: (req: unknown, res: unknown) => void | Promise<void> }) => () => void;
}

export interface FakeContextOptions {
  readonly withCommands?: boolean;
  readonly withAgents?: boolean;
  readonly withSessions?: boolean;
  readonly withSettings?: boolean;
  readonly withWebServer?: boolean;
}

export interface FakeContext {
  effects: Array<() => void>;
  services: Map<string, unknown>;
  events: Array<{ name: string; args: unknown[] }>;
  effect: (body: () => unknown, label?: string) => void;
  provide: (name: string, service: unknown) => () => void;
  get: (name: string) => unknown;
  emit: (name: string, ...args: unknown[]) => void;
  logger: { info: (message: string) => void; warn: (message: string) => void };
  commands?: FakeCommandRegistry;
  agents?: FakeAgentRegistry;
  sessions?: FakeSessionService;
  settings?: FakeSettingsService;
  webServer?: FakeWebServer;
}

let seq = 0;

export function makeFakeSession(id: string): FakeSession {
  const session: FakeSession = {
    id,
    header: { seedLength: 0 },
    events: [],
    append(type, data) {
      seq += 1;
      const event = { type, data, seq };
      session.events.push(event);
      return event;
    },
    snapshotEvents() {
      return [...session.events];
    },
    ownEvents() {
      return [...session.events];
    },
  };
  return session;
}

export function makeFakeSettings(): FakeSettingsService {
  const registrations: FakeSettingsService["registrations"] = new Map();
  const resolve = (registration: { base: unknown; schema: (value: unknown) => unknown }, user: Record<string, unknown> | undefined) => {
    const base = typeof registration.base === "object" && registration.base !== null ? registration.base as Record<string, unknown> : {};
    return registration.schema({ ...base, ...(user ?? {}) });
  };
  return {
    registrations,
    register(ns, schema, options = {}) {
      const watchers = new Set<(next: unknown) => void>();
      const registration = { base: options.base, schema, value: undefined as unknown, scope: undefined as unknown as FakeSettingsScope };
      registration.value = resolve(registration, undefined);
      registration.scope = {
        get: () => registration.value,
        watch(callback) {
          watchers.add(callback);
          return () => watchers.delete(callback);
        },
      };
      (registration as unknown as { watchers: Set<(next: unknown) => void> }).watchers = watchers;
      registrations.set(ns, registration);
      return registration.scope;
    },
    update(ns, patch) {
      const registration = registrations.get(ns);
      if (!registration) throw new Error(`unknown fake settings namespace: ${ns}`);
      registration.value = resolve(registration, patch);
      const watchers = (registration as unknown as { watchers?: Set<(next: unknown) => void> }).watchers;
      for (const watcher of watchers ?? []) watcher(registration.value);
    },
  };
}

export function makeFakeWebServer(): FakeWebServer {
  const routes: FakeWebServer["routes"] = [];
  return {
    routes,
    register(route) {
      routes.push(route);
      return () => {
        const index = routes.indexOf(route);
        if (index >= 0) routes.splice(index, 1);
      };
    },
  };
}

export function makeFakeContext(options: FakeContextOptions = {}): FakeContext {
  const { withCommands = true, withAgents = true, withSessions = true, withSettings = false, withWebServer = false } = options;
  const ctx: FakeContext = {
    effects: [],
    services: new Map(),
    events: [],
    effect(body) {
      // Mirror the real contract: the body runs at load; its return value is
      // the cleanup disposer.
      const cleanup = body();
      if (typeof cleanup === "function") ctx.effects.push(cleanup as () => void);
    },
    provide(name, service) {
      ctx.services.set(name, service);
      return () => ctx.services.delete(name);
    },
    get(name) {
      return ctx.services.get(name);
    },
    emit(name, ...args) {
      ctx.events.push({ name, args });
    },
    logger: {
      info: () => undefined,
      warn: () => undefined,
    },
  };
  if (withSettings) {
    ctx.settings = makeFakeSettings();
    ctx.services.set("settings", ctx.settings);
  }
  if (withWebServer) {
    ctx.webServer = makeFakeWebServer();
    ctx.services.set("webServer", ctx.webServer);
  }
  if (withCommands) {
    const registered: CommandDefinition[] = [];
    ctx.commands = {
      registered,
      register(definition) {
        registered.push(definition);
        return () => {
          const index = registered.indexOf(definition);
          if (index >= 0) registered.splice(index, 1);
        };
      },
      async dispatch(name, agent, rawInput = "") {
        const definition = registered.find(command => command.name === name);
        if (!definition) return { kind: "error", text: `unknown command: ${name}` };
        return definition.handler({
          commandId: `cmd-test-${name}` as CommandId,
          agent: agent as never,
          rawInput,
          attachments: [],
          signal: new AbortController().signal,
        });
      },
    };
  }
  if (withAgents) {
    const factories: unknown[] = [];
    ctx.agents = {
      factories,
      setFactory(factory) {
        factories.push(factory);
        return () => {
          const index = factories.indexOf(factory);
          if (index >= 0) factories.splice(index, 1);
        };
      },
    };
  }
  if (withSessions) {
    const sessions = new Map<string, FakeSession>();
    ctx.sessions = {
      sessions,
      prepare(id, sessionOptions) {
        const session = makeFakeSession(id);
        session.options = sessionOptions;
        sessions.set(id, session);
        return session;
      },
    };
  }
  return ctx;
}

export const HARNESS = Object.freeze({
  version: "0.1.2-rc.1",
  revision: "a66e4702047846cdaa10c66c9d3df3951f5ea70d",
});
