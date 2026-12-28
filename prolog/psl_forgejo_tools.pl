:- module(psl_forgejo_tools,
          [ load_forgejo_pack/2,
            forgejo_configure/2,
            forgejo_configure_clear/0
          ]).

/** <module> Forgejo API tool pack

One deterministic loading unit for Forgejo API tools, following the
`rlm_tool_loader` pack/manifest contract. Responsibilities are split:

- availability     -- this module's `tool_pack`/`tool_pack_manifest`,
- permission       -- per-tool `capability:tool(Name)`,
- authority sizing -- reads use effect `read`; writes (issue create,
  comment and close, pull-request create and merge) use effect
  `network_write`, which never takes the read path and requires host
  authority.

Credentials are never hardcoded and never appear in schemas: the base
URL is a trusted host configuration value and the API token is read from
an environment variable whose *name* is part of host configuration.
Tool arguments never carry either value.
*/

:- use_module(library(http/http_json)).
:- use_module(library(http/http_open)).
:- use_module(library(http/http_ssl_plugin)).
:- use_module(library(lists)).

:- multifile rlm_tool_loader:tool_pack/2.
:- multifile rlm_tool_loader:tool_pack_manifest/2.

rlm_tool_loader:tool_pack(forgejo_core,
                         psl_forgejo_tools:load_forgejo_pack).

rlm_tool_loader:tool_pack_manifest(
    forgejo_core,
    tool_pack_manifest{
        library:psl_forgejo_tools,
        category:forgejo,
        tools:[tool_export{name:forgejo_repo_list,
                           capability:tool(forgejo_repo_list),
                           effect:read},
               tool_export{name:forgejo_repo_get,
                           capability:tool(forgejo_repo_get),
                           effect:read},
               tool_export{name:forgejo_issue_list,
                           capability:tool(forgejo_issue_list),
                           effect:read},
               tool_export{name:forgejo_issue_get,
                           capability:tool(forgejo_issue_get),
                           effect:read},
               tool_export{name:forgejo_issue_create,
                           capability:tool(forgejo_issue_create),
                           effect:network_write},
               tool_export{name:forgejo_issue_comment,
                           capability:tool(forgejo_issue_comment),
                           effect:network_write},
               tool_export{name:forgejo_issue_close,
                           capability:tool(forgejo_issue_close),
                           effect:network_write},
               tool_export{name:forgejo_pr_list,
                           capability:tool(forgejo_pr_list),
                           effect:read},
               tool_export{name:forgejo_pr_get,
                           capability:tool(forgejo_pr_get),
                           effect:read},
               tool_export{name:forgejo_pr_create,
                           capability:tool(forgejo_pr_create),
                           effect:network_write},
               tool_export{name:forgejo_pr_merge,
                           capability:tool(forgejo_pr_merge),
                           effect:network_write},
               tool_export{name:forgejo_branch_list,
                           capability:tool(forgejo_branch_list),
                           effect:read},
               tool_export{name:forgejo_commit_list,
                           capability:tool(forgejo_commit_list),
                           effect:read},
               tool_export{name:forgejo_release_list,
                           capability:tool(forgejo_release_list),
                           effect:read},
               tool_export{name:forgejo_file_read,
                           capability:tool(forgejo_file_read),
                           effect:read}]
    }).

/* ------------------------------------------------------------------ */
/* Trusted host configuration                                          */
/* ------------------------------------------------------------------ */

:- dynamic forgejo_base_url/1.
:- dynamic forgejo_token_env/1.

%!  forgejo_configure(+BaseURL, +TokenEnv) is det.
%
%   Set the Forgejo API base URL (for example `https://host/api`) and
%   the name of the environment variable holding the API token. Only
%   the variable name is stored; the token value is read at call time
%   and is never placed in a schema, tool argument or log.
forgejo_configure(BaseURL, TokenEnv) :-
    validate_base_url(BaseURL),
    validate_token_env(TokenEnv),
    retractall(forgejo_base_url(_)),
    retractall(forgejo_token_env(_)),
    assertz(forgejo_base_url(BaseURL)),
    assertz(forgejo_token_env(TokenEnv)).

%!  forgejo_configure_clear is det.
forgejo_configure_clear :-
    retractall(forgejo_base_url(_)),
    retractall(forgejo_token_env(_)).

validate_base_url(BaseURL) :-
    ( text_string(BaseURL, String),
      ( sub_string(String, 0, 8, _, "https://")
      ; sub_string(String, 0, 7, _, "http://")
      )
    -> true
    ; throw(error(forgejo_config_error(invalid_base_url(BaseURL)), _))
    ).

validate_token_env(TokenEnv) :-
    ( atom(TokenEnv),
      TokenEnv \== '',
      \+ sub_atom(TokenEnv, _, _, _, ' ')
    -> true
    ; throw(error(forgejo_config_error(invalid_token_env(TokenEnv)), _))
    ).

resolve_config(BaseURL, TokenEnv) :-
    ( once(forgejo_base_url(BaseURL)),
      once(forgejo_token_env(TokenEnv))
    -> true
    ; throw(error(forgejo_config_error(unconfigured), _))
    ).

forgejo_auth(BaseURL, Token) :-
    resolve_config(BaseURL, TokenEnv),
    forgejo_token_value(TokenEnv, Token).

forgejo_token_value(TokenEnv, Token) :-
    ( getenv(TokenEnv, Found)
    -> Found = Token
    ; throw(error(forgejo_token_error(missing_env(TokenEnv)), _))
    ),
    ( string(Token), Token \== ""
    -> true
    ; throw(error(forgejo_token_error(empty_env(TokenEnv)), _))
    ).

/* ------------------------------------------------------------------ */
/* Pack loading                                                        */
/* ------------------------------------------------------------------ */

load_forgejo_pack(Registry, Outcome) :-
    forgejo_tool_specs(Specs),
    register_forgejo_tools(Registry, Specs, [], Outcome).

register_forgejo_tools(_,
                       [],
                       Acc,
                       ok(tool_pack{pack:forgejo_core,
                                    registered:Registered})) :-
    !,
    reverse(Acc, Registered).
register_forgejo_tools(Registry, [Spec|Specs], Acc, Outcome) :-
    Spec = forgejo_tool_spec{name:Name,
                             schema:Schema,
                             handler:Handler},
    rlm_tool:tool_register(Registry, Schema, Handler, RegisterOutcome),
    register_forgejo_after(RegisterOutcome, Registry, Specs,
                           [Name|Acc], Outcome).

register_forgejo_after(error(Error), _, _, _, error(Error)) :- !.
register_forgejo_after(ok(_), Registry, Specs, Acc, Outcome) :-
    register_forgejo_tools(Registry, Specs, Acc, Outcome).

forgejo_tool_specs(Specs) :-
    findall(forgejo_tool_spec{name:Name, schema:Schema, handler:Handler},
            forgejo_tool(Name, Schema, Handler),
            Specs).

forgejo_tool(forgejo_repo_list, Schema,
             psl_forgejo_tools:forgejo_repo_list_handler) :-
    forgejo_repo_list_schema(Schema).
forgejo_tool(forgejo_repo_get, Schema,
             psl_forgejo_tools:forgejo_repo_get_handler) :-
    forgejo_repo_get_schema(Schema).
forgejo_tool(forgejo_issue_list, Schema,
             psl_forgejo_tools:forgejo_issue_list_handler) :-
    forgejo_issue_list_schema(Schema).
forgejo_tool(forgejo_issue_get, Schema,
             psl_forgejo_tools:forgejo_issue_get_handler) :-
    forgejo_issue_get_schema(Schema).
forgejo_tool(forgejo_issue_create, Schema,
             psl_forgejo_tools:forgejo_issue_create_handler) :-
    forgejo_issue_create_schema(Schema).
forgejo_tool(forgejo_issue_comment, Schema,
             psl_forgejo_tools:forgejo_issue_comment_handler) :-
    forgejo_issue_comment_schema(Schema).
forgejo_tool(forgejo_issue_close, Schema,
             psl_forgejo_tools:forgejo_issue_close_handler) :-
    forgejo_issue_close_schema(Schema).
forgejo_tool(forgejo_pr_list, Schema,
             psl_forgejo_tools:forgejo_pr_list_handler) :-
    forgejo_pr_list_schema(Schema).
forgejo_tool(forgejo_pr_get, Schema,
             psl_forgejo_tools:forgejo_pr_get_handler) :-
    forgejo_pr_get_schema(Schema).
forgejo_tool(forgejo_pr_create, Schema,
             psl_forgejo_tools:forgejo_pr_create_handler) :-
    forgejo_pr_create_schema(Schema).
forgejo_tool(forgejo_pr_merge, Schema,
             psl_forgejo_tools:forgejo_pr_merge_handler) :-
    forgejo_pr_merge_schema(Schema).
forgejo_tool(forgejo_branch_list, Schema,
             psl_forgejo_tools:forgejo_branch_list_handler) :-
    forgejo_branch_list_schema(Schema).
forgejo_tool(forgejo_commit_list, Schema,
             psl_forgejo_tools:forgejo_commit_list_handler) :-
    forgejo_commit_list_schema(Schema).
forgejo_tool(forgejo_release_list, Schema,
             psl_forgejo_tools:forgejo_release_list_handler) :-
    forgejo_release_list_schema(Schema).
forgejo_tool(forgejo_file_read, Schema,
             psl_forgejo_tools:forgejo_file_read_handler) :-
    forgejo_file_read_schema(Schema).

/* ------------------------------------------------------------------ */
/* Schemas                                                             */
/* ------------------------------------------------------------------ */

forgejo_repo_list_schema(
    tool_schema{
        name:forgejo_repo_list,
        description:"List Forgejo repositories for the authenticated user, or for an owner when owner is given",
        capability:tool(forgejo_repo_list),
        effect:read,
        arguments:_{type:object,
                    required:[],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 page:_{type:integer, minimum:1},
                                 limit:_{type:integer, minimum:1, maximum:100}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_repo_get_schema(
    tool_schema{
        name:forgejo_repo_get,
        description:"Get one Forgejo repository by owner and name",
        capability:tool(forgejo_repo_get),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_issue_list_schema(
    tool_schema{
        name:forgejo_issue_list,
        description:"List issues of a Forgejo repository",
        capability:tool(forgejo_issue_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 state:_{type:string},
                                 page:_{type:integer, minimum:1},
                                 limit:_{type:integer, minimum:1, maximum:100}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_issue_get_schema(
    tool_schema{
        name:forgejo_issue_get,
        description:"Get one issue of a Forgejo repository by index",
        capability:tool(forgejo_issue_get),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo, index],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 index:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_issue_create_schema(
    tool_schema{
        name:forgejo_issue_create,
        description:"Create an issue in a Forgejo repository",
        capability:tool(forgejo_issue_create),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, title],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 title:_{type:string},
                                 body:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:15.0, max_output_bytes:8192}
    }).

forgejo_issue_comment_schema(
    tool_schema{
        name:forgejo_issue_comment,
        description:"Comment on an issue of a Forgejo repository",
        capability:tool(forgejo_issue_comment),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, index, body],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 index:_{type:integer, minimum:1},
                                 body:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:15.0, max_output_bytes:8192}
    }).

forgejo_issue_close_schema(
    tool_schema{
        name:forgejo_issue_close,
        description:"Close an issue of a Forgejo repository",
        capability:tool(forgejo_issue_close),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, index],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 index:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:15.0, max_output_bytes:8192}
    }).

forgejo_pr_list_schema(
    tool_schema{
        name:forgejo_pr_list,
        description:"List pull requests of a Forgejo repository",
        capability:tool(forgejo_pr_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 state:_{type:string},
                                 page:_{type:integer, minimum:1},
                                 limit:_{type:integer, minimum:1, maximum:100}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_pr_get_schema(
    tool_schema{
        name:forgejo_pr_get,
        description:"Get one pull request of a Forgejo repository by index",
        capability:tool(forgejo_pr_get),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo, index],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 index:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_pr_create_schema(
    tool_schema{
        name:forgejo_pr_create,
        description:"Create a pull request in a Forgejo repository",
        capability:tool(forgejo_pr_create),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, head, base, title],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 head:_{type:string},
                                 base:_{type:string},
                                 title:_{type:string},
                                 body:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:15.0, max_output_bytes:8192}
    }).

forgejo_pr_merge_schema(
    tool_schema{
        name:forgejo_pr_merge,
        description:"Merge a pull request of a Forgejo repository by index",
        capability:tool(forgejo_pr_merge),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, index],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 index:_{type:integer, minimum:1},
                                 merge_message:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:20.0, max_output_bytes:8192}
    }).

forgejo_branch_list_schema(
    tool_schema{
        name:forgejo_branch_list,
        description:"List branches of a Forgejo repository",
        capability:tool(forgejo_branch_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 page:_{type:integer, minimum:1},
                                 limit:_{type:integer, minimum:1, maximum:100}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_commit_list_schema(
    tool_schema{
        name:forgejo_commit_list,
        description:"List commits of a Forgejo repository",
        capability:tool(forgejo_commit_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 sha:_{type:string},
                                 page:_{type:integer, minimum:1},
                                 limit:_{type:integer, minimum:1, maximum:100}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_release_list_schema(
    tool_schema{
        name:forgejo_release_list,
        description:"List releases of a Forgejo repository",
        capability:tool(forgejo_release_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 page:_{type:integer, minimum:1},
                                 limit:_{type:integer, minimum:1, maximum:100}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

forgejo_file_read_schema(
    tool_schema{
        name:forgejo_file_read,
        description:"Read one text file from a Forgejo repository via the API, optionally pinned to a ref",
        capability:tool(forgejo_file_read),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo, filepath],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 filepath:_{type:string},
                                 ref:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:1048576}
    }).

/* ------------------------------------------------------------------ */
/* Handlers                                                            */
/* ------------------------------------------------------------------ */

forgejo_repo_list_handler(Args, Result) :-
    opt_string(Args, owner, "", Owner0),
    opt_int(Args, page, 1, Page),
    opt_int(Args, limit, 50, Limit),
    validate_page(Page, Limit),
    ( Owner0 == ""
    -> Path0 = '/api/v1/user/repos'
    ; forgejo_encode(Owner0, Owner),
      format(atom(Path0), '/api/v1/users/~w/repos', [Owner])
    ),
    forgejo_query(Path0, [page-Page, limit-Limit], Path),
    forgejo_request(get, Path, none, Result).

forgejo_repo_get_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    forgejo_repo_prefix(Owner0, Repo0, Path),
    forgejo_request(get, Path, none, Result).

forgejo_issue_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_string(Args, state, "", State),
    opt_int(Args, page, 1, Page),
    opt_int(Args, limit, 50, Limit),
    validate_page(Page, Limit),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/issues', [Prefix]),
    ( State == ""
    -> Pairs = [page-Page, limit-Limit]
    ; Pairs = [state-State, page-Page, limit-Limit]
    ),
    forgejo_query(Path0, Pairs, Path),
    forgejo_request(get, Path, none, Result).

forgejo_issue_get_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, index, Index),
    validate_index(Index),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues/~w', [Prefix, Index]),
    forgejo_request(get, Path, none, Result).

forgejo_issue_create_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_string(Args, title, Title),
    opt_string(Args, body, "", Body),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues', [Prefix]),
    forgejo_request(post, Path, _{title:Title, body:Body}, Result).

forgejo_issue_comment_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, index, Index),
    validate_index(Index),
    req_string(Args, body, Body),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues/~w/comments', [Prefix, Index]),
    forgejo_request(post, Path, _{body:Body}, Result).

forgejo_issue_close_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, index, Index),
    validate_index(Index),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues/~w', [Prefix, Index]),
    forgejo_request(patch, Path, _{state:"closed"}, Result).

forgejo_pr_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_string(Args, state, "", State),
    opt_int(Args, page, 1, Page),
    opt_int(Args, limit, 50, Limit),
    validate_page(Page, Limit),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/pulls', [Prefix]),
    ( State == ""
    -> Pairs = [page-Page, limit-Limit]
    ; Pairs = [state-State, page-Page, limit-Limit]
    ),
    forgejo_query(Path0, Pairs, Path),
    forgejo_request(get, Path, none, Result).

forgejo_pr_get_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, index, Index),
    validate_index(Index),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/pulls/~w', [Prefix, Index]),
    forgejo_request(get, Path, none, Result).

forgejo_pr_create_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_string(Args, head, Head),
    req_string(Args, base, Base),
    req_string(Args, title, Title),
    opt_string(Args, body, "", Body),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/pulls', [Prefix]),
    forgejo_request(post, Path,
                    _{head:Head, base:Base, title:Title, body:Body},
                    Result).

forgejo_pr_merge_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, index, Index),
    validate_index(Index),
    opt_string(Args, merge_message, "", Message),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/pulls/~w/merge', [Prefix, Index]),
    ( Message == ""
    -> Body = _{}
    ; Body = _{'MergeMessage':Message}
    ),
    forgejo_request(post, Path, Body, Result).

forgejo_branch_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_int(Args, page, 1, Page),
    opt_int(Args, limit, 50, Limit),
    validate_page(Page, Limit),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/branches', [Prefix]),
    forgejo_query(Path0, [page-Page, limit-Limit], Path),
    forgejo_request(get, Path, none, Result).

forgejo_commit_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_string(Args, sha, "", Sha),
    opt_int(Args, page, 1, Page),
    opt_int(Args, limit, 50, Limit),
    validate_page(Page, Limit),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/commits', [Prefix]),
    ( Sha == ""
    -> Pairs = [page-Page, limit-Limit]
    ; Pairs = [sha-Sha, page-Page, limit-Limit]
    ),
    forgejo_query(Path0, Pairs, Path),
    forgejo_request(get, Path, none, Result).

forgejo_release_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_int(Args, page, 1, Page),
    opt_int(Args, limit, 50, Limit),
    validate_page(Page, Limit),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/releases', [Prefix]),
    forgejo_query(Path0, [page-Page, limit-Limit], Path),
    forgejo_request(get, Path, none, Result).

forgejo_file_read_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_string(Args, filepath, Filepath0),
    opt_string(Args, ref, "", Ref),
    forgejo_repo_prefix(Owner0, Repo0, Prefix),
    forgejo_encode_path(Filepath0, Filepath),
    format(atom(Path0), '~w/raw/~w', [Prefix, Filepath]),
    ( Ref == ""
    -> Path = Path0
    ; forgejo_query(Path0, [ref-Ref], Path)
    ),
    forgejo_request_text(Path, Content),
    string_length(Content, Bytes),
    Result = file_content{filepath:Filepath0,
                          ref:Ref,
                          content:Content,
                          bytes:Bytes}.

/* ------------------------------------------------------------------ */
/* HTTP transport                                                      */
/* ------------------------------------------------------------------ */

forgejo_request(Method, Path, Body, Result) :-
    forgejo_auth(BaseURL, Token),
    forgejo_url(BaseURL, Path, URL),
    forgejo_options(Method, Body, Token, Status, Options),
    catch(setup_call_cleanup(http_open(URL, In, Options),
                             forgejo_read_result(Status, In, Result),
                             close(In)),
          Exception,
          forgejo_transport_throw(Exception)).

forgejo_request_text(Path, Content) :-
    forgejo_auth(BaseURL, Token),
    forgejo_url(BaseURL, Path, URL),
    forgejo_options(get, none, Token, Status, Options0),
    append(Options0, [request_header('Accept'='text/plain')], Options),
    catch(setup_call_cleanup(http_open(URL, In, Options),
                             forgejo_read_text(Status, In, Content),
                             close(In)),
          Exception,
          forgejo_transport_throw(Exception)).

forgejo_transport_throw(Exception) :-
    throw(error(forgejo_transport_error(Exception), _)).

forgejo_options(Method, Body, Token, Status, Options) :-
    format(atom(Auth), 'token ~w', [Token]),
    ( Body == none
    -> BodyOptions = []
    ; BodyOptions = [post(json(Body))]
    ),
    ( Method == get
    -> MethodOptions = []
    ; MethodOptions = [method(Method)]
    ),
    append([status_code(Status),
            timeout(15),
            request_header('Accept'='application/json'),
            request_header('Authorization'=Auth)],
           MethodOptions,
           Options0),
    append(Options0, BodyOptions, Options).

forgejo_read_result(Status, In, Result) :-
    ( integer(Status), Status >= 200, Status < 300
    -> ( catch(json_read(In, Parsed), _, fail)
       -> Result = Parsed
       ; Result = _{}
       )
    ; read_string(In, _, Body),
      throw(error(forgejo_http_error(Status, Body), _))
    ).

forgejo_read_text(Status, In, Content) :-
    ( integer(Status), Status >= 200, Status < 300
    -> read_string(In, _, Content)
    ; read_string(In, _, Body),
      throw(error(forgejo_http_error(Status, Body), _))
    ).

forgejo_url(BaseURL, Path, URL) :-
    strip_one_trailing_slash(BaseURL, Base),
    format(atom(URL), '~w~w', [Base, Path]).

strip_one_trailing_slash(BaseURL, Base) :-
    text_string(BaseURL, String),
    ( sub_string(String, _, 1, 0, "/")
    -> sub_string(String, 0, _, 1, Base0),
       atom_string(Base, Base0)
    ; atom_string(Base, String)
    ).

/* ------------------------------------------------------------------ */
/* Path/query construction and argument coercion                       */
/* ------------------------------------------------------------------ */

forgejo_repo_prefix(Owner0, Repo0, Path) :-
    forgejo_encode(Owner0, Owner),
    forgejo_encode(Repo0, Repo),
    format(atom(Path), '/api/v1/repos/~w/~w', [Owner, Repo]).

forgejo_query(Path0, Pairs, Path) :-
    maplist(forgejo_encode_pair, Pairs, Encoded),
    atomic_list_concat(Encoded, '&', Query),
    format(atom(Path), '~w?~w', [Path0, Query]).

forgejo_encode_pair(Key-Value, Encoded) :-
    format(atom(ValueAtom), '~w', [Value]),
    forgejo_encode(ValueAtom, EncodedValue),
    format(atom(Encoded), '~w=~w', [Key, EncodedValue]).

forgejo_encode_path(Path0, Encoded) :-
    text_string(Path0, String),
    split_string(String, "/", "", Segments),
    maplist(forgejo_encode, Segments, Parts),
    atomic_list_concat(Parts, '/', Encoded).

%!  Percent-encode one path segment (RFC 3986 unreserved set).
forgejo_encode(Value, Encoded) :-
    format(atom(ValueAtom), '~w', [Value]),
    atom_string(ValueAtom, String),
    string_codes(String, Codes),
    maplist(forgejo_encode_code, Codes, Parts),
    atomic_list_concat(Parts, Encoded).

forgejo_encode_code(Code, Part) :-
    ( forgejo_safe_byte(Code)
    -> char_code(Char, Code),
       atom_string(Char, Part)
    ; format(string(Part), '%%~2R', [Code])
    ).

forgejo_safe_byte(Code) :- Code >= 48, Code =< 57, !.
forgejo_safe_byte(Code) :- Code >= 65, Code =< 90, !.
forgejo_safe_byte(Code) :- Code >= 97, Code =< 122, !.
forgejo_safe_byte(45). % -
forgejo_safe_byte(46). % .
forgejo_safe_byte(95). % _
forgejo_safe_byte(126). % ~

text_string(Value, String) :-
    ( string(Value)
    -> String = Value
    ; atom(Value)
    -> atom_string(Value, String)
    ; throw(error(forgejo_argument_error(invalid_text(Value)), _))
    ).

req_string(Args, Key, Value) :-
    ( get_dict(Key, Args, Found)
    -> text_string(Found, Value)
    ; throw(error(forgejo_argument_error(missing(Key)), _))
    ).

opt_string(Args, Key, Default, Value) :-
    ( get_dict(Key, Args, Found)
    -> text_string(Found, Value)
    ; Value = Default
    ).

req_int(Args, Key, Value) :-
    ( get_dict(Key, Args, Found)
    -> require_int(Found, Value)
    ; throw(error(forgejo_argument_error(missing(Key)), _))
    ).

opt_int(Args, Key, Default, Value) :-
    ( get_dict(Key, Args, Found)
    -> require_int(Found, Value)
    ; Value = Default
    ).

require_int(Value, Int) :-
    ( integer(Value)
    -> Int = Value
    ; throw(error(forgejo_argument_error(invalid_integer(Value)), _))
    ).

validate_page(Page, Limit) :-
    ( integer(Page), Page >= 1,
      integer(Limit), Limit >= 1, Limit =< 100
    -> true
    ; throw(error(forgejo_argument_error(invalid_page_limit(Page, Limit)), _))
    ).

validate_index(Index) :-
    ( integer(Index), Index >= 1
    -> true
    ; throw(error(forgejo_argument_error(invalid_index(Index)), _))
    ).
