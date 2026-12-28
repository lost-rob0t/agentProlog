:- use_module('agentprolog_dsh_sidecar.pl', []).
:- use_module(library(plunit)).
:- use_module(library(filesex)).
:- use_module(library(http/http_dispatch)).
:- use_module(library(http/http_server)).
:- use_module(library(http/http_json)).
:- use_module(library(http/json)).

:- dynamic fixture_sse_body/1.

:- http_handler(root(sse), fixture_sse_handler, [method(post)]).
:- http_handler(root(bridge_invoke), bridge_fixture_handler, [method(post)]).

fixture_sse_handler(_) :-
    fixture_sse_body(Body),
    format('Content-type: text/event-stream\n\n~s', [Body]).

bridge_fixture_handler(Request) :-
    http_read_json_dict(Request, Dict),
    (   get_dict(session_id, Dict, SessionId)
    ->  true
    ;   SessionId = none
    ),
    reply_json_dict(_{ok:true,
                      value:_{path:"generated/media/test.png",
                              model:Dict.args.model,
                              tool:Dict.name,
                              session:SessionId}}).

with_fixture_server(Body, Goal) :-
    setup_call_cleanup(
        assertz(fixture_sse_body(Body)),
        setup_call_cleanup(http_server(http_dispatch, [port(Port)]),
                           call(Goal, Port),
                           http_stop_server(Port, [])),
        retractall(fixture_sse_body(_))).

with_bridge_server(Goal) :-
    setup_call_cleanup(http_server(http_dispatch, [port(Port)]),
                       call(Goal, Port),
                       http_stop_server(Port, [])).

bridge_invoke_case(Port) :-
    format(atom(URL), 'http://127.0.0.1:~d/bridge_invoke', [Port]),
    bridge_tool_specs(Tools),
    agentprolog_tools:runtime_open,
    agentprolog_tools:configure_bridge(URL, "bridge-token", Tools, ConfigureOutcome),
    assertion(ConfigureOutcome == ok([generate_image])),
    agentprolog_tools:tool_registry(Registry),
    rlm_authority:rlm_set_authority(session("bridge-session"), allow_session, _),
    rlm_tool:tool_invoke(Registry,
                         [tool(generate_image)],
                         generate_image,
                         _{prompt:"cat", model:"kling-image-v4"},
                         [session_id("bridge-session")],
                         Outcome,
                         Trace),
    Outcome = ok(Execution),
    assertion(Execution.value.path == "generated/media/test.png"),
    assertion(Execution.value.tool == "generate_image"),
    assertion(Trace.status == ok),
    assertion(Trace.authority == allow_session),
    agentprolog_tools:runtime_close.

bridge_tool_specs([
    _{name:"generate_image",
      description:"Generate an image through the host bridge",
      effect:"network_write",
      parameters:_{type:"object",
                   required:["prompt"],
                   additional_properties:false,
                   properties:_{prompt:_{type:"string"},
                                 model:_{type:"string"},
                                 kind:_{type:"string", enum:["image", "video"]},
                                 references:_{type:"array",
                                              items:_{type:"string"}}}},
      time_limit_seconds:5,
      max_output_bytes:65536}
]).

direct_planner_fixture_body(Body) :-
    Chunk = _{id:"stream-1", model:"fixture",
              choices:[_{index:0,
                         delta:_{role:assistant,
                                 content:"{\"mode\":\"direct\",\"answer\":\"Hello\"}"},
                         finish_reason:stop}]},
    with_output_to(string(Json), json_write_dict(current_output, Chunk, [width(0)])),
    format(string(Body), 'data: ~s~ndata: [DONE]~n', [Json]).

fixture_conversation_turn(Output, Outcome, Port) :-
    format(atom(Endpoint), 'http://127.0.0.1:~d/sse', [Port]),
    Provider = provider(openai_compatible,
                        [endpoint(Endpoint), credential(none), model(fixture)]),
    Frame = _{session_id:"session-direct", request_id:"turn-direct"},
    agentprolog_dsh_sidecar:base_completion_options(token_direct, Frame, Provider, Base),
    agentprolog_dsh_sidecar:mode_options("direct", openai_compatible, Base, Options),
    rlm_conversation:conversation_store_open(memory, ok(Store)),
    setup_call_cleanup(
        rlm_conversation:conversation_create(Store, [id("session-direct")], ok(Conversation)),
        with_output_to(string(Output),
                       ( rlm_conversation_runtime:conversation_turn(
                             Conversation, message(user, "hello"),
                             [completion_options(Options)], Outcome),
                         (   Outcome = ok(Turn)
                         ->  agentprolog_dsh_sidecar:reply_ok(
                                 Frame, _{text:Turn.assistant.content})
                         ;   agentprolog_dsh_sidecar:reply_error(
                                 Frame, "turn_failed", _{message:"failed"})
                         ) )),
        rlm_conversation:conversation_store_close(Store, _)).

frame_lines(Output, Frames) :-
    split_string(Output, "\n", "\n", Lines),
    maplist(frame_json, Lines, Frames).

frame_json(Line, Frame) :-
    atom_string(Atom, Line),
    atom_json_dict(Atom, Frame, []).

:- begin_tests(sidecar_mode_options).

test(recursive_mode_retains_provider_session_and_cancellation) :-
    Base = [provider(provider_sentinel),
            provider_name(openrouter),
            cancel_token(token_sentinel),
            session_id(session_sentinel)],
    agentprolog_dsh_sidecar:mode_options("symbolic-recursive", openrouter, Base, Options),
    forall(member(Option, Base), memberchk(Option, Options)),
    memberchk(child_capabilities(ChildCapabilities), Options),
    memberchk(rlm, ChildCapabilities),
    memberchk(budget(Budget), Options),
    Budget.max_recursion_depth =:= 2.

test(all_modes_grant_managed_conversation_context_operations) :-
    forall(member(Mode, ["direct", "symbolic", "symbolic-recursive"]),
           ( Base = [provider(provider_sentinel),
                     provider_name(openrouter),
                     cancel_token(token_sentinel),
                     session_id(session_sentinel)],
             agentprolog_dsh_sidecar:mode_options(Mode, openrouter, Base, Options),
             memberchk(capabilities(Capabilities), Options),
             assertion(memberchk(context(peek), Capabilities)),
             assertion(memberchk(context(slice), Capabilities)),
             assertion(memberchk(context(search), Capabilities)),
             assertion(memberchk(model(openrouter), Capabilities)),
             (   Mode == "direct"
             ->  assertion(\+ memberchk(rlm, Capabilities))
             ;   assertion(memberchk(rlm, Capabilities))
             ) )).

test(nanogpt_provider_uses_canonical_nanogpt_family_with_env_credential) :-
    setup_call_cleanup(setenv('NANOGPT_API_KEY', 'test-key'),
        (   agentprolog_dsh_sidecar:turn_provider(
                _{provider:"nanogpt", model:"openai/gpt-4o-mini"},
                Provider, Model),
            assertion(Model == 'openai/gpt-4o-mini'),
            assertion(Provider = provider(nanogpt, Props)),
            assertion(memberchk(endpoint('https://api.nano-gpt.com/api/v1/chat/completions'), Props)),
            assertion(memberchk(credential(env('NANOGPT_API_KEY')), Props))
        ),
        setenv('NANOGPT_API_KEY', '')).

test(nanogpt_key_present_defaults_to_nanogpt) :-
    setup_call_cleanup(setenv('NANOGPT_API_KEY', 'test-key'),
        (   agentprolog_dsh_sidecar:turn_provider(_{}, Provider, _Model),
            assertion(Provider = provider(nanogpt, _Props))
        ),
        setenv('NANOGPT_API_KEY', '')).

test(keyless_conversation_emits_planner_delta_before_distinct_final_answer) :-
    direct_planner_fixture_body(Body),
    with_fixture_server(Body, fixture_conversation_turn(Output, Outcome)),
    Outcome = ok(Turn),
    assertion(Turn.assistant.content == "Hello"),
    frame_lines(Output, Frames),
    Frames = [Started, Delta, Completed, Reply],
    assertion(Started.event == "message_started"),
    assertion(Started.sequence =:= 0),
    assertion(Delta.event == "text_delta"),
    assertion(Delta.sequence =:= 1),
    assertion(Delta.data.operation == "planner"),
    assertion(Delta.data.delta == "{\"mode\":\"direct\",\"answer\":\"Hello\"}"),
    assertion(Completed.event == "message_completed"),
    assertion(Completed.sequence =:= 2),
    assertion(Started.data.message_id == Delta.data.message_id),
    assertion(Delta.data.message_id == Completed.data.message_id),
    assertion(Reply.status == "ok"),
    assertion(Reply.payload.text == "Hello").

test(payload_budget_updates_include_time_limit_without_duplicate_keys) :-
    Payload = _{provider:"nanogpt",
                max_model_calls:8,
                max_tool_calls:8,
                max_total_tokens:32768,
                time_limit:900},
    Frame = _{session_id:"budget-session", request_id:"budget-turn"},
    agentprolog_dsh_sidecar:completion_options("direct", Payload, token_sentinel, Frame, Options),
    memberchk(budget(Budget), Options),
    assertion(Budget.time_limit =:= 900),
    assertion(Budget.max_model_calls =:= 8),
    assertion(Budget.max_tool_calls =:= 8),
    assertion(Budget.max_total_tokens =:= 32768),
    assertion(Budget.max_recursion_depth =:= 0).

test(direct_mode_with_host_tools_uses_native_loop_and_tool_capabilities) :-
    tmp_file(agentprolog_native_effect, EffectFile),
    bridge_tool_specs(Tools),
    setup_call_cleanup(
        setenv('AGENTPROLOG_EFFECT_STORE', EffectFile),
        ( agentprolog_tools:runtime_open,
          agentprolog_tools:configure_bridge("http://127.0.0.1:1/bridge_invoke", "tok", Tools, ConfigureOutcome),
          assertion(ConfigureOutcome == ok([generate_image])),
          agentprolog_tools:tool_registry(Registry),
          Base = [provider(provider_sentinel)],
          agentprolog_dsh_sidecar:mode_options("direct", openai_compatible, Base, Options),
          memberchk(capabilities(Capabilities), Options),
          assertion(memberchk(model(openai_compatible), Capabilities)),
          assertion(memberchk(tool(generate_image), Capabilities)),
          memberchk(child_capabilities(ChildCapabilities), Options),
          assertion(memberchk(tool(generate_image), ChildCapabilities)),
          agentprolog_dsh_sidecar:tool_registry_options(Options, Options2),
          assertion(memberchk(tool_registry(Registry), Options2)),
          assertion(memberchk(prompt_compile_mode(all_tools), Options2)),
          agentprolog_dsh_sidecar:conversation_options("direct", Options2, ConversationOptions),
          assertion(memberchk(strategy(native), ConversationOptions)),
          agentprolog_dsh_sidecar:conversation_options("symbolic", Options2, SymbolicOptions),
          assertion(\+ memberchk(strategy(native), SymbolicOptions))
        ),
        ( setenv('AGENTPROLOG_EFFECT_STORE', ''),
          catch(agentprolog_tools:runtime_close, _, true) )).

test(proxy_tool_invokes_host_bridge_through_effect_store_and_authority) :-
    tmp_file(agentprolog_bridge_effect, EffectFile),
    setup_call_cleanup(
        setenv('AGENTPROLOG_EFFECT_STORE', EffectFile),
        with_bridge_server(bridge_invoke_case),
        ( setenv('AGENTPROLOG_EFFECT_STORE', ''),
          catch(agentprolog_tools:runtime_close, _, true) )).

test(turn_payload_forwards_provider_cache_usage) :-
    Turn = _{assistant:_{content:"ok"},
             completion:_{usage:_{model_calls:1,
                                  prompt_tokens:1000,
                                  completion_tokens:20,
                                  total_tokens:1020,
                                  cost_usd:0.0,
                                  cost_known:true,
                                  tokens_known:true,
                                  cache_read_tokens:640,
                                  cache_write_tokens:32}}},
    agentprolog_dsh_sidecar:turn_payload(Turn, 'meta/muse-ember-1.1',
                                         nanogpt, "direct", Payload),
    assertion(Payload.provider == "nanogpt"),
    assertion(Payload.usage.cache_read_tokens =:= 640),
    assertion(Payload.usage.cache_write_tokens =:= 32).

test(turn_context_payload_projects_canonical_ledger) :-
    Turn = _{context:_{context_pressure:false,
                        omitted_units:2,
                        ledger:_{limit:1000,
                                  total_tokens:250,
                                  remaining_tokens:750,
                                  operator_limit:1000,
                                  provider_limit:2000,
                                  visible_fixed_tokens:100,
                                  host_only_metadata_tokens:0,
                                  selected_context_tokens:150,
                                  reserve_output_tokens:50,
                                  safety_margin_tokens:50}}},
    agentprolog_dsh_sidecar:turn_context_payload(Turn, Payload),
    assertion(Payload.tokens =:= 250),
    assertion(Payload.limit =:= 1000),
    assertion(Payload.percent =:= 25),
    assertion(Payload.remaining =:= 750),
    assertion(Payload.operator_limit =:= 1000),
    assertion(Payload.provider_limit =:= 2000),
    assertion(Payload.visible_fixed_tokens =:= 100),
    assertion(Payload.selected_context_tokens =:= 150),
    assertion(Payload.pressure == false),
    assertion(Payload.omitted_units =:= 2).

test(turn_context_payload_absent_without_ledger) :-
    \+ agentprolog_dsh_sidecar:turn_context_payload(_{}, _).

test(missing_bridge_credential_is_rejected_before_handler) :-
    tmp_file(agentprolog_bridge_approval_effect, EffectFile),
    bridge_tool_specs(Tools),
    setup_call_cleanup(
        setenv('AGENTPROLOG_EFFECT_STORE', EffectFile),
        ( agentprolog_tools:runtime_open,
          agentprolog_tools:configure_bridge("http://127.0.0.1:1/bridge_invoke", "tok", Tools, ConfigureOutcome),
          ConfigureOutcome = ok(_),
          agentprolog_tools:tool_registry(Registry),
          rlm_tool:tool_invoke(Registry,
                               [tool(generate_image)],
                               generate_image,
                               _{prompt:"cat"},
                               [session_id("no-authority-session")],
                               Outcome,
                               Trace),
          % approve_diff parks effectful tools for approval; no handler ran.
          assertion(Outcome = approval_required(_)),
          assertion(Trace.status == approval_required)
        ),
        ( setenv('AGENTPROLOG_EFFECT_STORE', ''),
          catch(agentprolog_tools:runtime_close, _, true) )).

:- end_tests(sidecar_mode_options).
