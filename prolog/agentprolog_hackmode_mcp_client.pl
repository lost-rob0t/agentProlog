:- module(agentprolog_hackmode_mcp_client,
          [ hm_connect/2, hm_list_tools/2, hm_call_tool/4, hm_close/1 ]).

/** Minimal MCP stdio client for hm-mcp (protocol 2025-06-18).

   Why not rlm_mcp's client: the bundled rlm_mcp speaks 2025-11-25 /
   2026-07-28 only, and its accept path requires the server to echo
   the exact negotiated version. hm-mcp answers 2025-06-18 (its
   newest) to a 2025-11-25 initialize, so rlm_mcp's connect fails on
   version mismatch. This client speaks the server's dialect today;
   TODO(upstream): rlm_mcp should accept a server-selected older
   version when the server declares it in the initialize result, or
   hm-mcp should add 2025-11-25. Either way this module goes away.

   One hm-mcp process per run; hm_close/1 at registry scope end.
*/

:- use_module(library(process)).
:- use_module(library(readutil)).
:- use_module(library(http/json)).

:- dynamic hm_client/5. % Id, Pid, In, Out, Err
:- dynamic hm_next_id/2.

hm_connect(Executable, Client) :-
    follow_links(Executable, Real),
    process_create(Real, [],
        [ stdin(pipe(In, [encoding(utf8)])),
          stdout(pipe(Out, [encoding(utf8)])),
          stderr(pipe(Err, [encoding(utf8)])),
          process(Pid) ]),
    gensym(hm_client_, Client),
    assertz(hm_client(Client, Pid, In, Out, Err)),
    assertz(hm_next_id(Client, 2)),
    (   catch(hm_initialize(Client), E, (hm_close(Client), throw(E)))
    ->  true
    ).

hm_initialize(Client) :-
    hm_request(Client, "initialize",
        _{protocolVersion:"2025-06-18", capabilities:_{},
          clientInfo:_{name:"agentprolog-hackmode", version:"0.1.0"}},
        1, Result),
    (   is_dict(Result), get_dict(protocolVersion, Result, "2025-06-18")
    ->  hm_notify(Client, "notifications/initialized")
    ;   throw(error(agentprolog_hackmode_mcp_client(initialize_failed(Result)), _))
    ).

hm_list_tools(Client, Tools) :-
    hm_request(Client, "tools/list", _{}, Result),
    (   is_dict(Result), get_dict(tools, Result, Tools), is_list(Tools)
    ->  true
    ;   throw(error(agentprolog_hackmode_mcp_client(tools_list_failed(Result)), _))
    ).

hm_call_tool(Client, Name, Args, Result) :-
    hm_request(Client, "tools/call",
               _{name:Name, arguments:Args}, _, Result).

hm_close(Client) :-
    retractall(hm_client(Client, _, _, _, _)),
    retractall(hm_next_id(Client, _)).

% --- wire helpers -------------------------------------------------

hm_request(Client, Method, Params, Result) :-
    next_id(Client, Id),
    hm_request(Client, Method, Params, Id, Result).

hm_request(Client, Method, Params, Id, Result) :-
    hm_client(Client, _, In, Out, _),
    Wire = _{jsonrpc:"2.0", id:Id, method:Method, params:Params},
    atom_json_dict(Atom, Wire, [width(0)]),
    format(In, '~w~n', [Atom]), flush_output(In),
    read_line_to_string(Out, Line),
    (   Line == end_of_file
    ->  throw(error(agentprolog_hackmode_mcp_client(end_of_file(Method)), _))
    ;   atom_json_dict(Line, Response, []),
        (   get_dict(result, Response, Result)
        ->  true
        ;   get_dict(error, Response, Err)
        ->  throw(error(agentprolog_hackmode_mcp_client(remote_error(Method, Err)), _))
        ;   Result = Response
        )
    ).

hm_notify(Client, Method) :-
    hm_client(Client, _, In, _, _),
    Wire = _{jsonrpc:"2.0", method:Method},
    atom_json_dict(Atom, Wire, [width(0)]),
    format(In, '~w~n', [Atom]), flush_output(In).

next_id(Client, Id) :-
    hm_next_id(Client, Id),
    Id1 is Id + 1,
    retractall(hm_next_id(Client, _)),
    assertz(hm_next_id(Client, Id1)).

follow_links(Path, Resolved) :-
    (   catch(read_link(Path, _, Target), _, fail)
    ->  (   is_absolute_file_name(Target)
        ->  follow_links(Target, Resolved)
        ;   file_directory_name(Path, Dir),
            atomic_list_concat([Dir, /, Target], Joined),
            follow_links(Joined, Resolved)
        )
    ;   Resolved = Path
    ).
