:- module(agentprolog_hackmode_tools,
          [ hackmode_tools/2, hackmode_capabilities/1,
            attach_hackmode_mcp_registry/1 ]).

/** Full coding tool set + Hackmode MCP tools for pentest engagements.

   PLUGIN, NOT BASE. Load via operator
   plugin(.../plugins/hackmode/hackmode_tools.pl) +
   plugin(.../plugins/hackmode/hackmode_mcp_client.pl).
   The only session-host touchpoint is the opt-in patch in
   patch/session-host-hackmode-import.patch (applied by the fork's
   build, never upstreamed to agentProlog base). Import runs inside
   native_execute's registry scope so imported tools pass through
   ordinary schema/capability/authority/budget mediation exactly
   once. No second scheduler, no model-granted effects.
   TODO(upstream): MCP tool import belongs in an upstream tool pack
   (rlm_mcp_tool_pack registers only discovery tools).

   Tools: workspace_read/create/write/modify + workspace_check (bundled
   in-tree) plus all hm-mcp tools imported as mcp.hackmode.<name>:
   op_list/op_create/op_use/op_status, asset_query, capability_list,
   subfinder, crtsh, massdns, nmap, httpx, katana, nuclei, zap and the
   zap-* probes (21 at time of writing).

   Effects are classified host-side from the import options below
   (trusted host data; model-provided effect atoms never become
   policy): read-only queries are read; everything else defaults to
   write per rlm_mcp_tool's conservative rule.
*/

:- use_module(library(lists)).
:- use_module(library(agentprolog_workspace_tools), [workspace_tools/2]).
:- use_module(library(agentprolog_check_tool), [syntax_check_tool/3]).
:- use_module(library(rlm_mcp), []).
:- use_module(library(agentprolog_hackmode_mcp_client), []).
:- use_module(library(rlm_mcp_tool), []).
:- use_module(library(rlm_tool), [tool_register/4]).

%!  hackmode_tools(+Root, -Tools) is det.
%   Bundled workspace+check tools only. MCP tools cannot be returned
%   here as plain tool/2 terms: mcp_import_tools binds handlers into
%   a live registry, so import happens per-run in
%   attach_hackmode_mcp_registry/1 (called from native_execute scope).
hackmode_tools(Root0, Tools) :-
    absolute_file_name(Root0, Root,
        [file_type(directory), access(write), file_errors(error)]),
    workspace_tools(Root, Files),
    (   getenv('AGENTPROLOG_NODE', Node0), Node0 \== ''
    ->  true
    ;   Node0 = path(node)
    ),
    absolute_file_name(Node0, Node, [access(execute), file_errors(error)]),
    syntax_check_tool(Root, Node, Check),
    append(Files, [Check], Tools).

%!  attach_hackmode_mcp_registry(+Registry) is det.
%   Connect hm-mcp (stdio), import all its tools into Registry.
%   Fail-closed: a failed connect/import fails the run rather than
%   silently degrading to a tool-less pentest agent. The client is
%   closed when the session registry scope ends (caller duty).
attach_hackmode_mcp_registry(Registry) :-
    (   getenv('AGENTPROLOG_HACKMODE_MCP', McpExe), McpExe \== ''
    ->  true
    ;   McpExe = '/usr/local/bin/hm-mcp'
    ),
    % hm-mcp speaks MCP 2025-06-18; bundled rlm_mcp only accepts
    % 2025-11-25/2026-07-28 echoes, so use the local client until
    % upstream accepts server-selected versions (see that module).
    agentprolog_hackmode_mcp_client:hm_connect(McpExe, Client),
    assertz(hackmode_client(Client)),
    agentprolog_hackmode_mcp_client:hm_list_tools(Client, RemoteTools),
    forall(member(Tool, RemoteTools),
           import_one(Registry, Client, Tool)).

import_one(Registry, Client, Tool) :-
    get_dict(name, Tool, Remote0),
    atom_string(Remote, Remote0),
    (   get_dict(description, Tool, Desc0), string(Desc0)
    ->  Description = Desc0
    ;   Description = "Hackmode MCP tool"
    ),
    (   memberchk(Remote, [op_list, op_status, asset_query, capability_list])
    ->  Effect = read
    ;   Effect = write
    ),
    (   get_dict(inputSchema, Tool, RawSchema), is_dict(RawSchema)
    ->  Arguments = RawSchema
    ;   Arguments = _{type:object}
    ),
    % rlm_mcp_tool normalizes MCP schemas into rlm_tool dicts
    % (properties as tool_properties{} tag). Mirror that exactly:
    % bare _{type:object} is rejected; tagged empty properties pass.
    (   Arguments = _{type:object}
    ->  Arguments3 = _{type:object, properties:tool_properties{},
                       required:[], additional_properties:true}
    ;   get_dict(type, Arguments, object),
        get_dict(properties, Arguments, Props), is_dict(Props)
    ->  dict_pairs(Props, _, Pairs),
        dict_pairs(NormalizedProps, tool_properties, Pairs),
        (   get_dict(required, Arguments, Req), is_list(Req)
        ->  true
        ;   Req = []
        ),
        Arguments3 = _{type:object, properties:NormalizedProps,
                       required:Req, additional_properties:true}
    ;   Arguments3 = _{type:object, properties:tool_properties{},
                       required:[], additional_properties:true}
    ),
    format(atom(Local), 'mcp.hackmode.~w', [Remote]),
    Schema = tool_schema{
                 name:Local,
                 description:Description,
                 capability:tool(Local),
                 effect:Effect,
                 arguments:Arguments3,
                 result:_{type:any},
                 limits:_{time_limit:120.0, max_output_bytes:262144}},
    tool_register(Registry, Schema,
                  agentprolog_hackmode_tools:hm_handler(Client, Remote),
                  Outcome),
    (   Outcome = ok(_)
    ->  true
    ;   throw(error(agentprolog_hackmode_tools(tool_register_failed(Local, Outcome)), _))
    ).

hm_handler(Client, Remote, Args0, Result) :-
    % Args may arrive as a dict with a var tag or as a plain dict;
    % normalize to a ground dict before the JSON wire call. An
    % uninstantiated Args (tool called with no arguments by the
    % model) must not reach atom_json_dict.
    (   nonvar(Args0), is_dict(Args0)
    ->  dict_pairs(Args0, _, Pairs),
        dict_pairs(Args, _, Pairs)
    ;   Args = _{}
    ),
    agentprolog_hackmode_mcp_client:hm_call_tool(Client, Remote, Args, Raw),
    (   is_dict(Raw), get_dict(content, Raw, Content), is_list(Content)
    ->  maplist(content_text, Content, Texts),
        atomic_list_concat(Texts, '\n', Text),
        (   Text == ''
        ->  Result = _{ok:true}
        ;   catch(atom_json_dict(Text, Parsed, []), _, Parsed = Text),
            (   is_dict(Parsed)
            ->  Result = Parsed
            ;   Result = _{ok:true, output:Text}
            )
        )
    ;   Result = Raw
    ).

content_text(Item, Text) :-
    (   is_dict(Item), get_dict(text, Item, Text), string(Text)
    ->  true
    ;   Text = ""
    ).

:- dynamic hackmode_client/1.

%!  hackmode_capabilities(-Capabilities) is det.
%   Operator grant list: bundled tools + check + every imported
%   mcp.hackmode.<name> (namespaced by rlm_mcp_tool) + context peek.
%   Imported names use the remote tool name verbatim after the
%   namespace, so this list must stay in sync with hm-mcp's catalog;
%   /inspect shows the effective tool set after first start.
hackmode_capabilities(Capabilities) :-
    McpNames = [op_list, op_create, op_use, op_status, asset_query,
                capability_list, subfinder, crtsh, massdns, nmap, httpx,
                katana, nuclei, zap, 'zap-race-probe', 'zap-smuggle-probe',
                'zap-jwt-toolkit', 'zap-param-miner', 'zap-authz-diff',
                'zap-content-discovery', 'zap-graphql-probe'],
    maplist(mcp_capability, McpNames, McpCaps),
    append([[tool(workspace_read), tool(workspace_create),
             tool(workspace_write), tool(workspace_modify),
             tool(workspace_check), context(peek)], McpCaps],
           Capabilities).

mcp_capability(Remote, tool(Local)) :-
    format(atom(Local), 'mcp.hackmode.~w', [Remote]).

follow_links(Path, Resolved) :-
    % read_link/3's second arg is the link-type (directory/file/symlink);
    % it fails on plain files and on some builds for store links, so
    % also try resolving via the process PATH lookup fallback.
    (   catch(read_link(Path, _, Target), _, fail)
    ->  (   is_absolute_file_name(Target)
        ->  follow_links(Target, Resolved)
        ;   file_directory_name(Path, Dir),
            atomic_list_concat([Dir, /, Target], Joined),
            follow_links(Joined, Resolved)
        )
    ;   Resolved = Path
    ).
