:- module(agentprolog_tool_contracts,
          [ sidecar_tool_runtime_requirement/2,
            sidecar_effect_authority_requirement/2,
            dsh_tool_event_invariant/2,
            dsh_tool_ui_presentation/2,
            capability_tool_contract/3
          ]).

/* Verified against installed prolog-rlm 51d2530 and DSH 0.1.1-rc.2 sources
   on 2026-12-23. These are the contracts the sidecar host-tool bridge
   (prolog/agentprolog_tools.pl) implements; media tool specifics live in
   media_providers.pl. */

% Prolog-RLM tool registry requirements for model-selected tool execution.
sidecar_tool_runtime_requirement(register_schema,
    'schema must declare name, capability tool(Name), effect, arguments, result, limits').
sidecar_tool_runtime_requirement(capability,
    'capabilities must include tool(Name) to invoke a registered tool').
sidecar_tool_runtime_requirement(direct_native_tools,
    'completion options must include tool_registry(Registry) and capabilities tool(Name)').
sidecar_tool_runtime_requirement(symbolic_plan_tools,
    'plan step tool(Name,Args,Bind) uses tool_registry_runtime_tools and needs capability tool(Name)').
sidecar_tool_runtime_requirement(invocation_options,
    'session_id option becomes tool authority context session(SessionId)').
sidecar_tool_runtime_requirement(read_effect,
    'read tools are authorized immediately without an effect store').
sidecar_tool_runtime_requirement(effectful_tools,
    'effect_prepare requires open rlm_effect_store_open and non-approve_diff authority to execute').
sidecar_tool_runtime_requirement(provider_tool_projection,
    'native schemas are projected only when tool_registry(Registry) is supplied').

sidecar_effect_authority_requirement(store,
    'effectful tool without open store fails with kind effect_store_required').
sidecar_effect_authority_requirement(approve_diff,
    'effectful call returns approval_required pending and does not execute').
sidecar_effect_authority_requirement(allow_session,
    'effectful call executes under session(SessionId) when authority is allow_session').
sidecar_effect_authority_requirement(handler_binding,
    'effect_adapter_submit recovers live registry binding by registry id from attempt metadata').

% DSH session event-log invariants for rendering sidecar tool lifecycle.
dsh_tool_event_invariant(tool_call,
    'requires open turn/step and data turn,step,callId,name,arguments JSON string').
dsh_tool_event_invariant(tool_result,
    'requires open step, surfaceOp append, prior matching tool/call, sourceEventSeqs citing it').
dsh_tool_event_invariant(tool_result_message,
    'createToolResultMessage has role user, source kind tool, one tool-result block').
dsh_tool_event_invariant(step_boundary,
    'step/end clears pending calls so tool events must be emitted before step/end').

dsh_tool_ui_presentation(tool_call,
    'generic tool card rendered from tool/call and matching tool/result').
dsh_tool_ui_presentation(code_dispatch,
    'optional log-only events tool/code-dispatch-start and tool/code-dispatch keyed by rootCallId,parentCallId,subCallId').

% Named tool expectations for the four requested agent capabilities.
capability_tool_contract(file_read_write, read_write_effect_tools,
    'workspace-relative paths reject traversal, absolute, backslash, NUL, and symlink escapes').
capability_tool_contract(project_kb, read_effect_tool,
    'bounded query over workspace .prolog/kb without mutation').
capability_tool_contract(symbolic_math, read_effect_tool,
    'pure bounded Prolog expression evaluation with no shell or network side effects').
capability_tool_contract(code_mode, process_effect_tool,
    'bounded workspace-confined execution with time and output limits').
