:- module(agentprolog_tools,
          [ runtime_open/0,
            runtime_close/0,
            configure_bridge/4,
            tool_registry/1,
            tool_names/1,
            tool_capabilities/1,
            register_into_registry/1,
            proxy_handler/6
          ]).

/** <module> Host-owned tool bridge for the AgentProlog DSH sidecar

The sidecar keeps the capability/effect/authority boundary; provider
implementations and their credentials stay in the DSH plugin process. This
module registers proxy tools in an rlm_tool registry and forwards an accepted
invocation over a token-authenticated loopback HTTP bridge. It also opens the
durable effect store those effectful tools require.
*/

:- use_module(library(http/http_open)).
:- use_module(library(http/json)).
:- use_module(library(filesex)).
:- use_module(library(rlm_tool)).
:- use_module(library(rlm_effect)).
:- use_module(library(rlm_async)).

:- dynamic bridge_registry/1.
:- dynamic bridge_endpoint/2.
:- dynamic bridge_names/1.
:- dynamic bridge_limit/2.
:- dynamic bridge_schema/2.

/* -------------------------------------------------------------------------
 * Runtime lifecycle
 * ---------------------------------------------------------------------- */

runtime_open :-
    (   bridge_registry(_)
    ->  true
    ;   tool_registry_create(Registry),
        assertz(bridge_registry(Registry))
    ),
    open_effect_store.

runtime_close :-
    destroy_registry,
    (   catch(rlm_effect:rlm_effect_store_close, _, true)
    ->  true
    ;   true
    ).

destroy_registry :-
    retractall(bridge_names(_)),
    retractall(bridge_endpoint(_, _)),
    retractall(bridge_limit(_, _)),
    retractall(bridge_schema(_, _)),
    (   retract(bridge_registry(Registry))
    ->  catch(rlm_tool:tool_registry_destroy(Registry), _, true)
    ;   true
    ).

effect_store_path(Path) :-
    (   getenv('AGENTPROLOG_EFFECT_STORE', Env),
        Env \== '', Env \== ""
    ->  Path = Env
    ;   getenv('HOME', Home),
        Home \== '', Home \== ""
    ->  atomic_list_concat([Home, '/.local/state/agentprolog/effects.pl'], Path)
    ;   Path = '/tmp/agentprolog-effects.pl'
    ).

open_effect_store :-
    effect_store_path(Path),
    ensure_parent_directory(Path),
    catch(rlm_effect:rlm_effect_store_open(Path), Error,
          ( format(user_error, "agentprolog sidecar: effect store unavailable: ~q~n", [Error]),
            flush_output(user_error) )).

ensure_parent_directory(Path) :-
    file_directory_name(Path, Dir),
    (   exists_directory(Dir)
    ->  true
    ;   catch(make_directory_path(Dir), _, true)
    ).

/* -------------------------------------------------------------------------
 * Bridge configuration
 * ---------------------------------------------------------------------- */

%! configure_bridge(+URL, +Token, +ToolDicts, -Outcome) is det.
%
%  Replaces the current proxy tool set atomically: a failed registration
%  destroys the partial registry and leaves no half-configured tools.
configure_bridge(URL0, Token0, ToolDicts, Outcome) :-
    catch(configure_bridge_(URL0, Token0, ToolDicts, Outcome), Error,
          ( safe_error(Error, Text), Outcome = error(bridge_configuration_failed(Text)) )).

configure_bridge_(URL0, Token0, ToolDicts, Outcome) :-
    text_atom(URL0, URL),
    text_value(Token0, Token),
    (   is_list(ToolDicts)
    ->  true
    ;   throw(error(invalid_tools_payload, _))
    ),
    (   bridge_registry(_)
    ->  destroy_registry
    ;   true
    ),
    tool_registry_create(Registry),
    catch(register_bridge_tools(ToolDicts, URL, Token, Registry, Names),
          Error,
          ( rlm_tool:tool_registry_destroy(Registry),
            safe_error(Error, Text),
            Outcome = error(bridge_configuration_failed(Text))
          )),
    (   var(Outcome)
    ->  assertz(bridge_registry(Registry)),
        assertz(bridge_endpoint(URL, Token)),
        assertz(bridge_names(Names)),
        Outcome = ok(Names)
    ;   true
    ).

register_bridge_tools([], _URL, _Token, _Registry, []).
register_bridge_tools([ToolDict|Rest], URL, Token, Registry, [Name|Names]) :-
    tool_dict_schema(ToolDict, Schema, Name, TimeLimit),
    rlm_tool:tool_register(Registry, Schema,
                           tool_handler(rlm_tool:identity_preflight,
                                        agentprolog_tools:proxy_handler(URL, Token, Name, TimeLimit)),
                           Outcome),
    (   Outcome = ok(_)
    ->  assertz(bridge_limit(Name, TimeLimit)),
        assertz(bridge_schema(Name, Schema)),
        register_bridge_tools(Rest, URL, Token, Registry, Names)
    ;   Outcome = error(Error),
        throw(error(tool_registration_failed(Name, Error), _))
    ).

tool_dict_schema(Dict, Schema, Name, TimeLimit) :-
    is_dict(Dict),
    get_dict(name, Dict, Name0),
    text_atom(Name0, Name),
    Name \== '',
    get_dict(description, Dict, Description0),
    text_value(Description0, Description),
    get_dict(parameters, Dict, Arguments0),
    is_dict(Arguments0),
    normalize_schema(Arguments0, Arguments),
    get_dict(effect, Dict, Effect0),
    text_atom(Effect0, Effect),
    (   get_dict(time_limit_seconds, Dict, TL0), number(TL0), TL0 > 0
    ->  TimeLimit = TL0
    ;   TimeLimit = 60.0
    ),
    (   get_dict(max_output_bytes, Dict, MB0), integer(MB0), MB0 > 0
    ->  MaxBytes = MB0
    ;   MaxBytes = 65536
    ),
    Schema = tool_schema{
                 name:Name,
                 description:Description,
                 capability:tool(Name),
                 effect:Effect,
                 arguments:Arguments,
                 result:_{type:any},
                 limits:_{time_limit:TimeLimit, max_output_bytes:MaxBytes}
             }.

/* -------------------------------------------------------------------------
 * JSON schema normalization
 *
 * JSON frames decode strings as SWI strings, while rlm_tool schema
 * validation expects atoms for `type` keywords and `required` field names.
 * Normalize those recursively so DSH tool schemas register unchanged.
 * ---------------------------------------------------------------------- */

normalize_schema(Schema0, Schema) :-
    is_dict(Schema0),
    !,
    dict_pairs(Schema0, Tag, Pairs0),
    maplist(normalize_schema_pair, Pairs0, Pairs),
    dict_pairs(Schema, Tag, Pairs).
normalize_schema(Schema, Schema).

normalize_schema_pair(type-Value0, type-Value) :- !,
    text_atom(Value0, Value).
normalize_schema_pair(required-Value0, required-Value) :- !,
    (   is_list(Value0)
    ->  maplist(text_atom, Value0, Value)
    ;   Value = Value0
    ).
normalize_schema_pair(properties-Value0, properties-Value) :- !,
    (   is_dict(Value0)
    ->  dict_pairs(Value0, Tag, Pairs0),
        maplist(normalize_property_pair, Pairs0, Pairs),
        dict_pairs(Value, Tag, Pairs)
    ;   Value = Value0
    ).
normalize_schema_pair(items-Value0, items-Value) :- !,
    normalize_schema(Value0, Value).
normalize_schema_pair(Key-Value, Key-Value).

normalize_property_pair(Name-Schema0, Name-Schema) :-
    normalize_schema(Schema0, Schema).

/* -------------------------------------------------------------------------
 * Registry views
 * ---------------------------------------------------------------------- */

tool_registry(Registry) :-
    bridge_registry(Registry).

tool_names(Names) :-
    (   bridge_names(Names)
    ->  true
    ;   Names = []
    ).

tool_capabilities(Capabilities) :-
    tool_names(Names),
    maplist(tool_capability, Names, Capabilities).

tool_capability(Name, tool(Name)).

%% Register the configured proxy tools into a caller-owned registry (e.g. a
%% session registry that already carries project_read). Idempotent per name.
register_into_registry(Registry) :-
    (   bridge_registry(_), bridge_endpoint(URL, Token)
    ->  findall(Name, bridge_schema(Name, _), Names),
        register_bridge_schemas(Names, URL, Token, Registry)
    ;   true
    ).

register_bridge_schemas([], _, _, _).
register_bridge_schemas([Name|Rest], URL, Token, Registry) :-
    (   rlm_tool:tool_discover(Registry, Schemas),
        member(Schema0, Schemas),
        Schema0.name == Name
    ->  true
    ;   bridge_schema(Name, Schema),
        bridge_limit(Name, TimeLimit),
        rlm_tool:tool_register(Registry, Schema,
                               tool_handler(rlm_tool:identity_preflight,
                                            agentprolog_tools:proxy_handler(URL, Token, Name, TimeLimit)),
                               Outcome),
        (   Outcome = ok(_)
        ->  true
        ;   Outcome = error(Error),
            throw(error(tool_registration_failed(Name, Error), _))
        )
    ),
    register_bridge_schemas(Rest, URL, Token, Registry).

/* -------------------------------------------------------------------------
 * Proxy invocation
 * ---------------------------------------------------------------------- */

proxy_handler(URL, Token, Name, TimeLimit, Args, Result) :-
    session_id_for_bridge(SessionId),
    RequestDict0 = _{name:Name, args:Args},
    (   SessionId == none
    ->  RequestDict = RequestDict0
    ;   put_dict(session_id, RequestDict0, SessionId, RequestDict)
    ),
    with_output_to(string(Body),
                   json_write_dict(current_output, RequestDict, [width(0)])),
    format(atom(Authorization), 'Bearer ~s', [Token]),
    catch(
        setup_call_cleanup(
            http_open(URL, In,
                      [ method(post),
                        request_header('Content-Type'='application/json'),
                        request_header('Authorization'=Authorization),
                        post(string('application/json', Body)),
                        timeout(TimeLimit)
                      ]),
            json_read_dict(In, Reply),
            close(In)),
        TransportError,
        ( safe_error(TransportError, Text),
          throw(error(media_bridge_transport_error(Text), _)) )),
    (   is_dict(Reply),
        get_dict(ok, Reply, true)
    ->  (   get_dict(value, Reply, Result)
        ->  true
        ;   Result = none
        )
    ;   bridge_error_message(Reply, Message),
        throw(error(media_tool_error(Message), _))
    ).

bridge_error_message(Reply, Message) :-
    (   is_dict(Reply),
        get_dict(error, Reply, Error),
        is_dict(Error),
        get_dict(message, Error, Message0)
    ->  text_value(Message0, Message)
    ;   Message = "host media tool failed"
    ).

session_id_for_bridge(SessionId) :-
    (   catch(rlm_async:rlm_async_current_metadata(Metadata), _, fail),
        is_dict(Metadata),
        get_dict(session_id, Metadata, Value),
        Value \== none
    ->  SessionId = Value
    ;   SessionId = none
    ).

text_value(Value, Text) :-
    (   string(Value)
    ->  Text = Value
    ;   atom(Value)
    ->  atom_string(Value, Text)
    ;   throw(error(invalid_text_value(Value), _))
    ).

text_atom(Value, Atom) :-
    (   atom(Value)
    ->  Atom = Value
    ;   string(Value)
    ->  atom_string(Atom, Value)
    ;   throw(error(invalid_atom_value(Value), _))
    ).

safe_error(Error, Text) :-
    (   catch(term_string(Error, Text0, [quoted(true), max_depth(8)]), _, fail)
    ->  Text = Text0
    ;   format(string(Text), "~q", [Error])
    ).
