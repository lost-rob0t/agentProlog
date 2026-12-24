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
           downstream_stream_transport/2]).

:- use_module('sidecar_modes.pl').
:- use_module('tool-runtime-contract.pl').
:- use_module('verification_workflow.pl').
:- use_module('streaming-boundary.pl').
