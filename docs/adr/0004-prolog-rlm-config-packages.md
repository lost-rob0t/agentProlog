# 0004: Adopt upstream prolog-rlm configuration packages

Status: accepted for this product slice (2026-11-12).
Source: operator request / issue #71 `Adopt upstream prolog-rlm configuration packages (settings, hooks, named agents)`.

## Analysis

AgentProlog already has an explicitly trusted configuration loader
(`prolog/agentprolog_config.pl`) with project/plugin/pack trust, ceilings,
schema/tool validation and session binding. Upstream `prolog-rlm` at
`c54fcfd2bebf1dca9a1eb95fc3afad25feed8f57` adds `rlm_config`: closed settings
with provenance, ordered trusted hooks, named agent definitions and
package-scoped load/reuse/unload/rollback declarations.

Keeping a product-only configuration runtime as the sole authority would fork
semantics (provenance, rollback, ordered hooks) that belong in the runtime.

## Design

- Pin `prolog-rlm` in `flake.nix`/`flake.lock` to
  `c54fcfd2bebf1dca9a1eb95fc3afad25feed8f57`.
- Every explicitly admitted source (plugin, local pack entrypoint, explicitly
  trusted project file) becomes one upstream package
  `agentprolog_source_<Module>`, declared through the multifile
  `rlm_config:config_package/2` and loaded only with `config_load_package/2`.
  The package loader applies the validated layer: ordinary settings via
  `config_set/3` (`agentprolog:<key>`), hooks via `config_add_hook/4`, named
  agents via `config_define_agent/3`. `config_snapshot/1` shows package
  provenance; a downstream validation failure unloads the package.
- Existing entrypoints stay stable: `agentprolog_config/1` (product/plugin/
  project), `agentprolog_options/1` (operator), `agentprolog_skills([...])`
  (inert data), `--config`, `--plugin`, `--package`, `--trust-project`,
  `--agent`, grants and budget flags. No files are rewritten.
- Product policy stays downstream in AgentProlog: explicit operator/project
  trust, duplicate-source/module checks, capability ceilings, budget narrowing
  for layers and named agents, schema/tool validation, skill path resolution,
  session config binding and source hashes. Configuration remains trusted host
  Prolog; it is never loaded from model output, wire frames, KB content or
  ambient directories.
- After source layers merge and named-agent selection finishes,
  `sync_effective_hooks/1` reconciles the upstream hook registry with the final
  effective hook map: same-name hooks follow downstream later-layer-wins
  replacement, each effective hook has exactly one upstream handler, and
  `artifact_hook/3` executes it through `rlm_config:config_run_hooks/3`. The
  artifact closure keeps its `call(Closure, Result, Decision)` contract; the
  upstream handler maps that to `ok(Decision)` or
  `error(artifact_hook_failed)`. Generic `run_config_hook/3` runs any
  registered upstream hook chain. A failed load resets upstream runtime state
  and unloads modules consulted during the attempt. `config_load_package`
  reuse/unload/rollback semantics come from upstream.

## Acceptance and limits

Required: existing Prolog/JS/documentation/Nix checks plus focused regression
tests in `test/agentprolog_rlm_config_test.pl` covering package load/unload
and provenance, reload stability, failed-validation rollback, upstream hook
ordering/rejection, named-agent provenance with narrowed capabilities/budget,
session identity mismatch and operator config compatibility. Live provider
acceptance is out of scope and unchanged. No ambient config discovery or
model-callable config mutation is introduced.
