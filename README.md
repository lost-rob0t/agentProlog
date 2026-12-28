# AgentProlog

**Prolog-RLM coding-agent layer as a DeepSeek Harness plugin.**

AgentProlog makes [Prolog-RLM](https://github.com/lost-rob0t/prolog-rlm) the canonical symbolic reasoning runtime behind the [DeepSeek Harness (DSH)](https://github.com/deepseek-ai/deepseek-harness) agent harness. DSH keeps owning sessions, model providers, tools, approvals, cancellation, and durable events; AgentProlog owns reasoning-mode selection and symbolic orchestration through one authoritative mode router.

```text
            optional DSH TUI (see docs/adr/0001-dsh-tui-selection.md)
                             |
                             v
                +------------------------+
                |   DeepSeek Harness     |   sessions, tools, approvals,
                |   (dsh --profile ...)  |   model providers, events
                +------------------------+
                             |
                agentProlog DSH plugin
                packages/agentprolog
                             |
        +--------------------+--------------------+
        |          mode router + skills           |
        |  /direct  /symbolic  /symbolic-recursive|
        +--------------------+--------------------+
                             |
                     Prolog sidecar (NDJSON/stdio)
                             |
                     public prolog-rlm APIs
                             ^
                             |
                agentProlog TUI (packages/tui)
                pnpm run dev — terminal frontend over
                the same canonical protocol
```

## Quick start: the terminal frontend

```sh
direnv allow        # or: nix develop
pnpm run dev
```

This builds the workspace and launches the AgentProlog TUI over the Nix-pinned Prolog-RLM sidecar — the same canonical runtime, bridge protocol, mode router, and skill catalog the DSH plugin uses. The TUI is a frontend, not a second runtime.

| Input | Effect |
| --- | --- |
| `/direct` `/symbolic` `/symbolic-recursive` | Switch the session's reasoning mode (canonical router transition) |
| `/mode [name]` | Show or set the reasoning mode |
| `/skills` | List skills loaded into the runtime catalog |
| `/clear` `/quit` | Clear the transcript / exit |
| any other text | Submitted as one canonical Prolog-RLM turn in the current mode |

Ctrl+C cancels a running turn (`session.cancel` → the Prolog cancellation token); Ctrl+C or Ctrl+D on idle exits. Model selection comes from `AGENTPROLOG_MODEL` or `OPENROUTER_MODEL`; a live turn additionally needs an OpenRouter-compatible key in the environment (`.env` is loaded automatically).

### Skills

Skills are prolog-rlm's confined `SKILL.md` packages, loaded into the runtime catalog and offered to every turn as prompt units — they never gain execution authority. The TUI loads `AGENTPROLOG_SKILLS` roots (colon-separated, `external`) plus `./skills` (project) at startup; the DSH plugin takes them via config `skills.roots`. `/skills` lists what is loaded.

## Web GUI: budgets, context meter, and skills

The plugin ships a browser half (`packages/agentprolog/client.js`, declared via
`dsh.client` and `exports["./client"]`) that DSH composes through the normal
plugin roster. Mount the plugin by package name so the client-modules scanner
can resolve its package metadata; no DSH core files are patched.

- **Budgets** — the Host registers the `agentprolog` settings namespace with
  optional `maxRecursionDepth`, `maxIterations`, `maxModelCalls`,
  `maxToolCalls`, `maxTotalTokens`, and `timeLimit` fields. The AgentProlog
  settings section edits them live; saved values are forwarded on every turn
  payload. Clearing a field re-inherits the composition defaults.
- **Context meter** — the sidecar returns the canonical Prolog-RLM context
  ledger on every turn (`context` in the turn response and `session.inspect`).
  The plugin logs `request/context` capacity into the DSH session log so the
  built-in context meter renders occupancy, and adds a Prolog-RLM composer dock
  plus settings-section meters with token/limit/pressure readings. Session
  header mode buttons switch `/direct`, `/symbolic`, and `/symbolic-recursive`
  through the existing commands.
- **Provider cache hits** — normalized provider usage preserves prompt cache
  reads/writes for every pinned Prolog-RLM provider family (OpenRouter,
  NanoGPT, generic OpenAI-compatible, Z.AI Coding/Responses/Anthropic). The
  plugin accumulates per-provider turns, cache hits, cache writes, hit rate,
  uncached input, and output across sessions in `/agentprolog/state`, and the
  settings section renders a per-provider cache table plus per-session cache
  readings in the context meters and composer dock.
- **Skills** — the settings section lists the loaded catalog and loads skills
  from a local directory, a git repository URL (shallow clone into
  `~/.local/state/agentprolog/skills`), or a raw `SKILL.md` URL. Every source is
  admitted through the sidecar's confined `rlm_skill` boundary. The plugin-owned
  `/agentprolog` route is loopback-only because skill sources touch the
  filesystem and network.

## Reasoning modes

One session-scoped router resolves exactly one backend per turn. Mode transitions are canonical state changes performed by real DSH commands — the model never interprets them.

| Command | Mode | Execution |
| --- | --- | --- |
| `/direct` | `direct` | Bounded non-symbolic turn through the canonical Prolog-RLM conversation boundary. No symbolic planning, no recursion: the sidecar grants no `rlm` capability and caps recursion depth at 0. |
| `/symbolic` | `symbolic` | The Prolog-RLM direct-or-plan supervisor: typed symbolic plans, one recursion level (runtime defaults). |
| `/symbolic-recursive` | `symbolic-recursive` | Bounded recursive RLM decomposition: child plans may select symbolic work, with an explicit `max_recursion_depth` budget on top of Prolog-RLM's own iteration/budget ceilings. |

The default mode is `direct`. Modes are validated against a closed set; unknown modes are rejected, never coerced. Symbolic failures propagate as structured, fail-closed errors — there is **no** silent fallback to direct mode.

## Installation and development

Everything runs through the Nix flake — Node, pnpm, SWI-Prolog, and the pinned prolog-rlm pack closure:

```sh
direnv allow                      # or: nix develop
pnpm install
pnpm build && pnpm test
```

The sidecar binary is flake-provided (`nix build .#agentprolog-sidecar`); the dev shell exposes it as `agentprolog-sidecar` on `PATH` with `SWIPL_PACK_PATH` pointed at the pinned prolog-rlm pack.

### Composing into a DSH profile

```sh
dsh plugin --profile agentprolog add <path-or-package-of-packages/agentprolog>
export AGENTPROLOG_DSH_PLUGIN=@agentprolog/dsh   # package installed into the DSH profile
export AGENTPROLOG_SIDECAR=$(nix build .#agentprolog-sidecar --print-out-paths)/bin/agentprolog-sidecar
dsh --profile agentprolog --patch profiles/agentprolog.patch.yml
```

The profile patch disables only the stock `agent-loop` row (exactly one `AgentFactory` remains authoritative) and mounts the AgentProlog plugin with the pinned harness identity. DSH provider/model selection stays in DSH settings; the sidecar's model is configurable through plugin `defaults.model`.

## Headless operation and testing

The plugin has no TUI dependency. Headless coverage:

- `pnpm test` — the full unit suite (router isolation, mode commands, adapter payload shaping, bridge correlation, fail-closed transport).
- `packages/agentprolog/test/headless.integration.test.ts` — drives the real Prolog sidecar process (set `AGENTPROLOG_SIDECAR`; the dev shell sets it for you) through describe/start/mode/inspect/cancel paths without any API key.
- `nix flake check` — pure checks: pinned prolog-rlm pack load, sidecar protocol smoke, and mode-validation fail-closed behavior.

A live model turn additionally needs an OpenRouter-compatible key in the environment (see `.env.example`); everything else — composition, command dispatch, mode transitions, approvals rendering — works keyless.

## How mode state is scoped

`ModeRouter` is owned by the plugin instance (one per composed profile) and keys mode state by DSH session id. Concurrent sessions cannot observe or leak each other's modes; disposing an agent forgets its state. There is no process-global singleton. Mode changes and turn settlements are emitted as `agentprolog/mode/change` and `agentprolog/turn/settled` events plus structured log lines (`mode`, `session`, `backend`, `duration`, `cancelled`) — never prompts or secrets.

## Model text events

The sidecar uses Prolog-RLM's trusted `text_delta_handler` for every model call. It emits ordered `message_started`, `text_delta`, and `message_completed` NDJSON events between `turn_started` and `turn_finished`. Each event has a `run_id`, monotonic `sequence`, and `data.message_id`; model events also carry `operation`, `depth`, and `call_seq` so callers can distinguish planner text from other model calls. A cancelled or failed stream may end after a partial delta without `message_completed`; the final turn response remains authoritative. The DSH plugin forwards these events on `agentprolog/runtime/event` for observers.

The TUI and DSH assistant message display the validated final answer once. Planner deltas can contain protocol JSON, including in direct mode, so they are not rendered as assistant text. Incremental answer display needs an upstream projection that identifies user-facing answer text separately from planner and child model output.

## Media generation tools

Providers are declared in plugin config under `media.providers`. Each route selects a built-in adapter with `type` (defaulting to the route key), auto-discovers its image/audio/video catalog at startup, and exposes the generic `media_list_models`, `generate_image`, `generate_video`, and `generate_audio` tools to both DSH and the Prolog sidecar:

```yaml
media:
  providers:
    nanogpt:
      type: nanogpt
      apiKeyEnv: NANOGPT_API_KEY
  outputDir: generated/media
```

NanoGPT discovery calls the public catalog endpoints (no key required); generation resolves the key from `apiKeyEnv` and writes workspace-confined files under `outputDir`. Set `discover: false` and provide `models` to pin a catalog manually. Generated tools are registered in DSH and forwarded to the sidecar over a token-authenticated loopback bridge; `tools.configure` installs them into the sidecar's `rlm_tool` registry with `read` (listing) or `network_write` (generation) effects. `media_list_models` can refresh discovery on demand.

## Known limitations

- Steer/inject and maintenance operations are not implemented yet and fail closed. Persisted sessions resume through DSH session persistence (`sessionPersistence.prepare`) and continue serving turns.
- The canonical sidecar runtime speaks to an OpenAI-compatible provider (OpenRouter or NanoGPT; `defaults.provider` / `defaults.model` select it); DSH-side provider selection applies to DSH surfaces.
- DSH compatibility is pinned fail-closed to `0.1.1-rc.2` (see `packages/agentprolog/src/compatibility.ts`); bump both sides together with the flake's prolog-rlm pin.
- The built-in TUI presents final answers; the optional DSH TUI selection is documented in [docs/adr/0001-dsh-tui-selection.md](docs/adr/0001-dsh-tui-selection.md).

## Repository layout

```text
packages/agentprolog/    the DSH plugin (TypeScript): router, commands, adapters, bridge, transport, skills
packages/tui/            the terminal frontend (pnpm run dev) over the same canonical protocol
prolog/                  the persistent Prolog sidecar (public prolog-rlm APIs only)
profiles/                official DSH profile overlay (disables stock agent-loop, mounts the plugin)
flake.nix                toolchain, sidecar package, keyless checks
docs/adr/                decision records (TUI selection)
```
