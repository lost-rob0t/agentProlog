:- module(agentprolog_gui_plugin,
          [ gui_browser_half/2,
            gui_slot_registration/2,
            gui_settings_namespace/1,
            gui_budget_field/2,
            gui_route/2,
            gui_route_security/1,
            gui_skill_source/2,
            gui_skill_cache_rule/1,
            gui_context_ledger_field/2,
            gui_host_mount_requirement/1
          ]).

/* Verified 2026-12-28 in worktree agentprolog-feat-dsh-gui-budgets-skills:
   unit tests, sidecar plunit, and live DSH Web at 127.0.0.1:8765. */

% DSH discovers a plugin's browser half by resolving the mounted entry
% package name's package.json; a bare file:// entry serves no client bundle.
gui_host_mount_requirement(package_name_mounted).
gui_browser_half(package, '@agentprolog/dsh').
gui_browser_half(exports_client, './client.js').

gui_slot_registration(settings.section, 'agentprolog').
gui_slot_registration('conversation.composer.dock', 'agentprolog-context').
gui_slot_registration('conversation.session.header.actions', 'agentprolog-mode').

gui_settings_namespace('agentprolog').
gui_budget_field(maxRecursionDepth, integer_min_1).
gui_budget_field(maxIterations, integer_min_1).
gui_budget_field(maxModelCalls, integer_min_1).
gui_budget_field(maxToolCalls, integer_min_1).
gui_budget_field(maxTotalTokens, integer_min_1).
gui_budget_field(timeLimit, positive_seconds).

gui_route('/agentprolog/state', get).
gui_route('/agentprolog/skills/load-dir', post).
gui_route('/agentprolog/skills/load-git', post).
gui_route('/agentprolog/skills/load-url', post).
gui_route('/agentprolog/skills/reset', post).
gui_route_security(loopback_host_and_remote_only).

gui_skill_source(directory, canonical_skill_load_boundary).
gui_skill_source(git_url, shallow_clone_then_canonical_skill_load_boundary).
gui_skill_source(raw_url, materialized_skill_md_then_canonical_skill_load_boundary).
gui_skill_cache_rule('~/.local/state/agentprolog/skills or $AGENTPROLOG_SKILLS_CACHE').

gui_context_ledger_field(tokens, context.ledger.total_tokens).
gui_context_ledger_field(limit, context.ledger.limit).
gui_context_ledger_field(remaining, context.ledger.remaining_tokens).
gui_context_ledger_field(pressure, context.context_pressure).
gui_context_ledger_field(omitted_units, context.omitted_units).

% The plugin logs request/context with the ledger limit as contextWindow so
% DSH's token-meter contextPressure projection renders the built-in meter.
gui_context_ledger_field(dsh_request_context_window, context.ledger.limit).
