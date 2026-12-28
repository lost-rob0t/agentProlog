:- module(psl_tools,
          [ load_psl_tool_packs/2,
            load_psl_filesystem_pack/2,
            load_psl_exec_pack/2,
            load_psl_git_pack/2,
            load_psl_test_pack/2,
            psl_catalog/1,
            psl_schema/2,
            psl_set_workspace_root/1,
            psl_clear_workspace_root/0,
            psl_set_process_allowlist/1,
            psl_clear_process_allowlist/0,
            psl_set_test_runner_allowlist/1,
            psl_clear_test_runner_allowlist/0
          ]).

/** <module> PSL tool packs

Five deterministic loading units following the `rlm_tool_loader`
pack/manifest contract, in the style of the sibling Forgejo pack:

- filesystem (`psl_filesystem`): `file_read`, `file_write`, `file_edit`,
  `file_list`, `diff`, `diff_apply`. Every path is confined to an
  explicitly registered workspace root by a Prolog preflight that
  reuses the `rlm_tool` project-read pattern (`safe_relative_path/2`,
  `reject_symlink_components/2`, `path_within_root/2`).
- exec (`psl_exec`): `process_run`. Argv arrays only, never shell
  strings. The executable must be an allowlisted basename, cwd is
  confined to the workspace root, and timeouts plus output byte caps
  are enforced.
- git (`psl_git`): `git_status`, `git_log`, `git_diff`. Argv arrays
  only, read-only fixed subcommands. Push, delete, force checkout
  and other mutating forms are rejected in preflight.
- test (`psl_test`): `test_run`. Runner enum plus argv array,
  producing a structured `{passed, failed, skipped, duration_ms,
  output}` result.

Reads use effect `read`; filesystem writes use `write`; process and
test execution use `process`. Capabilities are `capability:tool(Name)`
matching the tool name. Loading only registers schemas plus handlers;
it grants no capabilities, changes no authority mode, starts no
services and installs nothing.

The workspace root is registered explicitly with
`psl_set_workspace_root/1` after loading (or before) the packs. Until
a root is registered, filesystem preflights fail closed with
`confinement_denied` and process/git/test invocations fail closed as
well because cwd confinement cannot be established. The executable
allowlist defaults to a small builtin set and can be replaced with
`psl_set_process_allowlist/1`; the test-runner allowlist defaults to
`[npm, node, pytest, cargo, go]` and can be replaced with
`psl_set_test_runner_allowlist/1`. Tool arguments never carry the
root, allowlist or trusted credentials; configuration is host-only
state and never appears in schemas.

`psl_catalog/1` is the single source of truth for the JS proxy: it
loads all four packs into a fresh registry, returns the
`rlm_tool_loader` pack/library/category manifest plus the full
schemas from `rlm_tool:tool_discover/2`, and destroys the registry.
`psl_schema/2` exposes one static schema by name without loading.
*/

:- use_module(library(lists)).
:- use_module(library(process)).
:- use_module(library(readutil)).

:- multifile rlm_tool_loader:tool_pack/2.
:- multifile rlm_tool_loader:tool_pack_manifest/2.

/* ------------------------------------------------------------------ */
/* Pack declarations                                                    */
/* ------------------------------------------------------------------ */

rlm_tool_loader:tool_pack(psl_filesystem,
                          psl_tools:load_psl_filesystem_pack).
rlm_tool_loader:tool_pack_manifest(
    psl_filesystem,
    tool_pack_manifest{
        library:psl_tools,
        category:filesystem,
        tools:[tool_export{name:file_read,
                           capability:tool(file_read),
                           effect:read},
               tool_export{name:file_write,
                           capability:tool(file_write),
                           effect:write},
               tool_export{name:file_edit,
                           capability:tool(file_edit),
                           effect:write},
               tool_export{name:file_list,
                           capability:tool(file_list),
                           effect:read},
               tool_export{name:diff,
                           capability:tool(diff),
                           effect:read},
               tool_export{name:diff_apply,
                           capability:tool(diff_apply),
                           effect:write}]
    }).

rlm_tool_loader:tool_pack(psl_exec,
                          psl_tools:load_psl_exec_pack).
rlm_tool_loader:tool_pack_manifest(
    psl_exec,
    tool_pack_manifest{
        library:psl_tools,
        category:exec,
        tools:[tool_export{name:process_run,
                           capability:tool(process_run),
                           effect:process}]
    }).

rlm_tool_loader:tool_pack(psl_git,
                          psl_tools:load_psl_git_pack).
rlm_tool_loader:tool_pack_manifest(
    psl_git,
    tool_pack_manifest{
        library:psl_tools,
        category:git,
        tools:[tool_export{name:git_status,
                           capability:tool(git_status),
                           effect:read},
               tool_export{name:git_log,
                           capability:tool(git_log),
                           effect:read},
               tool_export{name:git_diff,
                           capability:tool(git_diff),
                           effect:read}]
    }).

rlm_tool_loader:tool_pack(psl_test,
                          psl_tools:load_psl_test_pack).
rlm_tool_loader:tool_pack_manifest(
    psl_test,
    tool_pack_manifest{
        library:psl_tools,
        category:test,
        tools:[tool_export{name:test_run,
                           capability:tool(test_run),
                           effect:process}]
    }).

/* ------------------------------------------------------------------ */
/* Trusted host configuration                                          */
/* ------------------------------------------------------------------ */

:- dynamic psl_workspace_root/1.
:- dynamic psl_process_allowlist/1.
:- dynamic psl_test_runner_allowlist/1.

%!  psl_set_workspace_root(+Root) is det.
%
%   Register the absolute directory that every confined path (filesystem
%   targets, process/git/test cwd) must stay beneath. The root is
%   canonicalized like `rlm_tool:register_project_read_tool/4` does:
%   it must be an existing directory. Only one root is kept; calling
%   again replaces it.
psl_set_workspace_root(Root0) :-
    psl_normalize_root(Root0, Root),
    retractall(psl_workspace_root(_)),
    assertz(psl_workspace_root(Root)).

%!  psl_clear_workspace_root is det.
psl_clear_workspace_root :-
    retractall(psl_workspace_root(_)).

%!  psl_set_process_allowlist(+List) is det.
%
%   Replace the executable allowlist for `process_run`. List is a list
%   of plain basename atoms (no slashes, no shell metacharacters).
psl_set_process_allowlist(List) :-
    is_list(List),
    !,
    maplist(psl_require_basename, List),
    retractall(psl_process_allowlist(_)),
    assertz(psl_process_allowlist(List)).
psl_set_process_allowlist(List) :-
    throw(error(psl_config_error(invalid_process_allowlist(List)), _)).

%!  psl_clear_process_allowlist is det.
psl_clear_process_allowlist :-
    retractall(psl_process_allowlist(_)).

%!  psl_set_test_runner_allowlist(+List) is det.
psl_set_test_runner_allowlist(List) :-
    is_list(List),
    !,
    maplist(psl_require_basename, List),
    retractall(psl_test_runner_allowlist(_)),
    assertz(psl_test_runner_allowlist(List)).
psl_set_test_runner_allowlist(List) :-
    throw(error(psl_config_error(invalid_test_runner_allowlist(List)), _)).

%!  psl_clear_test_runner_allowlist is det.
psl_clear_test_runner_allowlist :-
    retractall(psl_test_runner_allowlist(_)).

psl_require_root(Root) :-
    ( once(psl_workspace_root(Root))
    -> true
    ; throw(error(psl_config_error(workspace_root_unregistered), _))
    ).

psl_normalize_root(Root0, Root) :-
    text_string(Root0, RootString),
    atom_string(RootAtom, RootString),
    absolute_file_name(RootAtom,
                       RootAbs,
                       [ file_type(directory),
                         access(read),
                         file_errors(fail),
                         solutions(first)
                       ]),
    psl_strip_trailing_slash(RootAbs, Root).

psl_strip_trailing_slash('/', '/') :- !.
psl_strip_trailing_slash(Path0, Path) :-
    (   atom_concat(Path, '/', Path0), Path \== ''
    ->  true
    ;   Path = Path0
    ).

psl_require_basename(Value) :-
    ( atom(Value), Value \== '',
      \+ sub_atom(Value, _, _, _, '/'),
      \+ sub_atom(Value, _, _, _, '\\'),
      \+ sub_atom(Value, _, _, _, ' '),
      \+ sub_atom(Value, _, _, _, ';'),
      \+ sub_atom(Value, _, _, _, '|'),
      \+ sub_atom(Value, _, _, _, '&'),
      \+ sub_atom(Value, _, _, _, '$'),
      \+ sub_atom(Value, _, _, _, '`'),
      \+ sub_atom(Value, _, _, _, '\u0000')
    -> true
    ; throw(error(psl_config_error(invalid_basename(Value)), _))
    ).

psl_process_allowlisted(Executable) :-
    ( once(psl_process_allowlist(List)) -> true ; List = Default ),
    ( var(Default) -> psl_default_process_allowlist(List) ; true ),
    memberchk(Executable, List).
psl_process_allowlisted(Executable, _Default) :-
    psl_process_allowlisted(Executable).

psl_default_process_allowlist([echo, cat, ls, pwd, true, false,
                               printf, head, tail, wc, sleep]).

psl_test_runner_allowlisted(Runner) :-
    ( once(psl_test_runner_allowlist(List)) -> true ; List = Default ),
    ( var(Default) -> psl_default_test_runner_allowlist(List) ; true ),
    memberchk(Runner, List).

psl_default_test_runner_allowlist([npm, node, pytest, cargo, go]).

/* ------------------------------------------------------------------ */
/* Pack loading                                                         */
/* ------------------------------------------------------------------ */

load_psl_tool_packs(Registry, Outcome) :-
    load_psl_filesystem_pack(Registry, FSOutcome),
    load_psl_after(FSOutcome, Registry, Outcome).

load_psl_after(error(Error), _, error(Error)) :- !.
load_psl_after(ok(_), Registry, Outcome) :-
    load_psl_exec_pack(Registry, ExecOutcome),
    load_psl_exec_after(ExecOutcome, Registry, Outcome).

load_psl_exec_after(error(Error), _, error(Error)) :- !.
load_psl_exec_after(ok(_), Registry, Outcome) :-
    load_psl_git_pack(Registry, GitOutcome),
    load_psl_git_after(GitOutcome, Registry, Outcome).

load_psl_git_after(error(Error), _, error(Error)) :- !.
load_psl_git_after(ok(_), Registry, Outcome) :-
    load_psl_test_pack(Registry, TestOutcome),
    load_psl_test_after(TestOutcome, Outcome).

load_psl_test_after(error(Error), error(Error)) :- !.
load_psl_test_after(ok(_), ok(tool_pack{pack:psl_all,
                                        registered:[file_read,file_write,
                                                    file_edit,file_list,
                                                    diff,diff_apply,
                                                    process_run,
                                                    git_status,git_log,
                                                    git_diff,test_run]})).

load_psl_filesystem_pack(Registry, Outcome) :-
    psl_pack_specs(filesystem, Specs),
    psl_register_specs(Registry, Specs, [], Outcome).

load_psl_exec_pack(Registry, Outcome) :-
    psl_pack_specs(exec, Specs),
    psl_register_specs(Registry, Specs, [], Outcome).

load_psl_git_pack(Registry, Outcome) :-
    psl_pack_specs(git, Specs),
    psl_register_specs(Registry, Specs, [], Outcome).

load_psl_test_pack(Registry, Outcome) :-
    psl_pack_specs(test, Specs),
    psl_register_specs(Registry, Specs, [], Outcome).

psl_pack_specs(filesystem, Specs) :-
    findall(psl_tool_spec{name:Name, schema:Schema,
                          preflight:Preflight, handler:Handler},
            psl_filesystem_tool(Name, Schema, Preflight, Handler),
            Specs).

psl_pack_specs(exec, Specs) :-
    findall(psl_tool_spec{name:Name, schema:Schema,
                          preflight:Preflight, handler:Handler},
            psl_exec_tool(Name, Schema, Preflight, Handler),
            Specs).

psl_pack_specs(git, Specs) :-
    findall(psl_tool_spec{name:Name, schema:Schema,
                          preflight:Preflight, handler:Handler},
            psl_git_tool(Name, Schema, Preflight, Handler),
            Specs).

psl_pack_specs(test, Specs) :-
    findall(psl_tool_spec{name:Name, schema:Schema,
                          preflight:Preflight, handler:Handler},
            psl_test_tool(Name, Schema, Preflight, Handler),
            Specs).

psl_register_specs(_Registry, [],
                   Acc,
                   ok(tool_pack{pack:psl_pack,
                                registered:Registered})) :-
    !,
    reverse(Acc, Registered).

psl_register_specs(Registry, [Spec|Specs], Acc, Outcome) :-
    Spec = psl_tool_spec{name:Name, schema:Schema,
                         preflight:Preflight, handler:Handler},
    Binding = tool_handler(Preflight, Handler),
    rlm_tool:tool_register(Registry, Schema, Binding, RegisterOutcome),
    psl_register_after(RegisterOutcome, Registry, Specs, [Name|Acc], Outcome).

psl_register_after(error(Error), _, _, _, error(Error)) :- !.
psl_register_after(ok(_), Registry, Specs, Acc, Outcome) :-
    psl_register_specs(Registry, Specs, Acc, Outcome).

/* ------------------------------------------------------------------ */
/* Catalog and schema surface                                          */
/* ------------------------------------------------------------------ */

psl_schema(Name0, Schema) :-
    psl_name_atom(Name0, Name),
    psl_tool(Name, Schema, _Preflight, _Handler).

psl_name_atom(Name, Name) :- atom(Name), !.
psl_name_atom(Name0, Name) :-
    string(Name0), !,
    atom_string(Name, Name0).

psl_tool(Name, Schema, Preflight, Handler) :-
    ( psl_filesystem_tool(Name, Schema, Preflight, Handler)
    ; psl_exec_tool(Name, Schema, Preflight, Handler)
    ; psl_git_tool(Name, Schema, Preflight, Handler)
    ; psl_test_tool(Name, Schema, Preflight, Handler)
    ).

psl_catalog(Catalog) :-
    rlm_tool:tool_registry_create(Registry),
    call_cleanup(psl_catalog_(Registry, Catalog),
                 rlm_tool:tool_registry_destroy(Registry)).

psl_catalog_(Registry, Catalog) :-
    load_psl_tool_packs(Registry, LoadOutcome),
    psl_require_load_ok(LoadOutcome),
    rlm_tool:tool_discover(Registry, Schemas),
    rlm_tool_loader:rlm_tool_catalog(PackInfos0),
    % Scope the catalog to psl_tools packs only. rlm_tool_catalog/1
    % returns every declared pack in the loaded program (including
    % forgejo_core/github_core when those modules are consulted), but
    % Schemas here are the 11 schemas registered from psl_tools packs
    % alone. Flattening all packs would advertise 28 tools with no
    % schema in this catalog (manifest/schema mismatch).
    findall(PackInfo,
            ( member(PackInfo, PackInfos0),
              get_dict(library, PackInfo, Library),
              Library == psl_tools
            ),
            PackInfos),
    findall(Export,
            ( member(PackInfo, PackInfos),
              get_dict(tools, PackInfo, Tools),
              member(Export, Tools)
            ),
            Exports0),
    sort(Exports0, Exports),
    Catalog = psl_catalog{library:psl_tools,
                          packs:PackInfos,
                          exports:Exports,
                          schemas:Schemas,
                          tools:Schemas}.

psl_require_load_ok(ok(_)) :- !.
psl_require_load_ok(Outcome) :-
    throw(error(psl_catalog_error(load_failed(Outcome)), _)).

/* ------------------------------------------------------------------ */
/* Filesystem tools                                                     */
/* ------------------------------------------------------------------ */

psl_filesystem_tool(file_read, Schema,
                    psl_tools:file_read_preflight,
                    psl_tools:file_read_handler) :-
    file_read_schema(Schema).

psl_filesystem_tool(file_write, Schema,
                    psl_tools:file_write_preflight,
                    psl_tools:file_write_handler) :-
    file_write_schema(Schema).

psl_filesystem_tool(file_edit, Schema,
                    psl_tools:file_edit_preflight,
                    psl_tools:file_edit_handler) :-
    file_edit_schema(Schema).

psl_filesystem_tool(file_list, Schema,
                    psl_tools:file_list_preflight,
                    psl_tools:file_list_handler) :-
    file_list_schema(Schema).

psl_filesystem_tool(diff, Schema,
                    psl_tools:diff_preflight,
                    psl_tools:diff_handler) :-
    diff_schema(Schema).

psl_filesystem_tool(diff_apply, Schema,
                    psl_tools:diff_apply_preflight,
                    psl_tools:diff_apply_handler) :-
    diff_apply_schema(Schema).

file_read_schema(
    tool_schema{
        name:file_read,
        description:"Read one UTF-8 regular file beneath the registered workspace root",
        capability:tool(file_read),
        effect:read,
        arguments:_{type:object,
                    required:[path],
                    additional_properties:false,
                    properties:_{path:_{type:string}}},
        result:_{type:object,
                 required:[path,content,bytes,truncated],
                 additional_properties:false,
                 properties:_{path:_{type:string},
                              content:_{type:string},
                              bytes:_{type:integer},
                              truncated:_{type:boolean}}},
        limits:tool_limits{time_limit:5.0, max_output_bytes:65536}
    }).

file_list_schema(
    tool_schema{
        name:file_list,
        description:"List entries of one directory beneath the registered workspace root",
        capability:tool(file_list),
        effect:read,
        arguments:_{type:object,
                    required:[path],
                    additional_properties:false,
                    properties:_{path:_{type:string},
                                 max_entries:_{type:integer, minimum:1, maximum:1000}}},
        result:_{type:object,
                 required:[path,entries],
                 additional_properties:false,
                 properties:_{path:_{type:string},
                              entries:_{type:array, items:_{type:string}}}},
        limits:tool_limits{time_limit:5.0, max_output_bytes:65536}
    }).

file_write_schema(
    tool_schema{
        name:file_write,
        description:"Write a UTF-8 file beneath the registered workspace root, creating or truncating the target",
        capability:tool(file_write),
        effect:write,
        arguments:_{type:object,
                    required:[path,content],
                    additional_properties:false,
                    properties:_{path:_{type:string},
                                 content:_{type:string}}},
        result:_{type:object,
                 required:[path,bytes],
                 additional_properties:false,
                 properties:_{path:_{type:string},
                              bytes:_{type:integer}}},
        limits:tool_limits{time_limit:5.0, max_output_bytes:4096}
    }).

file_edit_schema(
    tool_schema{
        name:file_edit,
        description:"Replace old_text with new_text in one existing UTF-8 file beneath the registered workspace root",
        capability:tool(file_edit),
        effect:write,
        arguments:_{type:object,
                    required:[path,old_text,new_text],
                    additional_properties:false,
                    properties:_{path:_{type:string},
                                 old_text:_{type:string},
                                 new_text:_{type:string},
                                 replace_all:_{type:boolean}}},
        result:_{type:object,
                 required:[path,bytes,replacements],
                 additional_properties:false,
                 properties:_{path:_{type:string},
                              bytes:_{type:integer},
                              replacements:_{type:integer}}},
        limits:tool_limits{time_limit:5.0, max_output_bytes:4096}
    }).

diff_schema(
    tool_schema{
        name:diff,
        description:"Generate a unified diff between two UTF-8 texts",
        capability:tool(diff),
        effect:read,
        arguments:_{type:object,
                    required:[old_text,new_text],
                    additional_properties:false,
                    properties:_{old_text:_{type:string},
                                 new_text:_{type:string},
                                 path:_{type:string},
                                 context_lines:_{type:integer, minimum:0, maximum:10}}},
        result:_{type:object,
                 required:[path,diff,changed],
                 additional_properties:false,
                 properties:_{path:_{type:string},
                              diff:_{type:string},
                              changed:_{type:boolean}}},
        limits:tool_limits{time_limit:5.0, max_output_bytes:65536}
    }).

diff_apply_schema(
    tool_schema{
        name:diff_apply,
        description:"Apply a unified diff to a file beneath the registered workspace root",
        capability:tool(diff_apply),
        effect:write,
        arguments:_{type:object,
                    required:[path,diff],
                    additional_properties:false,
                    properties:_{path:_{type:string},
                                 diff:_{type:string},
                                 base:_{type:string}}},
        result:_{type:object,
                 required:[path,bytes,changed],
                 additional_properties:false,
                 properties:_{path:_{type:string},
                              bytes:_{type:integer},
                              changed:_{type:boolean}}},
        limits:tool_limits{time_limit:5.0, max_output_bytes:65536}
    }).

/* Preflights: mirror rlm_tool's project-read confinement pattern. */

file_read_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, path, Relative),
    psl_safe_relative_path(Relative, Segments),
    psl_require_root(Root),
    psl_reject_symlink_components(Root, Segments),
    absolute_file_name(Relative,
                       Absolute,
                       [ relative_to(Root),
                         access(read),
                         file_type(regular),
                         file_errors(fail),
                         solutions(first)
                       ]),
    psl_path_within_root(Root, Absolute),
    size_file(Absolute, Size),
    Size =< 65536,
    Normalized = json{path:Relative, absolute:Absolute, bytes:Size},
    Details = operation_details{target_path:Absolute, project_root:Root}.

file_list_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, path, Relative),
    psl_safe_relative_path(Relative, Segments),
    psl_require_root(Root),
    psl_reject_symlink_components(Root, Segments),
    absolute_file_name(Relative,
                       Absolute,
                       [ relative_to(Root),
                         access(read),
                         file_type(directory),
                         file_errors(fail),
                         solutions(first)
                       ]),
    psl_path_within_root(Root, Absolute),
    (   get_dict(max_entries, Args, MaxEntries0)
    ->  integer(MaxEntries0),
        MaxEntries0 >= 1, MaxEntries0 =< 1000,
        Normalized = json{path:Relative, absolute:Absolute,
                          max_entries:MaxEntries0}
    ;   Normalized = json{path:Relative, absolute:Absolute}
    ),
    Details = operation_details{target_path:Absolute, project_root:Root}.

file_write_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, path, Relative),
    psl_required_text(Args, content, Content),
    psl_safe_relative_path(Relative, Segments),
    psl_require_root(Root),
    psl_reject_symlink_components(Root, Segments),
    atom_string(RelativeAtom, Relative),
    directory_file_path(Root, RelativeAtom, Absolute),
    psl_path_within_root(Root, Absolute),
    psl_write_parent_exists(Root, Segments),
    string_bytes(Content, Octets, utf8),
    length(Octets, Bytes),
    Normalized = json{path:Relative, absolute:Absolute,
                      content:Content, bytes:Bytes},
    Details = operation_details{target_path:Absolute, project_root:Root}.

file_edit_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, path, Relative),
    psl_required_text(Args, old_text, OldText),
    psl_required_text(Args, new_text, NewText),
    psl_optional_bool(Args, replace_all, ReplaceAll, false),
    psl_safe_relative_path(Relative, Segments),
    psl_require_root(Root),
    psl_reject_symlink_components(Root, Segments),
    absolute_file_name(Relative,
                       Absolute,
                       [ relative_to(Root),
                         access(read),
                         file_type(regular),
                         file_errors(fail),
                         solutions(first)
                       ]),
    psl_path_within_root(Root, Absolute),
    size_file(Absolute, Size),
    Size =< 65536,
    OldText \== "",
    Normalized = json{path:Relative, absolute:Absolute,
                      old_text:OldText, new_text:NewText,
                      replace_all:ReplaceAll, bytes:Size},
    Details = operation_details{target_path:Absolute, project_root:Root}.

psl_write_parent_exists(Root, Segments) :-
    append(ParentSegments, [_Leaf], Segments),
    ( ParentSegments == []
    -> Parent = Root
    ; atomic_list_concat(ParentSegments, '/', ParentRelStringTmp),
      atom_string(ParentRelAtom, ParentRelStringTmp),
      directory_file_path(Root, ParentRelAtom, Parent)
    ),
    exists_directory(Parent).

% diff needs no workspace to generate a diff from two texts. When the
% arguments carry a file-shaped `path`, it is still confinement-checked
% exactly like the filesystem tools.
diff_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, old_text, OldText),
    psl_required_text(Args, new_text, NewText),
    psl_require_root(Root),
    (   get_dict(path, Args, Path0)
    ->  text_string(Path0, Relative),
        psl_safe_relative_path(Relative, Segments),
        psl_reject_symlink_components(Root, Segments),
        atom_string(RelativeAtom, Relative),
        directory_file_path(Root, RelativeAtom, Absolute),
        psl_path_within_root(Root, Absolute),
        PathText = Relative
    ;   PathText = "a/file",
        Absolute = Root
    ),
    (   get_dict(context_lines, Args, Context0)
    ->  integer(Context0), Context0 >= 0, Context0 =< 10
    ;   Context0 = 3
    ),
    string_bytes(OldText, OldOctets, utf8),
    length(OldOctets, OldBytes),
    OldBytes =< 65536,
    string_bytes(NewText, NewOctets, utf8),
    length(NewOctets, NewBytes),
    NewBytes =< 65536,
    Normalized = json{old_text:OldText,
                      new_text:NewText,
                      path:PathText,
                      context_lines:Context0},
    Details = operation_details{target_path:Absolute, project_root:Root}.

diff_apply_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, path, Relative),
    psl_required_text(Args, diff, DiffText),
    DiffText \== "",
    psl_safe_relative_path(Relative, Segments),
    psl_require_root(Root),
    psl_reject_symlink_components(Root, Segments),
    atom_string(RelativeAtom, Relative),
    directory_file_path(Root, RelativeAtom, Absolute),
    psl_path_within_root(Root, Absolute),
    psl_write_parent_exists(Root, Segments),
    (   get_dict(base, Args, Base0)
    ->  text_string(Base0, BaseText),
        BaseFromFile = false
    ;   BaseFromFile = true,
        (   absolute_file_name(Relative,
                               Absolute,
                               [ relative_to(Root),
                                 access(read),
                                 file_type(regular),
                                 file_errors(fail),
                                 solutions(first)
                               ])
        ->  size_file(Absolute, Size),
            Size =< 65536,
            BaseText = ""
        ;   \+ exists_file(Absolute),
            BaseText = ""
        )
    ),
    string_bytes(DiffText, DiffOctets, utf8),
    length(DiffOctets, DiffBytes),
    DiffBytes =< 65536,
    Normalized = json{path:Relative, absolute:Absolute, diff:DiffText,
                      base:BaseText, base_from_file:BaseFromFile},
    Details = operation_details{target_path:Absolute, project_root:Root}.

/* Handlers. */

file_read_handler(Args, Result) :-
    Relative = Args.path,
    Absolute = Args.absolute,
    setup_call_cleanup(open(Absolute, read, Stream, [encoding(utf8)]),
                       read_string(Stream, _, Content),
                       close(Stream)),
    size_file(Absolute, Size),
    Result = json{path:Relative, content:Content, bytes:Size,
                  truncated:false}.

file_list_handler(Args, Result) :-
    Relative = Args.path,
    Absolute = Args.absolute,
    directory_files(Absolute, Files0),
    exclude(psl_dot_entry, Files0, Files1),
    maplist(psl_entry_string, Files1, Strings),
    sort(Strings, Sorted),
    psl_apply_max_entries(Args, Sorted, Entries),
    Result = json{path:Relative, entries:Entries}.

psl_dot_entry('.').
psl_dot_entry('..').

psl_entry_string(Value, String) :-
    atom_string(Value, String).

psl_apply_max_entries(Args, Sorted, Entries) :-
    ( get_dict(max_entries, Args, Max)
    -> take(Max, Sorted, Entries)
    ; Entries = Sorted
    ).

take(0, _List, []) :- !.
take(_, [], []) :- !.
take(N, [X|Xs], [X|Ys]) :-
    N > 0,
    M is N - 1,
    take(M, Xs, Ys).

drop(_, [], []) :- !.
drop(0, Xs, Xs) :- !.
drop(N, [_|Xs], Ys) :-
    N > 0,
    M is N - 1,
    drop(M, Xs, Ys).

file_write_handler(Args, Result) :-
    Relative = Args.path,
    Absolute = Args.absolute,
    Content = Args.content,
    psl_write_file(Absolute, Content, Bytes),
    Result = json{path:Relative, bytes:Bytes}.

% psl_write_file/3 writes Content to Absolute, refusing to follow a
% symlink at the target and refusing to overwrite a non-regular file.
psl_write_file(Absolute, Content, Bytes) :-
    string_bytes(Content, Octets, utf8),
    length(Octets, Bytes),
    Bytes =< 65536,
    (   exists_file(Absolute)
    ->  \+ psl_is_symlink(Absolute),
        absolute_file_name(Absolute, Absolute, [file_type(regular), file_errors(fail), solutions(first)])
    ;   \+ psl_is_symlink(Absolute)
    ),
    setup_call_cleanup(open(Absolute, write, Stream, [encoding(utf8), type(text)]),
                       write_string_to_stream(Stream, Content),
                       close(Stream)).

write_string_to_stream(Stream, Content) :-
    ( string(Content)
    -> write(Stream, Content)
    ; atomic(Content)
    -> write(Stream, Content)
    ; throw(error(psl_write_error(invalid_content(Content)), _))
    ).

file_edit_handler(Args, Result) :-
    Relative = Args.path,
    Absolute = Args.absolute,
    setup_call_cleanup(open(Absolute, read, In, [encoding(utf8)]),
                       read_string(In, _, Content),
                       close(In)),
    psl_replace_text(Content, Args.old_text, Args.new_text,
                     Args.replace_all, Replaced, Replacements),
    psl_write_file(Absolute, Replaced, Bytes),
    Result = json{path:Relative, bytes:Bytes, replacements:Replacements}.

diff_handler(Args, Result) :-
    OldText = Args.old_text,
    NewText = Args.new_text,
    Path = Args.path,
    Context = Args.context_lines,
    psl_create_diff(OldText, NewText, Path, Context, DiffText),
    (   OldText == NewText
    ->  Changed = false
    ;   Changed = true
    ),
    Result = json{path:Path, diff:DiffText, changed:Changed}.

diff_apply_handler(Args, Result) :-
    Relative = Args.path,
    Absolute = Args.absolute,
    DiffText = Args.diff,
    BaseFromFile = Args.base_from_file,
    (   BaseFromFile == true
    ->  (   psl_require_root(Root),
            absolute_file_name(Relative,
                               Absolute,
                               [ relative_to(Root),
                                 access(read),
                                 file_type(regular),
                                 file_errors(fail),
                                 solutions(first)
                               ])
        ->  setup_call_cleanup(open(Absolute, read, Stream, [encoding(utf8)]),
                               read_string(Stream, _, BaseText),
                               close(Stream))
        ;   \+ exists_file(Absolute),
            BaseText = ""
        )
    ;   BaseText = Args.base
    ),
    psl_apply_unified_diff(BaseText, DiffText, Patched),
    psl_write_file(Absolute, Patched, Bytes),
    Result = json{path:Relative, bytes:Bytes, changed:true}.

psl_replace_text(Content, OldText, NewText, ReplaceAll, Replaced, Replacements) :-
    split_string(Content, OldText, "", Parts),
    length(Parts, PartCount),
    Found is PartCount - 1,
    ( Found < 1
    -> throw(error(psl_edit_error(old_text_not_found), _))
    ; true
    ),
    ( ReplaceAll == true, Found > 1
    -> Replacements = Found,
       atomic_list_concat(Parts, NewText, Replaced)
    ; ReplaceAll == true, Found =:= 1
    -> Replacements = 1,
       atomic_list_concat(Parts, NewText, Replaced)
    ; ReplaceAll == false, Found > 1
    -> take(2, Parts, Prefix),
       append(Prefix, Tail, Parts),
       atomic_list_concat(Prefix, NewText, Single1),
       atomic_list_concat([Single1|Tail], '', Replaced),
       Replacements = 1
    ; ReplaceAll == false, Found =:= 1
    -> Replacements = 1,
       atomic_list_concat(Parts, NewText, Replaced)
    ).

/* ------------------------------------------------------------------ */
/* Exec tools                                                           */
/* ------------------------------------------------------------------ */

psl_exec_tool(process_run, Schema,
              psl_tools:process_run_preflight,
              psl_tools:process_run_handler) :-
    process_run_schema(Schema).

process_run_schema(
    tool_schema{
        name:process_run,
        description:"Run one allowlisted executable with an argv array (never a shell string) inside the workspace root",
        capability:tool(process_run),
        effect:process,
        arguments:_{type:object,
                    required:[executable,argv],
                    additional_properties:false,
                    properties:_{executable:_{type:string},
                                 argv:_{type:array, items:_{type:string}},
                                 cwd:_{type:string},
                                 timeout_ms:_{type:integer, minimum:100, maximum:30000}}},
        result:_{type:object,
                 required:[exit_code,stdout,stderr,output_bytes,truncated],
                 additional_properties:false,
                 properties:_{exit_code:_{type:integer},
                              stdout:_{type:string},
                              stderr:_{type:string},
                              output_bytes:_{type:integer},
                              truncated:_{type:boolean}}},
        limits:tool_limits{time_limit:30.0, max_output_bytes:65536}
    }).

process_run_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, executable, ExeString),
    atom_string(Executable, ExeString),
    psl_require_basename(Executable),
    psl_process_allowlisted(Executable),
    psl_required_string_list(Args, argv, ArgvStrings),
    psl_open_cwd(Args, Cwd),
    psl_optional_timeout_ms(Args, TimeoutMs, 5000),
    Normalized = json{executable:Executable, argv:ArgvStrings,
                      cwd:Cwd, timeout_ms:TimeoutMs},
    Details = operation_details{executable:Executable, cwd:Cwd}.

process_run_handler(Args, Result) :-
    Executable = Args.executable,
    psl_argv_atoms(Args.argv, ArgvAtoms),
    TimeoutSeconds is Args.timeout_ms / 1000.0,
    TimeoutSeconds > 0,
    psl_run_process(Executable, ArgvAtoms, Args.cwd, TimeoutSeconds,
                    ExitCode, Stdout0, Stderr0),
    psl_truncate_output(Stdout0, 65536, Stdout, Truncated1),
    psl_truncate_output(Stderr0, 65536, Stderr, Truncated2),
    ( Truncated1 == true
    -> Truncated = true
    ; Truncated2 == true
    -> Truncated = true
    ; Truncated = false
    ),
    string_bytes(Stdout, OutBytes, utf8),
    string_bytes(Stderr, ErrBytes, utf8),
    length(OutBytes, OutLen),
    length(ErrBytes, ErrLen),
    OutputBytes is OutLen + ErrLen,
    Result = json{exit_code:ExitCode, stdout:Stdout, stderr:Stderr,
                  output_bytes:OutputBytes, truncated:Truncated}.

/* ------------------------------------------------------------------ */
/* Git tools (read-only)                                                */
/* ------------------------------------------------------------------ */

psl_git_tool(git_status, Schema,
             psl_tools:git_status_preflight,
             psl_tools:git_status_handler) :-
    git_status_schema(Schema).

psl_git_tool(git_log, Schema,
             psl_tools:git_log_preflight,
             psl_tools:git_log_handler) :-
    git_log_schema(Schema).

psl_git_tool(git_diff, Schema,
             psl_tools:git_diff_preflight,
             psl_tools:git_diff_handler) :-
    git_diff_schema(Schema).

git_status_schema(
    tool_schema{
        name:git_status,
        description:"Run read-only git status inside the workspace root via an argv array",
        capability:tool(git_status),
        effect:read,
        arguments:_{type:object,
                    required:[],
                    additional_properties:false,
                    properties:_{cwd:_{type:string},
                                 argv:_{type:array, items:_{type:string}}}},
        result:_{type:object,
                 required:[exit_code,stdout,stderr],
                 additional_properties:false,
                 properties:_{exit_code:_{type:integer},
                              stdout:_{type:string},
                              stderr:_{type:string}}},
        limits:tool_limits{time_limit:10.0, max_output_bytes:65536}
    }).

git_log_schema(
    tool_schema{
        name:git_log,
        description:"Run read-only git log inside the workspace root via an argv array",
        capability:tool(git_log),
        effect:read,
        arguments:_{type:object,
                    required:[],
                    additional_properties:false,
                    properties:_{cwd:_{type:string},
                                 argv:_{type:array, items:_{type:string}}}},
        result:_{type:object,
                 required:[exit_code,stdout,stderr],
                 additional_properties:false,
                 properties:_{exit_code:_{type:integer},
                              stdout:_{type:string},
                              stderr:_{type:string}}},
        limits:tool_limits{time_limit:10.0, max_output_bytes:65536}
    }).

git_diff_schema(
    tool_schema{
        name:git_diff,
        description:"Run read-only git diff inside the workspace root via an argv array",
        capability:tool(git_diff),
        effect:read,
        arguments:_{type:object,
                    required:[],
                    additional_properties:false,
                    properties:_{cwd:_{type:string},
                                 argv:_{type:array, items:_{type:string}}}},
        result:_{type:object,
                 required:[exit_code,stdout,stderr],
                 additional_properties:false,
                 properties:_{exit_code:_{type:integer},
                              stdout:_{type:string},
                              stderr:_{type:string}}},
        limits:tool_limits{time_limit:10.0, max_output_bytes:65536}
    }).

git_status_preflight(Args, Normalized, Details) :-
    psl_git_preflight(status, Args, Normalized, Details).

git_log_preflight(Args, Normalized, Details) :-
    psl_git_preflight(log, Args, Normalized, Details).

git_diff_preflight(Args, Normalized, Details) :-
    psl_git_preflight(diff, Args, Normalized, Details).

psl_git_preflight(Expected, Args, Normalized, Details) :-
    psl_open_cwd(Args, Cwd),
    psl_git_argv(Args, Expected, ArgvStrings),
    Normalized = json{cwd:Cwd, argv:ArgvStrings},
    Details = operation_details{executable:git, cwd:Cwd}.

psl_git_argv(Args, Expected, ArgvStrings) :-
    ( get_dict(argv, Args, Found)
    -> psl_string_list(Found, ArgvStrings),
       psl_require_git_subcommand(Expected, ArgvStrings)
    ; ArgvStrings = [Expected | DefaultTail],
      psl_git_default_tail(Expected, DefaultTail)
    ).

psl_git_default_tail(status, ["--porcelain"]).
psl_git_default_tail(log, ["--oneline", "-n", "10"]).
psl_git_default_tail(diff, ["--stat"]).

psl_require_git_subcommand(Expected, ArgvStrings) :-
    ArgvStrings = [Head|_Tail],
    atom_string(_ExpectedAtom, Expected),
    Head == Expected,
    \+ psl_git_forbidden_argv(ArgvStrings),
    !.
psl_require_git_subcommand(Expected, ArgvStrings) :-
    throw(error(psl_git_error(invalid_subcommand(Expected, ArgvStrings)), _)).

psl_git_forbidden_argv(Argv) :-
    member(Token, Argv),
    psl_git_forbidden_token(Token).
psl_git_forbidden_argv(Argv) :-
    member(Token, Argv),
    Token == "--force".
psl_git_forbidden_argv(Argv) :-
    member(Token, Argv),
    Token == "-f".

psl_git_forbidden_token(Token) :-
    memberchk(Token,
              ["push","delete","checkout","reset","clean","rm","commit",
               "add","branch","rebase","merge","revert","stash",
               "cherry-pick","reset"]).

git_status_handler(Args, Result) :-
    psl_git_handler(Args, Result).

git_log_handler(Args, Result) :-
    psl_git_handler(Args, Result).

git_diff_handler(Args, Result) :-
    psl_git_handler(Args, Result).

psl_git_handler(Args, Result) :-
    psl_argv_atoms(Args.argv, ArgvAtoms),
    psl_run_process(git, ArgvAtoms, Args.cwd, 10.0,
                    ExitCode, Stdout0, Stderr0),
    psl_truncate_output(Stdout0, 65536, Stdout, _T1),
    psl_truncate_output(Stderr0, 65536, Stderr, _T2),
    Result = json{exit_code:ExitCode, stdout:Stdout, stderr:Stderr}.

/* ------------------------------------------------------------------ */
/* Test tools                                                           */
/* ------------------------------------------------------------------ */

psl_test_tool(test_run, Schema,
              psl_tools:test_run_preflight,
              psl_tools:test_run_handler) :-
    test_run_schema(Schema).

test_run_schema(
    tool_schema{
        name:test_run,
        description:"Run tests with an allowlisted runner enum and argv array inside the workspace root",
        capability:tool(test_run),
        effect:process,
        arguments:_{type:object,
                    required:[runner,argv],
                    additional_properties:false,
                    properties:_{runner:_{type:string,
                                           enum:["npm","node","pytest","cargo","go"]},
                                 argv:_{type:array, items:_{type:string}},
                                 cwd:_{type:string},
                                 timeout_ms:_{type:integer, minimum:100, maximum:120000}}},
        result:_{type:object,
                 required:[passed,failed,skipped,duration_ms,output],
                 additional_properties:false,
                 properties:_{passed:_{type:integer},
                              failed:_{type:integer},
                              skipped:_{type:integer},
                              duration_ms:_{type:integer},
                              output:_{type:string}}},
        limits:tool_limits{time_limit:120.0, max_output_bytes:65536}
    }).

test_run_preflight(Args, Normalized, Details) :-
    psl_required_text(Args, runner, RunnerString),
    atom_string(Runner, RunnerString),
    psl_require_basename(Runner),
    psl_test_runner_allowlisted(Runner),
    psl_required_string_list(Args, argv, ArgvStrings),
    psl_open_cwd(Args, Cwd),
    psl_optional_timeout_ms(Args, TimeoutMs, 60000),
    Normalized = json{runner:Runner, argv:ArgvStrings,
                      cwd:Cwd, timeout_ms:TimeoutMs},
    Details = operation_details{executable:Runner, cwd:Cwd}.

test_run_handler(Args, Result) :-
    Runner = Args.runner,
    psl_argv_atoms(Args.argv, ArgvAtoms),
    get_time(Start),
    psl_run_process(Runner, ArgvAtoms, Args.cwd, 120.0,
                    ExitCode, Stdout0, Stderr0),
    get_time(End),
    DurationMs is round((End - Start) * 1000),
    psl_truncate_output(Stdout0, 65536, Stdout, _T1),
    psl_truncate_output(Stderr0, 65536, Stderr, _T2),
    format(string(Output), '~w~w', [Stdout, Stderr]),
    psl_truncate_output(Output, 65536, OutputBounded, _T3),
    psl_parse_counts(OutputBounded, ExitCode, Passed, Failed, Skipped),
    Result = json{passed:Passed, failed:Failed, skipped:Skipped,
                  duration_ms:DurationMs, output:OutputBounded}.

/* ------------------------------------------------------------------ */
/* Shared confinement, argument and process helpers                    */
/* ------------------------------------------------------------------ */

psl_open_cwd(Args, Cwd) :-
    ( get_dict(cwd, Args, Cwd0)
    -> text_string(Cwd0, Relative),
       psl_safe_relative_path(Relative, Segments),
       psl_require_root(Root),
       psl_reject_symlink_components(Root, Segments),
       absolute_file_name(Relative,
                          Cwd,
                          [ relative_to(Root),
                            access(read),
                            file_type(directory),
                            file_errors(fail),
                            solutions(first)
                          ]),
       psl_path_within_root(Root, Cwd)
    ; psl_require_root(Root),
      Root = Cwd
    ).

psl_optional_timeout_ms(Args, TimeoutMs, Default) :-
    ( get_dict(timeout_ms, Args, Found)
    -> integer(Found), Found >= 100, Found =< 120000,
       TimeoutMs = Found
    ; TimeoutMs = Default
    ).

text_string(Value, String) :-
    ( string(Value)
    -> String = Value
    ; atom(Value)
    -> atom_string(Value, String)
    ; throw(error(psl_argument_error(invalid_text(Value)), _))
    ).

psl_required_text(Args, Key, Value) :-
    ( get_dict(Key, Args, Found)
    -> text_string(Found, Value)
    ; throw(error(psl_argument_error(missing(Key)), _))
    ).

psl_optional_bool(Args, Key, Value, Default) :-
    ( get_dict(Key, Args, Found)
    -> ( memberchk(Found, [true, false]) -> Value = Found ; throw(error(psl_argument_error(invalid_boolean(Key, Found)), _)) )
    ; Value = Default
    ).

psl_required_string_list(Args, Key, Strings) :-
    ( get_dict(Key, Args, Found)
    -> psl_string_list(Found, Strings)
    ; throw(error(psl_argument_error(missing(Key)), _))
    ).

psl_string_list(Value, Strings) :-
    ( is_list(Value)
    -> maplist(text_string, Value, Strings)
    ; throw(error(psl_argument_error(invalid_string_list(Value)), _))
    ).

psl_argv_atoms(Strings, Atoms) :-
    maplist(psl_string_atom, Strings, Atoms).

psl_string_atom(String, Atom) :-
    atom_string(Atom, String).

/* Confinement pattern: copied from rlm_tool's project-read tool so
   this pack cannot invent a weaker variant. */

psl_safe_relative_path(Path, Segments) :-
    string(Path),
    Path \== "",
    \+ sub_string(Path, 0, 1, _, "/"),
    \+ sub_string(Path, _, _, _, "\\"),
    \+ sub_string(Path, _, _, _, "\u0000"),
    split_string(Path, "/", "", Segments),
    Segments \== [],
    maplist(psl_safe_path_segment, Segments).

psl_safe_path_segment(Segment) :-
    Segment \== "",
    Segment \== ".",
    Segment \== "..".

psl_reject_symlink_components(Root, Segments) :-
    psl_reject_symlink_components_(Segments, Root).

psl_reject_symlink_components_([], _).
psl_reject_symlink_components_([Segment|_Segments], Parent) :-
    atom_string(SegmentAtom, Segment),
    directory_file_path(Parent, SegmentAtom, Candidate),
    psl_is_symlink(Candidate),
    !,
    throw(error(psl_confinement_error(symlink_component(Candidate)), _)).
psl_reject_symlink_components_([Segment|Segments], Parent) :-
    atom_string(SegmentAtom, Segment),
    directory_file_path(Parent, SegmentAtom, Candidate),
    psl_reject_symlink_components_(Segments, Candidate).

psl_is_symlink(Path) :-
    catch(read_link(Path, _, _), _, fail).

psl_path_within_root('/', Absolute) :-
    sub_atom(Absolute, 0, 1, _, '/'),
    !.
psl_path_within_root(Root, Absolute) :-
    atom_concat(Root, '/', Prefix),
    sub_atom(Absolute, 0, _, _, Prefix).

/* Process execution: argv arrays only, never a shell. */

psl_run_process(Executable, Argv, Cwd, TimeoutSeconds,
                ExitCode, Stdout, Stderr) :-
    TimeoutSeconds > 0,
    Max = TimeoutSeconds,
    Options = [cwd(Cwd),
               stdin(null),
               stdout(pipe(Out, [encoding(utf8)])),
               stderr(pipe(Err, [encoding(utf8)])),
               process(Pid)],
    process_create(path(Executable), Argv, Options),
    catch(call_with_time_limit(Max,
                             psl_read_process_output(Pid, Out, Err,
                                                     Stdout0, Stderr0,
                                                     Status)),
          TimeoutEx,
          ( catch(process_kill(Pid), _, true),
            catch((close(Out), close(Err)), _, true),
            catch(process_wait(Pid, _), _, true),
            throw(TimeoutEx)
          )),
    Stdout = Stdout0,
    Stderr = Stderr0,
    psl_exit_code(Status, ExitCode).

psl_read_process_output(Pid, Out, Err, Stdout, Stderr, Status) :-
    read_string(Out, _, Stdout0),
    read_string(Err, _, Stderr0),
    close(Out),
    close(Err),
    process_wait(Pid, Status),
    Stdout = Stdout0,
    Stderr = Stderr0.

psl_exit_code(exit(Code), Code) :- integer(Code), !.
psl_exit_code(killed(Signal), Code) :-
    integer(Signal), !,
    Code is 128 + Signal.
psl_exit_code(_, 1).

psl_truncate_output(Value, _Max, Value, false) :-
    string_bytes(Value, Octets, utf8),
    length(Octets, Len),
    Len =< 65536,
    !.
psl_truncate_output(Value, Max, Truncated, true) :-
    sub_string(Value, 0, Max, _, Truncated).

/* Heuristic test-output counting for test_run. */

psl_parse_counts(Output, ExitCode, Passed, Failed, Skipped) :-
    split_string(Output, "\n", "", Lines),
    psl_count_keyword(Lines, [passed, passing], Passed0),
    psl_count_keyword(Lines, [failed, failing], Failed0),
    psl_count_keyword(Lines, [skipped, skip], Skipped0),
    ( Passed0 == 0, Failed0 == 0
    -> ( ExitCode == 0 -> Passed = 1, Failed = 0 ; Passed = 0, Failed = 1 )
    ; Passed = Passed0, Failed = Failed0
    ),
    Skipped = Skipped0.

psl_count_keyword(Lines, Keywords, Total) :-
    findall(N,
            ( member(Line, Lines),
              psl_keyword_count_in_line(Line, Keywords, N)
            ),
            Counts),
    sum_list(Counts, Total).

psl_keyword_count_in_line(Line, Keywords, N) :-
    split_string(Line, " \t,;:", "", Words),
    psl_scan_words(Words, Keywords, N).

psl_scan_words([], _, 0).
psl_scan_words([W1, W2|Rest], Keywords, N) :-
    memberchk(W2, Keywords),
    psl_word_int(W1, N),
    !,
    psl_scan_words(Rest, Keywords, RestN),
    NTotal is N + RestN,
    N = NTotal.
psl_scan_words([_|Rest], Keywords, N) :-
    psl_scan_words(Rest, Keywords, N).

psl_word_int(Value, N) :-
    atom_string(Value, String),
    string_codes(String, Codes),
    maplist(psl_digit_code, Codes),
    Codes \== [],
    number_codes(N, Codes).
psl_word_int(_, _) :- fail.

psl_digit_code(Code) :- Code >= 48, Code =< 57.

/* ------------------------------------------------------------------ */
/* Pure Prolog unified diff                                            */
/* ------------------------------------------------------------------ */

psl_create_diff(OldText, NewText, Path, Context, DiffText) :-
    psl_split_lines(OldText, OldLines),
    psl_split_lines(NewText, NewLines),
    psl_lcs_diff(OldLines, NewLines, Ops),
    (   psl_ops_all_equal(Ops)
    ->  DiffText = ""
    ;   psl_ops_to_hunks(Ops, Context, Hunks),
        (   Hunks == []
        ->  DiffText = ""
        ;   format(string(Header), "--- a/~w\n+++ b/~w\n", [Path, Path]),
            maplist(psl_format_hunk, Hunks, HunkStrings),
            atomics_to_string([Header|HunkStrings], "", DiffTextString),
            DiffText = DiffTextString
        )
    ).

psl_split_lines("", []) :- !.
psl_split_lines(Text, Lines) :-
    split_string(Text, "\n", "", Parts0),
    (   sub_string(Text, _, _, _, "\n")
    ->  Parts = Parts0
    ;   last(Parts0, Last),
        Last \== "",
        reverse(Parts0, [Last|RevRest]),
        reverse([Last|RevRest], Parts)
    ;   Parts = Parts0
    ),
    psl_strip_newlines(Parts, Lines).

psl_strip_newlines([], []).
psl_strip_newlines([Line|Lines], [Stripped|StrippedLines]) :-
    (   sub_string(Line, _, _, _, "\r")
    ->  sub_string(Line, 0, _, 0, Stripped)
    ;   Stripped = Line
    ),
    psl_strip_newlines(Lines, StrippedLines).

psl_ops_all_equal([]) :- !.
psl_ops_all_equal([equal(_)|Rest]) :- psl_ops_all_equal(Rest).

psl_lcs_diff([], NewLines, Ops) :- maplist(psl_add_op, NewLines, Ops).
psl_lcs_diff(OldLines, [], Ops) :- maplist(psl_del_op, OldLines, Ops).
psl_lcs_diff([Old|OldRest], [New|NewRest], Ops) :-
    (   Old == New
    ->  psl_lcs_diff(OldRest, NewRest, Rest),
        Ops = [equal(Old)|Rest]
    ;   psl_lcs_len(OldRest, [New|NewRest], LenDel),
        psl_lcs_len([Old|OldRest], NewRest, LenAdd),
        (   LenDel >= LenAdd
        ->  psl_lcs_diff(OldRest, [New|NewRest], Rest),
            Ops = [del(Old)|Rest]
        ;   psl_lcs_diff([Old|OldRest], NewRest, Rest),
            Ops = [add(New)|Rest]
        )
    ).

psl_lcs_len([], _, 0) :- !.
psl_lcs_len(_, [], 0) :- !.
psl_lcs_len([H|T], [H|T2], L) :-
    !,
    psl_lcs_len(T, T2, L0),
    L is L0+1.
psl_lcs_len([H|T], [H2|T2], L) :-
    H \== H2,
    psl_lcs_len(T, [H2|T2], L1),
    psl_lcs_len([H|T], T2, L2),
    L is max(L1, L2).

psl_add_op(Line, add(Line)).
psl_del_op(Line, del(Line)).

psl_ops_to_hunks(Ops, Context, Hunks) :-
    psl_annotate_ops(Ops, 1, 1, Annotated),
    psl_first_change(Annotated, First, Last),
    (   First == none
    ->  Hunks = []
    ;   psl_trim_hunk_range(Annotated, Context, First, Last, HunkLines),
        psl_hunk_from_lines(HunkLines, Hunk),
        (   get_dict(lines, Hunk, Lines),
            Lines \== []
        ->  Hunks = [Hunk]
        ;   Hunks = []
        )
    ).

psl_first_change(Annotated, FirstIdx, LastIdx) :-
    psl_first_change_(Annotated, 0, none, none, FirstIdx, LastIdx).

psl_first_change_([], _, First, Last, First, Last).
psl_first_change_([Op|Ops], Idx, First0, Last0, First, Last) :-
    Idx1 is Idx+1,
    (   psl_annotated_change(Op)
    ->  (   First0 == none
        ->  First1 = Idx
        ;   First1 = First0
        ),
        Last1 = Idx
    ;   First1 = First0,
        Last1 = Last0
    ),
    psl_first_change_(Ops, Idx1, First1, Last1, First, Last).

psl_trim_hunk_range(Annotated, Context, First, Last, HunkLines) :-
    Start is max(0, First - Context),
    length(Annotated, AnnLen),
    MaxEnd is AnnLen - 1,
    End is min(Last + Context, MaxEnd),
    psl_take_range(Annotated, Start, End, HunkLines).

psl_take_range(Annotated, Start, End, HunkLines) :-
    psl_take_range_(Annotated, Start, End, 0, HunkLines).

psl_take_range_([], _, _, _, []).
psl_take_range_([Op|Ops], Start, End, Idx, HunkLines) :-
    (   Idx >= Start, Idx =< End
    ->  HunkLines = [Op|Rest],
        Idx1 is Idx+1,
        psl_take_range_(Ops, Start, End, Idx1, Rest)
    ;   Idx1 is Idx+1,
        psl_take_range_(Ops, Start, End, Idx1, HunkLines)
    ).

psl_hunk_from_lines(Lines, hunk{old_start:OS,
                                old_len:OL,
                                new_start:NS,
                                new_len:NL,
                                lines:Lines}) :-
    psl_first_line_numbers(Lines, OS, NS),
    psl_count_old(Lines, OL),
    psl_count_new(Lines, NL).

psl_annotate_ops([], _, _, []).
psl_annotate_ops([equal(Line)|Ops], OldN, NewN, [equal(Line, OldN, NewN)|Rest]) :-
    OldN1 is OldN+1,
    NewN1 is NewN+1,
    psl_annotate_ops(Ops, OldN1, NewN1, Rest).
psl_annotate_ops([del(Line)|Ops], OldN, NewN, [del(Line, OldN, NewN)|Rest]) :-
    OldN1 is OldN+1,
    psl_annotate_ops(Ops, OldN1, NewN, Rest).
psl_annotate_ops([add(Line)|Ops], OldN, NewN, [add(Line, OldN, NewN)|Rest]) :-
    NewN1 is NewN+1,
    psl_annotate_ops(Ops, OldN, NewN1, Rest).

psl_annotated_equal(equal(_, _, _)).
psl_annotated_change(del(_, _, _)).
psl_annotated_change(add(_, _, _)).

psl_split_ops([], _, []).
psl_split_ops(Annotated, Context, Groups) :-
    psl_split_ops_(Annotated, Context, [], [], Groups).

psl_split_ops_([], _, Current, Groups, [Group|Groups]) :-
    reverse(Current, Group),
    Group \== [],
    !.
psl_split_ops_([], _, Current, Groups, Groups) :-
    reverse(Current, Group),
    Group == [],
    !.
psl_split_ops_([Op|Ops], Context, Current, Groups, All) :-
    (   psl_annotated_change(Op)
    ->  psl_split_ops_(Ops, Context, [Op|Current], Groups, All)
    ;   psl_annotated_equal(Op)
    ->  (   Current == []
        ->  psl_split_ops_(Ops, Context, [Op], Groups, All)
        ;   % Equals after a change: append to current group, then
            % check whether the run is too long to separate hunks.
            psl_equal_run([Op|Ops], Run, Rest),
            (   length(Run, Len),
                Len > 2*Context
            ->  % Close the current group; the trailing Context lines
                % of Run start the next group.
                reverse(Current, Group),
                Group \== [],
                take_suffix(Context, Run, Trailing),
                psl_split_ops_(Rest, Context, Trailing, [Group|Groups], All)
            ;   append(Current, Run, Current1),
                psl_split_ops_(Rest, Context, Current1, Groups, All)
            )
        )
    ;   throw(error(psl_diff_error(invalid_op(Op)), _))
    ).

take_suffix(_, [], []).
take_suffix(0, Rest, Rest) :- !.
take_suffix(N, [_|Rest], Suffix) :-
    N > 0,
    N1 is N-1,
    take_suffix(N1, Rest, Suffix).

psl_equal_run([], [], []).
psl_equal_run([Op|Ops], [Op|Run], Rest) :-
    psl_annotated_equal(Op),
    psl_equal_run(Ops, Run, Rest).
psl_equal_run([Op|Ops], [], [Op|Ops]) :-
    \+ psl_annotated_equal(Op).

psl_hunk_from_group(Context, Group, hunk{old_start:OS,
                                         old_len:OL,
                                         new_start:NS,
                                         new_len:NL,
                                         lines:Lines}) :-
    psl_trim_group(Group, Context, Trimmed),
    Lines = Trimmed,
    psl_first_line_numbers(Trimmed, OS, NS),
    psl_count_old(Trimmed, OL),
    psl_count_new(Trimmed, NL).

psl_trim_group(Group, Context, Trimmed) :-
    psl_trim_leading(Group, Context, Trimmed0),
    psl_trim_trailing(Trimmed0, Context, Trimmed).

psl_trim_leading([], _, []).
psl_trim_leading([Op|Ops], Context, Trimmed) :-
    psl_annotated_equal(Op),
    (   Context == 0
    ->  psl_trim_leading(Ops, 0, Trimmed)
    ;   psl_count_leading_equals(Ops, Left),
        (   Left < Context
        ->  Trimmed = [Op|TrimmedRest],
            psl_trim_leading(Ops, Context, TrimmedRest)
        ;   psl_trim_leading(Ops, 0, Trimmed)
        )
    ).
psl_trim_leading(Ops, _, Ops).

psl_trim_trailing([], _, []).
psl_trim_trailing([Op|Ops], Context, Trimmed) :-
    psl_trim_trailing(Ops, Context, Rest),
    (   psl_annotated_equal(Op),
        Rest == []
    ->  psl_count_trailing_equals([Op|Ops], Cnt),
        (   Cnt > Context
        ->  Trimmed = Rest
        ;   Trimmed = [Op|Rest]
        )
    ;   Trimmed = [Op|Rest]
    ).

psl_count_leading_equals([], 0).
psl_count_leading_equals([Op|Ops], N) :-
    (   psl_annotated_equal(Op)
    ->  psl_count_leading_equals(Ops, N0), N is N0+1
    ;   N = 0
    ).

psl_count_trailing_equals([], 0).
psl_count_trailing_equals([Op|Ops], N) :-
    (   psl_annotated_equal(Op)
    ->  psl_count_trailing_equals(Ops, N0), N is N0+1
    ;   N = 0
    ).

psl_first_line_numbers([], 1, 1).
psl_first_line_numbers([equal(_, O, N)|_], O, N) :- !.
psl_first_line_numbers([del(_, O, _)|_], O, O) :- !.
psl_first_line_numbers([add(_, _, N)|_], 1, N) :- !.
psl_first_line_numbers([_|Rest], O, N) :- psl_first_line_numbers(Rest, O, N).

psl_count_old([], 0).
psl_count_old([equal(_, _, _)|Rest], N) :- psl_count_old(Rest, N0), N is N0+1.
psl_count_old([del(_, _, _)|Rest], N) :- psl_count_old(Rest, N0), N is N0+1.
psl_count_old([add(_, _, _)|Rest], N) :- psl_count_old(Rest, N).

psl_count_new([], 0).
psl_count_new([equal(_, _, _)|Rest], N) :- psl_count_new(Rest, N0), N is N0+1.
psl_count_new([add(_, _, _)|Rest], N) :- psl_count_new(Rest, N0), N is N0+1.
psl_count_new([del(_, _, _)|Rest], N) :- psl_count_new(Rest, N).

psl_format_hunk(hunk{old_start:OS, old_len:OL, new_start:NS, new_len:NL, lines:Lines},
                String) :-
    format(string(Hdr), "@@ -~w,~w +~w,~w @@\n", [OS, OL, NS, NL]),
    (   Lines == []
    ->  Body = ""
    ;   maplist(psl_format_line, Lines, Formatted),
        atomics_to_string(Formatted, "", BodyString),
        Body = BodyString
    ),
    string_concat(Hdr, Body, String).

psl_format_line(equal(Line, _, _), S) :- format(string(S), " ~w\n", [Line]).
psl_format_line(del(Line, _, _), S) :- format(string(S), "-~w\n", [Line]).
psl_format_line(add(Line, _, _), S) :- format(string(S), "+~w\n", [Line]).

psl_hunk_empty(Hunk) :-
    get_dict(lines, Hunk, []),
    !.
psl_hunk_empty(_) :- fail.

/* Apply a unified diff to a base text. */

psl_apply_unified_diff(BaseText, DiffText, PatchedText) :-
    (   DiffText == ""
    ->  PatchedText = BaseText
    ;   split_string(DiffText, "\n", "", DiffLines0),
        psl_parse_unified_diff(DiffLines0, Hunks),
        psl_split_lines(BaseText, BaseLines),
        psl_apply_hunks(BaseLines, Hunks, PatchedLines),
        (   PatchedLines == []
        ->  PatchedText = ""
        ;   atomic_list_concat(PatchedLines, "\n", Body),
            (   Body == ""
            ->  PatchedText = ""
            ;   string_concat(Body, "\n", PatchedText)
            )
        )
    ).

psl_parse_unified_diff([], []).
psl_parse_unified_diff([Line|Lines], Hunks) :-
    (   sub_string(Line, 0, 2, _, "@@")
    ->  psl_parse_hunk_header(Line, Hunk0),
        psl_parse_hunk_body(Lines, BodyLines, Rest),
        Hunk0 = hunk{old_start:OS, old_len:OL, new_start:NS, new_len:NL},
        (   OL == 0, NL == 0
        ->  throw(error(psl_diff_error(empty_hunk), _))
        ;   true
        ),
        Hunk = hunk{old_start:OS, old_len:OL, new_start:NS, new_len:NL,
                    lines:BodyLines},
        psl_parse_unified_diff(Rest, RestHunks),
        Hunks = [Hunk|RestHunks]
    ;   psl_parse_unified_diff(Lines, Hunks)
    ).

psl_parse_hunk_header(Line, hunk{old_start:OS, old_len:OL,
                                 new_start:NS, new_len:NL}) :-
    split_string(Line, " ", "", Parts),
    Parts = [_, OldPart, NewPart|_],
    psl_strip_range_sign(OldPart, OldRange),
    psl_strip_range_sign(NewPart, NewRange),
    psl_parse_range(OldRange, OS, OL),
    psl_parse_range(NewRange, NS, NL).

psl_strip_range_sign(Part, Range) :-
    (   sub_string(Part, 0, 1, _, "-")
    ->  sub_string(Part, 1, _, 0, Range)
    ;   sub_string(Part, 0, 1, _, "+")
    ->  sub_string(Part, 1, _, 0, Range)
    ;   Range = Part
    ).

psl_parse_range(Part, Start, Len) :-
    (   sub_string(Part, _, _, _, ",")
    ->  split_string(Part, ",", "", [StartStr, LenStr]),
        atom_number(StartStr, Start),
        atom_number(LenStr, Len)
    ;   atom_number(Part, Start),
        Len = 1
    ).

psl_parse_hunk_body(Lines, Body, Rest) :-
    psl_parse_hunk_body_acc(Lines, [], RevBody, Rest),
    reverse(RevBody, Body).

psl_parse_hunk_body_acc([], Body, Body, []).
psl_parse_hunk_body_acc([Line|Lines], Acc, Body, Rest) :-
    (   sub_string(Line, 0, 2, _, "@@"),
        Acc \== []
    ->  Body = Acc,
        Rest = [Line|Lines]
    ;   Line == "",
        Acc == []
    ->  psl_parse_hunk_body_acc(Lines, Acc, Body, Rest)
    ;   Line == "",
        Acc \== []
    ->  Body = Acc,
        psl_skip_empty_lines(Lines, Rest)
    ;   psl_must_be_hunk_line(Line),
        psl_parse_hunk_body_acc(Lines, [Line|Acc], Body, Rest)
    ).

psl_skip_empty_lines([], []).
psl_skip_empty_lines([""|Lines], Rest) :-
    psl_skip_empty_lines(Lines, Rest).
psl_skip_empty_lines([Line|Lines], [Line|Lines]) :- Line \== "".

psl_must_be_hunk_line(Line) :-
    (   sub_string(Line, 0, 1, _, " ")
    ;   sub_string(Line, 0, 1, _, "-")
    ;   sub_string(Line, 0, 1, _, "+")
    ),
    !.
psl_must_be_hunk_line(Line) :-
    throw(error(psl_diff_error(bad_hunk_line(Line)), _)).

psl_apply_hunks(BaseLines, Hunks, PatchedLines) :-
    psl_apply_hunks_(BaseLines, Hunks, 0, PatchedLines).

psl_apply_hunks_(Lines, [], _, Lines) :- !.
psl_apply_hunks_(BaseLines, [Hunk|Hunks], Offset, Patched) :-
    Hunk = hunk{old_start:OldStart, old_len:OldLen,
                new_start:NewStart, new_len:_NewLen, lines:Body},
    _ = NewStart,
    (   OldLen == 0
    ->  BeforeLen = OldStart
    ;   BeforeLen is OldStart-1
    ),
    AdjustedBefore is BeforeLen + Offset,
    take(AdjustedBefore, BaseLines, Before),
    drop(AdjustedBefore, BaseLines, After),
    psl_hunk_old_lines(Body, ExpectedOld),
    length(ExpectedOld, ExpectedLen),
    ExpectedLen == OldLen,
    take(ExpectedLen, After, ActualOld),
    (   ActualOld == ExpectedOld
    ->  true
    ;   throw(error(psl_diff_error(diff_conflict(pos=AdjustedBefore+1,
                                                  expected=ExpectedOld,
                                                  actual=ActualOld)), _))
    ),
    drop(ExpectedLen, After, Remainder),
    psl_hunk_new_lines(Body, NewLines),
    length(NewLines, InsertedLen),
    append(Before, NewLines, PatchedPrefix),
    append(PatchedPrefix, Remainder, PatchedSoFar),
    NewOffset is Offset + InsertedLen - OldLen,
    psl_apply_hunks_(PatchedSoFar, Hunks, NewOffset, Patched).

psl_hunk_old_lines([], []).
psl_hunk_old_lines([Line|Lines], Old) :-
    (   sub_string(Line, 0, 1, _, " ")
    ->  sub_string(Line, 1, _, 0, Content),
        Old = [Content|Rest],
        psl_hunk_old_lines(Lines, Rest)
    ;   sub_string(Line, 0, 1, _, "-")
    ->  sub_string(Line, 1, _, 0, Content),
        Old = [Content|Rest],
        psl_hunk_old_lines(Lines, Rest)
    ;   sub_string(Line, 0, 1, _, "+")
    ->  psl_hunk_old_lines(Lines, Old)
    ;   throw(error(psl_diff_error(bad_hunk_line(Line)), _))
    ).

psl_hunk_new_lines([], []).
psl_hunk_new_lines([Line|Lines], New) :-
    (   sub_string(Line, 0, 1, _, " ")
    ->  sub_string(Line, 1, _, 0, Content),
        New = [Content|Rest],
        psl_hunk_new_lines(Lines, Rest)
    ;   sub_string(Line, 0, 1, _, "+")
    ->  sub_string(Line, 1, _, 0, Content),
        New = [Content|Rest],
        psl_hunk_new_lines(Lines, Rest)
    ;   sub_string(Line, 0, 1, _, "-")
    ->  psl_hunk_new_lines(Lines, New)
    ;   throw(error(psl_diff_error(bad_hunk_line(Line)), _))
    ).
