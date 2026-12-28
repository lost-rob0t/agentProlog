:- module(agentprolog_kb,
          [mode_inherits_runtime_options/2,
           sidecar_tool_runtime_requirement/2,
           sidecar_effect_authority_requirement/2,
           dsh_tool_event_invariant/2,
           dsh_tool_ui_presentation/2,
           capability_tool_contract/3,
           suite_prerequisite/2,
           upstream_stream_contract/3,
           upstream_stream_projection/3,
           downstream_stream_transport/2,
           media_provider_adapter/3,
           media_discovery_endpoint/3,
           media_generation_endpoint/3,
           media_tool_effect/2,
           media_bridge_contract/2,
           gui_browser_half/2,
           gui_slot_registration/2,
           gui_settings_namespace/1,
           gui_budget_field/2,
           gui_route/2,
           gui_route_security/1,
           gui_skill_source/2,
           gui_skill_cache_rule/1,
           gui_context_ledger_field/2,
           gui_host_mount_requirement/1,
           mode_grants_context_operations/1,
           mode_has_rlm_capability/2]).

:- use_module('sidecar_modes.pl').
:- use_module('tool-runtime-contract.pl').
:- use_module('verification_workflow.pl').
:- use_module('streaming-boundary.pl').
:- use_module('media_providers.pl').
:- use_module('gui_plugin.pl').
:- include('architecture.pl').
:- include('tooling.pl').
