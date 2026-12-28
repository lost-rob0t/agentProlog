:- module(psl_github_tools,
          [ load_github_pack/2,
            github_configure/2,
            github_configure_clear/0
          ]).

/** <module> GitHub API tool pack

One deterministic loading unit for GitHub API tools, following the
`rlm_tool_loader` pack/manifest contract. Responsibilities are split:

- availability     -- this module's `tool_pack`/`tool_pack_manifest`,
- permission       -- per-tool `capability:tool(Name)`,
- authority sizing -- reads use effect `read`; writes (issue create,
  comment and close, pull-request create and merge) use effect
  `network_write`, which never takes the read path and requires host
  authority.

Tools implemented ONCE here: repo get, issue list/get/create/comment/
close, PR list/get/create/merge, commit list, release list, file read
via API.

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

rlm_tool_loader:tool_pack(github_core,
                         psl_github_tools:load_github_pack).

rlm_tool_loader:tool_pack_manifest(
    github_core,
    tool_pack_manifest{
        library:psl_github_tools,
        category:github,
        tools:[tool_export{name:github_repo_get,
                           capability:tool(github_repo_get),
                           effect:read},
               tool_export{name:github_issue_list,
                           capability:tool(github_issue_list),
                           effect:read},
               tool_export{name:github_issue_get,
                           capability:tool(github_issue_get),
                           effect:read},
               tool_export{name:github_issue_create,
                           capability:tool(github_issue_create),
                           effect:network_write},
               tool_export{name:github_issue_comment,
                           capability:tool(github_issue_comment),
                           effect:network_write},
               tool_export{name:github_issue_close,
                           capability:tool(github_issue_close),
                           effect:network_write},
               tool_export{name:github_pr_list,
                           capability:tool(github_pr_list),
                           effect:read},
               tool_export{name:github_pr_get,
                           capability:tool(github_pr_get),
                           effect:read},
               tool_export{name:github_pr_create,
                           capability:tool(github_pr_create),
                           effect:network_write},
               tool_export{name:github_pr_merge,
                           capability:tool(github_pr_merge),
                           effect:network_write},
               tool_export{name:github_commit_list,
                           capability:tool(github_commit_list),
                           effect:read},
               tool_export{name:github_release_list,
                           capability:tool(github_release_list),
                           effect:read},
               tool_export{name:github_file_read,
                           capability:tool(github_file_read),
                           effect:read}]
    }).

/* ------------------------------------------------------------------ */
/* Trusted host configuration                                          */
/* ------------------------------------------------------------------ */

:- dynamic github_base_url/1.
:- dynamic github_token_env/1.

%!  github_configure(+BaseURL, +TokenEnv) is det.
%
%   Set the GitHub API base URL (for example `https://api.github.com`)
%   and the name of the environment variable holding the API token.
%   Only the variable name is stored; the token value is read at call
%   time and is never placed in a schema, tool argument or log.
github_configure(BaseURL, TokenEnv) :-
    validate_base_url(BaseURL),
    validate_token_env(TokenEnv),
    retractall(github_base_url(_)),
    retractall(github_token_env(_)),
    assertz(github_base_url(BaseURL)),
    assertz(github_token_env(TokenEnv)).

%!  github_configure_clear is det.
github_configure_clear :-
    retractall(github_base_url(_)),
    retractall(github_token_env(_)).

validate_base_url(BaseURL) :-
    ( text_string(BaseURL, String),
      ( sub_string(String, 0, 8, _, "https://")
      ; sub_string(String, 0, 7, _, "http://")
      )
    -> true
    ; throw(error(github_config_error(invalid_base_url(BaseURL)), _))
    ).

validate_token_env(TokenEnv) :-
    ( atom(TokenEnv),
      TokenEnv \== '',
      \+ sub_atom(TokenEnv, _, _, _, ' ')
    -> true
    ; throw(error(github_config_error(invalid_token_env(TokenEnv)), _))
    ).

resolve_config(BaseURL, TokenEnv) :-
    ( once(github_base_url(BaseURL)),
      once(github_token_env(TokenEnv))
    -> true
    ; throw(error(github_config_error(unconfigured), _))
    ).

github_auth(BaseURL, Token) :-
    resolve_config(BaseURL, TokenEnv),
    github_token_value(TokenEnv, Token).

github_token_value(TokenEnv, Token) :-
    ( getenv(TokenEnv, Found)
    -> Found = Token
    ; throw(error(github_token_error(missing_env(TokenEnv)), _))
    ),
    ( string(Token), Token \== ""
    -> true
    ; throw(error(github_token_error(empty_env(TokenEnv)), _))
    ).

/* ------------------------------------------------------------------ */
/* Pack loading                                                        */
/* ------------------------------------------------------------------ */

load_github_pack(Registry, Outcome) :-
    github_tool_specs(Specs),
    register_github_tools(Registry, Specs, [], Outcome).

register_github_tools(_,
                       [],
                       Acc,
                       ok(tool_pack{pack:github_core,
                                    registered:Registered})) :-
    !,
    reverse(Acc, Registered).
register_github_tools(Registry, [Spec|Specs], Acc, Outcome) :-
    Spec = github_tool_spec{name:Name,
                            schema:Schema,
                            handler:Handler},
    rlm_tool:tool_register(Registry, Schema, Handler, RegisterOutcome),
    register_github_after(RegisterOutcome, Registry, Specs,
                          [Name|Acc], Outcome).

register_github_after(error(Error), _, _, _, error(Error)) :- !.
register_github_after(ok(_), Registry, Specs, Acc, Outcome) :-
    register_github_tools(Registry, Specs, Acc, Outcome).

github_tool_specs(Specs) :-
    findall(github_tool_spec{name:Name, schema:Schema, handler:Handler},
            github_tool(Name, Schema, Handler),
            Specs).

github_tool(github_repo_get, Schema,
            psl_github_tools:github_repo_get_handler) :-
    github_repo_get_schema(Schema).
github_tool(github_issue_list, Schema,
            psl_github_tools:github_issue_list_handler) :-
    github_issue_list_schema(Schema).
github_tool(github_issue_get, Schema,
            psl_github_tools:github_issue_get_handler) :-
    github_issue_get_schema(Schema).
github_tool(github_issue_create, Schema,
            psl_github_tools:github_issue_create_handler) :-
    github_issue_create_schema(Schema).
github_tool(github_issue_comment, Schema,
            psl_github_tools:github_issue_comment_handler) :-
    github_issue_comment_schema(Schema).
github_tool(github_issue_close, Schema,
            psl_github_tools:github_issue_close_handler) :-
    github_issue_close_schema(Schema).
github_tool(github_pr_list, Schema,
            psl_github_tools:github_pr_list_handler) :-
    github_pr_list_schema(Schema).
github_tool(github_pr_get, Schema,
            psl_github_tools:github_pr_get_handler) :-
    github_pr_get_schema(Schema).
github_tool(github_pr_create, Schema,
            psl_github_tools:github_pr_create_handler) :-
    github_pr_create_schema(Schema).
github_tool(github_pr_merge, Schema,
            psl_github_tools:github_pr_merge_handler) :-
    github_pr_merge_schema(Schema).
github_tool(github_commit_list, Schema,
            psl_github_tools:github_commit_list_handler) :-
    github_commit_list_schema(Schema).
github_tool(github_release_list, Schema,
            psl_github_tools:github_release_list_handler) :-
    github_release_list_schema(Schema).
github_tool(github_file_read, Schema,
            psl_github_tools:github_file_read_handler) :-
    github_file_read_schema(Schema).

/* ------------------------------------------------------------------ */
/* Schemas                                                             */
/* ------------------------------------------------------------------ */

github_repo_get_schema(
    tool_schema{
        name:github_repo_get,
        description:"Get one GitHub repository by owner and name",
        capability:tool(github_repo_get),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

github_issue_list_schema(
    tool_schema{
        name:github_issue_list,
        description:"List issues of a GitHub repository",
        capability:tool(github_issue_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 state:_{type:string},
                                 labels:_{type:string},
                                 per_page:_{type:integer, minimum:1, maximum:100},
                                 page:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

github_issue_get_schema(
    tool_schema{
        name:github_issue_get,
        description:"Get one issue of a GitHub repository by number",
        capability:tool(github_issue_get),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo, number],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 number:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

github_issue_create_schema(
    tool_schema{
        name:github_issue_create,
        description:"Create an issue in a GitHub repository",
        capability:tool(github_issue_create),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, title],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 title:_{type:string},
                                 body:_{type:string},
                                 labels:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:15.0, max_output_bytes:8192}
    }).

github_issue_comment_schema(
    tool_schema{
        name:github_issue_comment,
        description:"Comment on an issue of a GitHub repository",
        capability:tool(github_issue_comment),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, number, body],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 number:_{type:integer, minimum:1},
                                 body:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:15.0, max_output_bytes:8192}
    }).

github_issue_close_schema(
    tool_schema{
        name:github_issue_close,
        description:"Close an issue of a GitHub repository",
        capability:tool(github_issue_close),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, number],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 number:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:15.0, max_output_bytes:8192}
    }).

github_pr_list_schema(
    tool_schema{
        name:github_pr_list,
        description:"List pull requests of a GitHub repository",
        capability:tool(github_pr_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 state:_{type:string},
                                 per_page:_{type:integer, minimum:1, maximum:100},
                                 page:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

github_pr_get_schema(
    tool_schema{
        name:github_pr_get,
        description:"Get one pull request of a GitHub repository by number",
        capability:tool(github_pr_get),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo, number],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 number:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

github_pr_create_schema(
    tool_schema{
        name:github_pr_create,
        description:"Create a pull request in a GitHub repository",
        capability:tool(github_pr_create),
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

github_pr_merge_schema(
    tool_schema{
        name:github_pr_merge,
        description:"Merge a pull request of a GitHub repository by number",
        capability:tool(github_pr_merge),
        effect:network_write,
        arguments:_{type:object,
                    required:[owner, repo, number],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 number:_{type:integer, minimum:1},
                                 merge_method:_{type:string},
                                 commit_title:_{type:string},
                                 commit_message:_{type:string}}},
        result:_{type:any},
        limits:_{time_limit:20.0, max_output_bytes:8192}
    }).

github_commit_list_schema(
    tool_schema{
        name:github_commit_list,
        description:"List commits of a GitHub repository",
        capability:tool(github_commit_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 sha:_{type:string},
                                 path:_{type:string},
                                 per_page:_{type:integer, minimum:1, maximum:100},
                                 page:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

github_release_list_schema(
    tool_schema{
        name:github_release_list,
        description:"List releases of a GitHub repository",
        capability:tool(github_release_list),
        effect:read,
        arguments:_{type:object,
                    required:[owner, repo],
                    additional_properties:false,
                    properties:_{owner:_{type:string},
                                 repo:_{type:string},
                                 per_page:_{type:integer, minimum:1, maximum:100},
                                 page:_{type:integer, minimum:1}}},
        result:_{type:any},
        limits:_{time_limit:10.0, max_output_bytes:65536}
    }).

github_file_read_schema(
    tool_schema{
        name:github_file_read,
        description:"Read one text file from a GitHub repository via the contents API, optionally pinned to a ref",
        capability:tool(github_file_read),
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

github_repo_get_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    github_repo_prefix(Owner0, Repo0, Path),
    github_request(get, Path, none, Result).

github_issue_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_string(Args, state, "", State),
    opt_string(Args, labels, "", Labels),
    opt_int(Args, per_page, 30, PerPage),
    opt_int(Args, page, 1, Page),
    validate_page(Page, PerPage),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/issues', [Prefix]),
    ( State == ""
    -> Pairs0 = [per_page-PerPage, page-Page]
    ; Pairs0 = [state-State, per_page-PerPage, page-Page]
    ),
    ( Labels == ""
    -> Pairs = Pairs0
    ; append(Pairs0, [labels-Labels], Pairs)
    ),
    github_query(Path0, Pairs, Path),
    github_request(get, Path, none, Result).

github_issue_get_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, number, Number),
    validate_number(Number),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues/~w', [Prefix, Number]),
    github_request(get, Path, none, Result).

github_issue_create_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_string(Args, title, Title),
    opt_string(Args, body, "", Body),
    opt_string(Args, labels, "", Labels),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues', [Prefix]),
    ( Labels == ""
    -> Body0 = _{title:Title, body:Body}
    ; split_string(Labels, ",", " ", LabelList0),
      remove_duplicates(LabelList0, LabelList),
      Body0 = _{title:Title, body:Body, labels:LabelList}
    ),
    github_request(post, Path, Body0, Result).

github_issue_comment_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, number, Number),
    validate_number(Number),
    req_string(Args, body, Body),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues/~w/comments', [Prefix, Number]),
    github_request(post, Path, _{body:Body}, Result).

github_issue_close_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, number, Number),
    validate_number(Number),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/issues/~w', [Prefix, Number]),
    github_request(patch, Path, _{state:"closed"}, Result).

github_pr_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_string(Args, state, "", State),
    opt_int(Args, per_page, 30, PerPage),
    opt_int(Args, page, 1, Page),
    validate_page(Page, PerPage),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/pulls', [Prefix]),
    ( State == ""
    -> Pairs = [per_page-PerPage, page-Page]
    ; Pairs = [state-State, per_page-PerPage, page-Page]
    ),
    github_query(Path0, Pairs, Path),
    github_request(get, Path, none, Result).

github_pr_get_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, number, Number),
    validate_number(Number),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/pulls/~w', [Prefix, Number]),
    github_request(get, Path, none, Result).

github_pr_create_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_string(Args, head, Head),
    req_string(Args, base, Base),
    req_string(Args, title, Title),
    opt_string(Args, body, "", Body),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/pulls', [Prefix]),
    github_request(post, Path,
                   _{head:Head, base:Base, title:Title, body:Body},
                   Result).

github_pr_merge_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_int(Args, number, Number),
    validate_number(Number),
    opt_string(Args, merge_method, "", MergeMethod),
    opt_string(Args, commit_title, "", CommitTitle),
    opt_string(Args, commit_message, "", CommitMessage),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path), '~w/pulls/~w/merge', [Prefix, Number]),
    Body0 = _{},
    add_string_field(merge_method, MergeMethod, Body0, Body2),
    add_string_field(commit_title, CommitTitle, Body2, Body4),
    add_string_field(commit_message, CommitMessage, Body4, Body),
    github_request(put, Path, Body, Result).

github_commit_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_string(Args, sha, "", Sha),
    opt_string(Args, path, "", PathFilter),
    opt_int(Args, per_page, 30, PerPage),
    opt_int(Args, page, 1, Page),
    validate_page(Page, PerPage),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/commits', [Prefix]),
    Pairs0 = [per_page-PerPage, page-Page],
    ( Sha == "" -> Pairs1 = Pairs0 ; Pairs1 = [sha-Sha|Pairs0] ),
    ( PathFilter == "" -> Pairs = Pairs1 ; Pairs = [path-PathFilter|Pairs1] ),
    github_query(Path0, Pairs, Path),
    github_request(get, Path, none, Result).

github_release_list_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    opt_int(Args, per_page, 30, PerPage),
    opt_int(Args, page, 1, Page),
    validate_page(Page, PerPage),
    github_repo_prefix(Owner0, Repo0, Prefix),
    format(atom(Path0), '~w/releases', [Prefix]),
    github_query(Path0, [per_page-PerPage, page-Page], Path),
    github_request(get, Path, none, Result).

github_file_read_handler(Args, Result) :-
    req_string(Args, owner, Owner0),
    req_string(Args, repo, Repo0),
    req_string(Args, filepath, Filepath0),
    opt_string(Args, ref, "", Ref),
    github_repo_prefix(Owner0, Repo0, Prefix),
    github_encode_path(Filepath0, Filepath),
    format(atom(Path0), '~w/contents/~w', [Prefix, Filepath]),
    ( Ref == ""
    -> Path = Path0
    ; github_query(Path0, [ref-Ref], Path)
    ),
    github_request(get, Path, none, Raw),
    github_decode_contents(Raw, Content),
    string_length(Content, Bytes),
    Result = file_content{filepath:Filepath0,
                          ref:Ref,
                          content:Content,
                          bytes:Bytes}.

%!  Decode a contents API response into text. Handles both the
%!  JSON `content` (base64, possibly line-wrapped) and a plain
%!  raw fallback body.
github_decode_contents(Raw, Content) :-
    ( is_dict(Raw)
    -> github_decode_json_contents(Raw, Content)
    ; Content = Raw
    ).

github_decode_json_contents(Raw, Content) :-
    ( get_dict(encoding, Raw, Encoding), Encoding == "base64"
    -> ( get_dict(content, Raw, Encoded0)
       -> text_string(Encoded0, EncodedString),
          split_string(EncodedString, "\n", " \t\r", Lines),
          atomic_list_concat(Lines, Encoded),
          catch(( atom_string(Encoded, Atom),
                  base64(Atom, Bytes),
                  atom_string(ContentAtom, Bytes),
                  atom_string(ContentAtom, Content)
                ),
                Exception,
                github_decode_fail(Exception))
       ; throw(error(github_file_error(missing_content), _))
       )
    ; ( get_dict(content, Raw, Content0)
      -> text_string(Content0, Content)
      ; throw(error(github_file_error(missing_content), _))
      )
    ).

github_decode_fail(Exception) :-
    throw(error(github_file_error(base64_decode_failed(Exception)), _)).

/* ------------------------------------------------------------------ */
/* HTTP transport                                                      */
/* ------------------------------------------------------------------ */

github_request(Method, Path, Body, Result) :-
    github_auth(BaseURL, Token),
    github_url(BaseURL, Path, URL),
    github_options(Method, Body, Token, Status, Options),
    catch(setup_call_cleanup(http_open(URL, In, Options),
                             github_read_result(Status, In, Result),
                             close(In)),
          Exception,
          github_transport_throw(Exception)).

github_options(Method, Body, Token, Status, Options) :-
    format(atom(Auth), 'Bearer ~w', [Token]),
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
            request_header('Accept'='application/vnd.github+json'),
            request_header('Authorization'=Auth),
            request_header('X-GitHub-Api-Version'='2022-11-28')],
           MethodOptions,
           Options0),
    append(Options0, BodyOptions, Options).

github_transport_throw(Exception) :-
    throw(error(github_transport_error(Exception), _)).

github_read_result(Status, In, Result) :-
    ( integer(Status), Status >= 200, Status < 300
    -> ( catch(json_read(In, Parsed), _, fail)
       -> Result = Parsed
       ; Result = _{}
       )
    ; read_string(In, _, Body),
      throw(error(github_http_error(Status, Body), _))
    ).

github_url(BaseURL, Path, URL) :-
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

github_repo_prefix(Owner0, Repo0, Path) :-
    github_encode(Owner0, Owner),
    github_encode(Repo0, Repo),
    format(atom(Path), '/repos/~w/~w', [Owner, Repo]).

github_query(Path0, Pairs, Path) :-
    maplist(github_encode_pair, Pairs, Encoded),
    atomic_list_concat(Encoded, '&', Query),
    format(atom(Path), '~w?~w', [Path0, Query]).

github_encode_pair(Key-Value, Encoded) :-
    format(atom(ValueAtom), '~w', [Value]),
    github_encode(ValueAtom, EncodedValue),
    format(atom(Encoded), '~w=~w', [Key, EncodedValue]).

github_encode_path(Path0, Encoded) :-
    text_string(Path0, String),
    split_string(String, "/", "", Segments),
    maplist(github_encode, Segments, Parts),
    atomic_list_concat(Parts, '/', Encoded).

%!  Percent-encode one path segment (RFC 3986 unreserved set).
github_encode(Value, Encoded) :-
    format(atom(ValueAtom), '~w', [Value]),
    atom_string(ValueAtom, String),
    string_codes(String, Codes),
    maplist(github_encode_code, Codes, Parts),
    atomic_list_concat(Parts, Encoded).

github_encode_code(Code, Part) :-
    ( github_safe_byte(Code)
    -> char_code(Char, Code),
       atom_string(Char, Part)
    ; format(string(Part), '%%~2R', [Code])
    ).

github_safe_byte(Code) :- Code >= 48, Code =< 57, !.
github_safe_byte(Code) :- Code >= 65, Code =< 90, !.
github_safe_byte(Code) :- Code >= 97, Code =< 122, !.
github_safe_byte(45). % -
github_safe_byte(46). % .
github_safe_byte(95). % _
github_safe_byte(126). % ~

text_string(Value, String) :-
    ( string(Value)
    -> String = Value
    ; atom(Value)
    -> atom_string(Value, String)
    ; throw(error(github_argument_error(invalid_text(Value)), _))
    ).

req_string(Args, Key, Value) :-
    ( get_dict(Key, Args, Found)
    -> text_string(Found, Value)
    ; throw(error(github_argument_error(missing(Key)), _))
    ).

opt_string(Args, Key, Default, Value) :-
    ( get_dict(Key, Args, Found)
    -> text_string(Found, Value)
    ; Value = Default
    ).

req_int(Args, Key, Value) :-
    ( get_dict(Key, Args, Found)
    -> require_int(Found, Value)
    ; throw(error(github_argument_error(missing(Key)), _))
    ).

opt_int(Args, Key, Default, Value) :-
    ( get_dict(Key, Args, Found)
    -> require_int(Found, Value)
    ; Value = Default
    ).

require_int(Value, Int) :-
    ( integer(Value)
    -> Int = Value
    ; throw(error(github_argument_error(invalid_integer(Value)), _))
    ).

validate_page(Page, Limit) :-
    ( integer(Page), Page >= 1,
      integer(Limit), Limit >= 1, Limit =< 100
    -> true
    ; throw(error(github_argument_error(invalid_page_limit(Page, Limit)), _))
    ).

validate_number(Number) :-
    ( integer(Number), Number >= 1
    -> true
    ; throw(error(github_argument_error(invalid_number(Number)), _))
    ).

add_string_field(_, "", Dict, Dict) :- !.
add_string_field(Key, Value, Dict0, Dict) :-
    put_dict(Key, Dict0, Value, Dict).
