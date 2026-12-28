# AgentProlog architecture

AgentProlog is a symbolic coding-agent layer composed into DeepSeek Harness (DSH) as one out-of-tree plugin. DSH owns the harness: sessions, model providers, tools, filesystem/shell capabilities, approvals, cancellation, and durable events. AgentProlog owns reasoning-mode selection and Prolog/RLM orchestration. [prolog-rlm](https://github.com/lost-rob0t/prolog-rlm) owns canonical execution semantics through its public APIs.

## Composition

```text
DSH runtime (dsh-base profile)             agentProlog TUI (packages/tui, pnpm run dev)
   |                                        |
   +-- agentProlog plugin (packages/agentprolog)
   |       |
   |       +-- ModeRouter          one authoritative backend decision per turn
   |       +-- mode commands       /direct  /direct-rlm  /symbolic  /symbolic-recursive
   |       +-- adapters            mode -> canonical sidecar request shaping
   |       +-- skills              skill roots -> confined runtime catalog
   |       +-- PrologAgentFactory  the single DSH AgentFactory
   |       +-- SidecarTransport    persistent NDJSON/stdio bridge
   |
   +-- Prolog sidecar (prolog/agentprolog_dsh_sidecar.pl)
           |
           +-- public prolog-rlm APIs (rlm_conversation, rlm_completion,
               rlm_skill, rlm_chain)
```

The TUI and the DSH plugin are two frontends over one canonical runtime: both drive the same sidecar protocol, ModeRouter, and skill catalog. The TUI owns presentation only — it never re-implements turn, mode, or skill semantics.

## Module map

| Module | Responsibility |
| --- | --- |
| `src/modes.ts` | The closed mode set (`direct`, `direct-rlm`, `symbolic`, `symbolic-recursive`) and validation. |
| `src/router.ts` | Session-scoped mode state and the single `executeTurn` dispatch point. |
| `src/commands.ts` | The three slash commands as DSH `CommandDefinition`s; handlers perform router transitions and return `Mode: <mode>` results. |
| `src/adapters.ts` | Typed boundary to the sidecar: canonical turn payloads per mode, structured failure classification, recursion-ceiling forwarding. |
| `src/bridge.ts` | Request/response correlation, cancelled/error rejection, monotonic runtime events. |
| `src/sidecar.ts` | Process lifecycle for the persistent Prolog sidecar; fail-closed on exit, malformed output, and protocol mismatch. |
| `src/skills.ts` (plugin) | Skill roots → the runtime's confined `rlm_skill` catalog (`skill.load`/`skill.list`/`skill.reset` ops); offered to every turn via the completion `skill_catalog` option. |
| `src/agent-factory.ts` | DSH `Agent`/`AgentFactory` backed by the sidecar; one DSH user turn maps to one canonical Prolog-RLM trajectory. |
| `src/plugin.ts` | Cordis `apply()`: compatibility pin check, sidecar startup, factory registration, command registration, settings namespace, plugin GUI route, service provisioning, cleanup. |
| `src/budgets.ts` | Durable `agentprolog` budget settings schema and live per-turn option mapping. |
| `src/context.ts` | Parses canonical Prolog-RLM context ledger telemetry for the GUI meters. |
| `src/runtime-state.ts` | Per-session mode/usage/context projection served to the browser plugin. |
| `src/skills-manager.ts` | Directory, git-clone, and raw-URL skill source admission through the sidecar skill boundary. |
| `src/gui.ts` | Loopback-only plugin route (`/agentprolog`) for state and skill actions. |
| `client.js` | Browser half (`dsh.client`): settings section, composer context meter, session mode controls. |
| `src/protocol.ts` | NDJSON frame vocabulary and validation shared with the sidecar. |

## Turn flow

```text
user turn (DSH)
   -> PrologBackedAgent.runTurn
   -> ModeRouter.executeTurn            (mode resolved from session state)
   -> adapter shapes session.turn       (mode + text + explicit ceilings)
   -> sidecar dispatches by mode:
        direct                -> native managed loop, no rlm, recursion depth 0
        direct-rlm            -> native managed loop with recursion depth 2
        symbolic              -> runtime default direct-or-plan supervisor
        symbolic-recursive    -> child symbolic capabilities + explicit depth budget
   -> rlm_conversation_runtime:conversation_turn (canonical trajectory)
   -> structured reply (ok | error | cancelled) or runtime events
   -> DSH session events (assistant/message, turn/end)
```

## Termination controls

Recursion and iteration ceilings are owned by Prolog-RLM's budget system and enforced inside the runtime; the sidecar forwards explicit ceilings (`max_recursion_depth`, `max_iterations`, and friends) from the plugin payload and rejects non-conforming values before any provider call. Direct mode makes symbolic recursion structurally impossible (no `rlm` capability, depth 0). Cancellation flows DSH `agent.cancel()` (or the TUI's Ctrl+C) -> `session.cancel` -> the Prolog cancellation token, and settles the turn as aborted — it never leaves a zombie trajectory.

## Failure semantics

Everything fails closed: unknown modes, malformed frames, harness pin mismatch, sidecar crash, protocol mismatch, and unsupported providers surface as structured errors with codes. There is no silent fallback from symbolic modes to direct execution.

## Scoping and observability

The router instance is owned by the plugin; state is keyed by DSH session id and dropped on agent disposal. Observability is emitted as Cordis events (`agentprolog/mode/change`, `agentprolog/turn/settled`, `agentprolog/runtime/event`) and structured log lines carrying `mode`, `session`, `backend`, `duration`, and `cancelled` — never prompts or secrets.
