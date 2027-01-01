:- module(agentprolog_config,
          [ load_configuration/3, default_configuration/1, register_config_tools/2,
            run_config_hook/3, artifact_hook/3,
            config_package_status/2, config_package_source/3 ]).

/** <module> Explicitly trusted Prolog configuration for a generic agent host.

This is a loader, not a sandbox: a consulted plugin can execute arbitrary Prolog.
The host must obtain operator trust before supplying plugin/1 or trusted_project.
Use one sidecar process per project. Model output must never supply these options.

AgentProlog adopts the upstream `rlm_config` trusted configuration package
layer. Each explicitly trusted source becomes one named upstream configuration
package `agentprolog_source_<Module>` with provenance
package(agentprolog_source_<Module>): its package loader registers ordinary
settings through `config_set/3`, trusted hooks through `config_add_hook/4`, and
named agent definitions through `config_define_agent/3`. After every source
layers are merged and the named agent is selected, AgentProlog reconciles the
upstream hook registry with the final effective hook map: same-name hooks
follow downstream "later layer replaces earlier hook" semantics, so each final
hook has exactly one handler (the effective closure) registered through
`config_add_hook/4` and executed through `config_run_hooks/3`. AgentProlog
keeps source trust, precedence, capability and budget ceilings, schema/tool
validation, module isolation, session identity and unload behavior downstream.
*/
:- use_module(library(lists)).
:- use_module(library(apply)).
:- use_module(library(option)).
:- use_module(library(error)).
:- use_module(library(time)).
:- use_module(library(solution_sequences)).
:- use_module(library(prolog_pack)).
:- use_module(library(rlm_tool)).
:- use_module(library(rlm_config)).
:- use_module(library(rlm_closed_data), [closed_data_normalize/2]).
:- use_module('./agentprolog_skills').
:- dynamic known_source/2.
:- dynamic package_layer/2.
:- dynamic package_registered/1.

% AgentProlog registers each admitted source as an explicit upstream
% rlm_config package through the upstream multifile declaration predicate.
:- multifile rlm_config:config_package/2.
rlm_config:config_package(Package, agentprolog_config:package_loader(Package)) :-
    nonvar(Package),
    agentprolog_config:package_registered(Package).

default_configuration(config{
    profile:generic, mode:direct, tools:[], capabilities:[], runtime_options:[],
    budget:_{max_model_calls:8, max_tool_calls:16, max_iterations:16,
              max_total_tokens:32768, max_output_bytes:262144,
              max_recursion_depth:1, max_concurrent_subcalls:2,
              max_context_ops:16, max_native_calls_per_batch:8,
              time_limit:120.0, max_cost_usd:0.25},
    hooks:_{}, sources:[], agents:_{}, default_agent:none, agent:none,
    skill_files:[], selected_skills:[]}).

load_configuration(Project0, Options0, Config) :-
    expand_operator_options(Options0,Options,OperatorSources),
    must_be(list, Options), maplist(valid_option, Options), unique_options(Options),
    absolute_file_name(Project0, Project, [file_type(directory), access(read), file_errors(error)]),
    prepare_packages(Options),
    findall(Path, (member(O,Options), config_source(O,Path)), PluginPaths0),
    maplist(source_path, PluginPaths0, PluginPaths),
    directory_file_path(Project, '.agentprolog/config.pl', ProjectPath),
    ( exists_file(ProjectPath)
    -> (option(trusted_project(Trust), Options, false), Trust == true
       -> source_path(ProjectPath, TrustedProject), append(PluginPaths, [TrustedProject], Sources)
       ; throw(error(agentprolog_config(untrusted_project(ProjectPath)), _)))
    ; Sources = PluginPaths ),
    sort(Sources, Unique), length(Sources, N), length(Unique, M),
    (N =:= M -> true ; throw(error(agentprolog_config(duplicate_source), _))),
    default_configuration(Default),
    option(allowed_capabilities(Allowed), Options, []), validate_caps(Allowed),
    option(budget_ceiling(OperatorBudget),Options,_{}),
    must_be(dict,OperatorBudget),dict_pairs(OperatorBudget,_,BudgetPairs),
    forall(member(K-V,BudgetPairs),(get_dict(K,Default.budget,_),valid_budget_value(K,V))),
    put_dict(OperatorBudget,Default.budget,OperatorCeiling),
    option(budget_limits(Limits0), Options, _{}),
    budget_merge(OperatorCeiling, Limits0, OperatorCeiling, Ceiling),
    put_dict(budget, Default, Ceiling, Base),
    reset_config_packages,
    catch(
      ( foldl(load_layer(Allowed, Ceiling), Sources, Base, Config0),
        findall(Manifest,(member(package(P),Options),package_manifest(P,Manifest)),Manifests),
        append([Sources,Manifests,OperatorSources],AllSources),
        put_dict(_{project:Project, sources:AllSources}, Config0, Config1),
        option(agent(Name),Options,Config1.default_agent),
        select_agent(Name,Allowed,Config1,Selected),
        load_skill_units(Selected.skill_files,_),
        append(Selected.sources,Selected.skill_files,BoundSources),
        put_dict(sources,Selected,BoundSources,Config),
        sync_effective_hooks_safe(Config)
      ), Error,
      ( rollback_load(Options),
        throw(Error) )).

sync_effective_hooks_safe(Config) :-
    catch(sync_effective_hooks(Config), Error,
          ( remove_all_managed_hooks, throw(Error) )).

% Whole-load rollback: after a failed source or selected-agent validation,
% remove every upstream package/settings/hooks/agents entry, package scopes,
% and unload every module consulted during this failed attempt. Process-local
% module/source associations in known_source/2 are retained as a security
% invariant: a module name seen at one path cannot later be bound to another.
% Arbitrary initialization side effects cannot be undone; the host still
% restarts after a load failure.
rollback_load(Options) :-
    catch(rlm_config:config_reset, _, true),
    retractall(package_registered(_)),
    retractall(package_layer(_, _)),
    forall(known_source(_, Path), catch(unload_file(Path), _, true)),
    forall(member(config_file(Path), Options),
           ( catch(unload_file(Path), _, true) )).

expand_operator_options(Options0,Options,Sources) :-
    must_be(list,Options0),
    findall(P,member(config_file(P),Options0),Files),
    (Files=[] -> Options=Options0,Sources=[]
     ; Files=[Path0],atom(Path0)
     -> source_path(Path0,Path),source_module(Path,agentprolog_options,Module),
        admit_module(Path,Module),
        catch((load_files(Path,[imports([]),silent(true)]),
          call_with_time_limit(5,findnsols(2,O,Module:agentprolog_options(O),Solutions)),
          (Solutions=[FileOptions],is_list(FileOptions) -> true
           ; throw(error(agentprolog_config(non_unique_operator_options),_))),
          maplist(valid_option,FileOptions)),Error,(unload_file(Path),throw(Error))),
        exclude(is_config_file,Options0,CLI),append(FileOptions,CLI,Options),Sources=[Path]
     ; throw(error(agentprolog_config(invalid_operator_config),_))).
is_config_file(config_file(_)).

config_source(plugin(Path),Path).
config_source(package(Root0),Entry) :-
    package_info(Root0,_,Root,_),
    directory_file_path(Root,'prolog/agentprolog_plugin.pl',Entry).
package_info(Root0,Name,Root,Manifest) :-
    absolute_file_name(Root0,Root,[file_type(directory),access(read)]),
    package_manifest(Root,Manifest),
    setup_call_cleanup(open(Manifest,read,S),read_term(S,First,[]),close(S)),
    (First=name(Name),atom(Name) -> true ; throw(error(agentprolog_config(invalid_pack(Root)),_))).
prepare_packages(Options) :-
    findall(Name-Root,(member(package(P),Options),package_info(P,Name,Root,_)),Packages),
    findall(Name,member(Name-_,Packages),Names),
    (select(Name,Names,Rest),memberchk(Name,Rest)
     -> throw(error(agentprolog_config(duplicate_package(Name)),_)) ; true),
    forall(member(_-Root,Packages),pack_attach(Root,[search(first)])).
package_manifest(Root,Manifest) :-
    directory_file_path(Root,'pack.pl',Path),
    absolute_file_name(Path,Manifest,[access(read),file_errors(error)]).

valid_option(plugin(Path)) :- atom(Path), !.
valid_option(package(Path)) :- atom(Path), !.
valid_option(agent(Name)) :- atom(Name), !.
valid_option(trusted_project(B)) :- memberchk(B, [true,false]), !.
valid_option(allowed_capabilities(C)) :- is_list(C), !.
valid_option(budget_limits(D)) :- is_dict(D), !.
valid_option(budget_ceiling(D)) :- is_dict(D), !.
valid_option(O) :- throw(error(agentprolog_config(invalid_option(O)), _)).
unique_options(Options) :-
    findall(Key, (member(O,Options), functor(O,Key,1), \+ memberchk(Key,[plugin,package])), Keys),
    sort(Keys,Unique), length(Keys,N), length(Unique,M),
    (N =:= M -> true ; throw(error(agentprolog_config(duplicate_option), _))).
source_path(Path0, Path) :-
    absolute_file_name(Path0, Path, [access(read), file_type(prolog), file_errors(error)]).

% Package identity is derived from the declared module, which is already
% unique per source.
reset_config_packages :-
    % Start from a clean upstream configuration runtime so entries from an
    % earlier load cannot leak into this effective configuration. Previously
    % consulted package modules are unloaded so the same source path is
    % re-read from disk with corrections and fresh package declarations.
    % Module/source associations in known_source/2 are process-lifetime
    % security state and are never erased here or by whole-load rollback:
    % reusing a module name at a different path remains rejected.
    catch(rlm_config:config_reset, _, true),
    retractall(package_registered(_)),
    retractall(package_layer(_, _)),
    findall(Path, known_source(_, Path), Paths),
    forall(member(Path, Paths),
           ( catch(unload_file(Path), _, true) )).

load_layer(Allowed, Ceiling, Path, Base, Config) :-
    source_module(Path, Module),
    admit_module(Path,Module),
    package_name(Module, Package),
    retractall(package_layer(Package, _)),
    catch(( load_files(Path, [imports([]), silent(true)]),
            (current_predicate(Module:agentprolog_config/1) -> true
            ; throw(error(agentprolog_config(missing_config_predicate(Module)), _))),
            call_with_time_limit(5, findnsols(2, C, Module:agentprolog_config(C), Cs)),
            (Cs = [Layer] -> true ; throw(error(agentprolog_config(non_unique_configuration(Path)), _))),
            validate_layer(Layer),
            resolve_skill_paths(Path,Layer,Resolved),
            validate_layer(Resolved),
            % The package layer registered on rlm_config carries a closed,
            % normalized copy of the resolved layer for upstream provenance.
            normalize_layer(Resolved, Normalized),
            assertz(package_layer(Package, Normalized)),
            assertz(package_registered(Package)),
            rlm_config:config_load_package(Package, Outcome),
            package_load_result(Path, Outcome),
            merge_layer(Base, Resolved, Allowed, Ceiling, Config)
          ), Error,
          ( rollback_load_layer(Package, Module, Path), throw(Error))).

rollback_load_layer(Package, _Module, Path) :-
    catch(rlm_config:config_unload_package(Package, _), _, true),
    retractall(package_layer(Package, _)),
    retractall(package_registered(Package)),
    % known_source/2 is retained: same-path reload is allowed after unload,
    % different-path module reuse remains rejected.
    catch(unload_file(Path), _, true).

% Upstream package load/reuse/failure semantics decide whether a package is
% active. AgentProlog fails closed on any upstream config_error and keeps the
% structured cause in the downstream error wrapper.
package_load_result(_Path, ok(Load)) :- !,
    get_dict(status, Load, Status), memberchk(Status, [loaded, reused]).
package_load_result(Path, error(Error)) :-
    ( is_dict(Error), get_dict(kind, Error, Kind) -> Detail = Kind ; Detail = Error ),
    throw(error(agentprolog_config(package_load_failed(Path, Detail)), _)).
package_load_result(Path, Outcome) :-
    throw(error(agentprolog_config(package_load_failed(Path, Outcome)), _)).

% The trusted package loader registers one validated source layer on the
% upstream rlm_config API: settings through config_set/3 and named agents
% through config_define_agent/3. Upstream provenance for every entry is
% package(agentprolog_source_<Module>). Hooks are registered once the final
% effective hook map is known, so same-name hook replacement semantics match
% downstream merge_layer and each hook has exactly one handler per process.
package_loader(Package, Outcome) :-
    ( package_layer(Package, Layer)
    -> catch(( register_layer_settings(Package, Layer),
                register_layer_agents(Package, Layer),
                Outcome = ok(config_layer{package:Package, registered:true})
              ), Error,
              package_error(Error, Outcome))
    ; Outcome = error(package_not_prepared(Package))
    ).


package_error(error(agentprolog_config(Code), _), error(Code)) :- !.
package_error(Error, error(Error)).

normalize_layer(Layer, Normalized) :-
    closed_data_normalize(Layer, Normalized).

% Ordinary settings are provenance/registration records on rlm_config. The
% effective runtime Config (including its downstream enforced tools and
% capabilities) remains the sole authority; AgentProlog never reads tools,
% capabilities or budgets back from rlm_config:config_get/2.
register_layer_settings(_Package, Layer) :-
    dict_pairs(Layer, _, Pairs),
    findall(Key-Value, (setting_key(Key), member(Key-Value, Pairs)), Settings),
    forall(member(Key-Value, Settings),
           ( closed_data_normalize(Value, Closed),
             rlm_config:config_set(agentprolog:Key, Closed, ok(_)) )).

setting_key(Key) :-
    memberchk(Key, [profile, mode, tools, capabilities, runtime_options,
                    budget, default_agent, skill_files, selected_skills]).

register_layer_agents(_Package, Layer) :-
    ( get_dict(agents, Layer, Agents) -> true ; Agents = _{} ),
    dict_pairs(Agents, _, Pairs),
    forall(member(Name-Value, Pairs),
           ( rlm_config:config_define_agent(Name, Value, Outcome),
             ( Outcome = ok(_) -> true
             ; throw(error(agentprolog_config(configure_failed(Outcome)), _)) )
           )).

% Reconcile the upstream ordered hook registry with the final effective hook
% map after merge_layer has applied later-source-wins replacement and after
% named-agent selection. All previously registered AgentProlog-managed hook
% handlers are removed first. Each final effective hook then has exactly one
% handler registered through config_add_hook/4 with host origin; the effective
% runtime Config and its hook closures remain the sole authority. Package
% settings/agents retain package(...) provenance; hook entries are host-scoped
% because a hook may be replaced or introduced by named-agent selection after
% the source layers merged.
% Failure rolls the load back through load_configuration.
sync_effective_hooks(Config) :-
    ( get_dict(hooks, Config, Effective) -> true ; Effective = _{} ),
    dict_pairs(Effective, _, EffectivePairs),
    remove_all_managed_hooks,
    forall(member(Hook-Closure, EffectivePairs),
      ( hook_priority(Hook, Priority),
        hook_handler(Hook, Closure, Handler),
        rlm_config:config_add_hook(Hook, Handler, [priority(Priority)], Outcome),
        ( Outcome = ok(_) -> true
        ;   remove_all_managed_hooks,
            throw(error(agentprolog_config(configure_failed(Outcome)), _)) )
      )).

remove_all_managed_hooks :-
    forall((rlm_config:config_snapshot(Snapshot),
            member(config_hook_entry{hook:Hook,
                                     handler:Handler,
                                     origin:_},
                   Snapshot.hooks),
            managed_hook_handler(Handler)),
           ( catch(rlm_config:config_remove_hook(Hook, Handler, _), _, true) )).

managed_hook_handler(agentprolog_config:package_artifact_hook(_)).
managed_hook_handler(agentprolog_config:package_value_hook(_)).

hook_priority(_, 100).

% Upstream hook handler ABI is call(Handler, Input, Outcome) -> ok(Next) | error(Error).
% Artifact validation keeps its downstream complete/1 or approval/1 decision
% contract by returning that decision as ok(Decision). A failing artifact
% closure yields error(artifact_hook_failed) (upstream wraps it as a structured
% hook_rejected config_error) instead of a throwing handler.
hook_handler(validate_artifact, Closure,
             agentprolog_config:package_artifact_hook(Closure)) :- !.
hook_handler(_, Closure, agentprolog_config:package_value_hook(Closure)).

package_artifact_hook(Closure, Result, Outcome) :-
    ( call(Closure, Result, Decision)
    -> Outcome = ok(Decision)
    ; Outcome = error(artifact_hook_failed)
    ).
package_value_hook(Closure, Input, Outcome) :-
    call(Closure, Input, Outcome).

admit_module(Path,Module) :-
    ( known_source(Module, Existing) ->
        ( Existing \== Path
        -> throw(error(agentprolog_config(module_conflict(Module, Existing, Path)), _))
        ; true )
    ; ( module_property(Module, file(Existing)) -> true ; Existing = none ),
      ( Existing \== none, Existing \== Path,
        ( Existing == user -> false ; module_has_user_pred(Module) )
      -> throw(error(agentprolog_config(module_conflict(Module, Existing, Path)), _))
      ; true ),
      ( current_module(Module), Module \== user, \+ module_property(Module, file(Path)),
        module_has_user_pred(Module)
      -> throw(error(agentprolog_config(reserved_module(Module)), _)) ; true )
    ),
    (known_source(Module,Path) -> true ; assertz(known_source(Module,Path))).

% True when Module defines at least one non-module-internal predicate. A
% module shell left behind by unload_file/1 (no user predicates) is reusable;
% any live module is reserved/owned, preserving module isolation.
module_has_user_pred(Module) :-
    current_predicate(Module:Pred),
    functor(Pred, Name, Arity),
    defined_procedure(Module, Name, Arity),
    \+ reserved_module_predicate(Name, Arity).

defined_procedure(Module, Name, Arity) :-
    functor(Head, Name, Arity),
    predicate_property(Module:Head, defined).

reserved_module_predicate(module, _).
reserved_module_predicate((/), 2).
reserved_module_predicate('$export', _).
reserved_module_predicate('$import', _).
reserved_module_predicate('$module', _).

package_name(Module, Package) :-
    atom_concat(agentprolog_source_, Module, Package).

source_module(Path, Module) :- source_module(Path,agentprolog_config,Module).
source_module(Path, Predicate, Module) :-
    setup_call_cleanup(open(Path, read, Stream, [encoding(utf8)]),
                       read_term(Stream, Term, [syntax_errors(error)]), close(Stream)),
    (Term = (:- module(Module, Exports)), atom(Module), is_list(Exports),
     memberchk(Predicate/1, Exports)
    -> true
    ; throw(error(agentprolog_config(module_declaration_required(Path)), _))).

validate_layer(Layer) :-
    (is_dict(Layer) -> true ; throw(error(agentprolog_config(expected_dict), _))),
    dict_pairs(Layer, _, Pairs),
    forall(member(K-_, Pairs),
        (memberchk(K, [profile,mode,tools,capabilities,runtime_options,budget,hooks,
                      agents,default_agent,skill_files,selected_skills]) -> true
        ; throw(error(agentprolog_config(unknown_key(K)), _)))),
    (get_dict(profile, Layer, Profile) -> valid_profile(Profile) ; true),
    (get_dict(mode, Layer, Mode) -> member_or_error(Mode, [direct,rlm], invalid_mode) ; true),
    (get_dict(tools, Layer, Tools) -> must_be(list, Tools), maplist(valid_tool, Tools) ; true),
    (get_dict(capabilities, Layer, Caps) -> validate_caps(Caps) ; true),
    (get_dict(runtime_options, Layer, Opts) -> valid_runtime_options(Opts) ; true),
    (get_dict(budget, Layer, B) -> must_be(dict, B) ; true),
    (get_dict(hooks, Layer, H) -> valid_hooks(H) ; true),
    (get_dict(agents,Layer,Agents) -> must_be(dict,Agents),dict_pairs(Agents,_,AP),maplist(valid_agent,AP) ; true),
    (get_dict(default_agent,Layer,Name) -> must_be(atom,Name) ; true),
    (get_dict(skill_files,Layer,Files) -> must_be(list,Files),maplist(must_be(atom),Files) ; true),
    (get_dict(selected_skills,Layer,Skills) -> must_be(list,Skills),maplist(must_be(atom),Skills) ; true).

valid_agent(Name-Layer) :-
    must_be(atom,Name), must_be(dict,Layer),
    forall(member(Key,[agents,default_agent]),
      (get_dict(Key,Layer,_) -> throw(error(agentprolog_config(nested_agent_configuration(Name)),_)) ; true)),
    validate_layer(Layer).

resolve_skill_paths(Source,Layer,Resolved) :-
    file_directory_name(Source,Directory),
    (get_dict(skill_files,Layer,Files)
     -> maplist(relative_source(Directory),Files,Paths),put_dict(skill_files,Layer,Paths,L1)
     ; L1=Layer),
    (get_dict(agents,L1,Agents)
     -> dict_pairs(Agents,Tag,Pairs),maplist(resolve_agent_paths(Source),Pairs,NewPairs),
        dict_pairs(NewAgents,Tag,NewPairs),put_dict(agents,L1,NewAgents,Resolved)
     ; Resolved=L1).
resolve_agent_paths(Source,Name-Layer,Name-Resolved) :- resolve_skill_paths(Source,Layer,Resolved).
relative_source(Directory,Path,Absolute) :-
    absolute_file_name(Path,Absolute,[relative_to(Directory),access(read),file_errors(error)]).

select_agent(none,_,Config,Config) :- !.
select_agent(Name,Allowed,Base,Config) :-
    (get_dict(Name,Base.agents,Layer) -> true ; throw(error(agentprolog_config(unknown_agent(Name)),_))),
    (get_dict(capabilities,Layer,Caps)
     -> forall(member(C,Caps),(memberchk(C,Base.capabilities) -> true
             ; throw(error(agentprolog_config(agent_capability_expansion(C)),_))))
     ; true),
    merge_layer(Base,Layer,Allowed,Base.budget,Selected),
    override_option(agent_name(Name),Selected.runtime_options,Options),
    put_dict(_{agent:Name,runtime_options:Options},Selected,Config).

valid_profile(P) :- atom(P), P \== '', !.
valid_profile(P) :- string(P), P \== "", !.
valid_profile(P) :- throw(error(agentprolog_config(invalid_profile(P)), _)).
member_or_error(V, Allowed, Code) :-
    (memberchk(V, Allowed) -> true ; throw(error(agentprolog_config(Code-V), _))).
validate_caps(Caps) :-
    must_be(list, Caps),
    capabilities_normalize(Caps, Validated),
    (Validated = ok(_) -> true ; throw(error(agentprolog_config(invalid_capabilities(Validated)), _))),
    sort(Caps, Unique), length(Caps, N), length(Unique, M),
    (N =:= M -> true ; throw(error(agentprolog_config(duplicate_capability), _))).
qualified(tool_handler(Preflight, Execute)) :- !, qualified(Preflight), qualified(Execute).
qualified(H) :- qualified_closure(H).
qualified_closure(M:G) :- atom(M), callable(G), ground(G), !.
qualified_closure(H) :- throw(error(agentprolog_config(qualified_handler_required(H)), _)).
valid_tool(tool(Schema, Handler)) :-
    is_dict(Schema), qualified(Handler), !,
    setup_call_cleanup(tool_registry_create(Registry),
      (tool_register(Registry, Schema, Handler, Result),
       (Result = ok(_) -> true ; throw(error(agentprolog_config(invalid_tool(Result)), _)))),
      tool_registry_destroy(Registry)).
valid_tool(Tool) :- throw(error(agentprolog_config(invalid_tool(Tool)), _)).

valid_runtime_options(Options) :-
    must_be(list, Options),
    maplist(runtime_option_key, Options, Keys),
    sort(Keys, Unique), length(Keys, N), length(Unique, M),
    (N =:= M -> true ; throw(error(agentprolog_config(duplicate_runtime_option), _))).
runtime_option_key(Option, Key) :-
    compound(Option), compound_name_arity(Option, Key, 1),
    memberchk(Key, [provider,provider_name,model_handler,planner_handler,prompt_compile_mode,system_prompt,
                   agent_name,planner_max_tokens]),
    ground(Option), !,
    (memberchk(Key,[model_handler,planner_handler])
    -> arg(1,Option,Handler), qualified_closure(Handler)
    ; true).
runtime_option_key(Option, _) :- throw(error(agentprolog_config(unsupported_runtime_option(Option)), _)).
valid_hooks(Hooks) :-
    must_be(dict, Hooks), dict_pairs(Hooks, _, Pairs),
    forall(member(K-H, Pairs),
      (memberchk(K, [validate_artifact]) -> qualified_closure(H)
      ; throw(error(agentprolog_config(unknown_hook(K)), _)))).

merge_layer(Base, Layer, Allowed, Ceiling, Config) :-
    dict_default(Layer, tools, [], Added), append(Base.tools, Added, Tools),
    maplist(tool_name, Tools, Names), sort(Names, Unique), length(Names,N), length(Unique,M),
    (N =:= M -> true ; throw(error(agentprolog_config(duplicate_tool_name), _))),
    dict_default(Layer, capabilities, Base.capabilities, Caps),
    forall(member(C, Caps), (memberchk(C, Allowed) -> true
                           ; throw(error(agentprolog_config(capability_not_granted(C)), _)))),
    forall(member(tool(Name), Caps), (memberchk(Name, Names) -> true
                                    ; throw(error(agentprolog_config(capability_without_tool(Name)), _)))),
    dict_default(Layer, runtime_options, [], NewOptions),
    foldl(override_option, NewOptions, Base.runtime_options, Options),
    dict_default(Layer, budget, _{}, NewBudget), budget_merge(Base.budget, NewBudget, Ceiling, Budget),
    dict_default(Layer, hooks, _{}, NewHooks), put_dict(NewHooks, Base.hooks, Hooks),
    dict_default(Layer, profile, Base.profile, Profile),
    dict_default(Layer, mode, Base.mode, Mode),
    dict_default(Layer, agents, _{}, AddedAgents), dict_pairs(AddedAgents,_,AgentPairs),
    forall(member(Name-_,AgentPairs),(get_dict(Name,Base.agents,_) -> throw(error(agentprolog_config(duplicate_agent(Name)),_)) ; true)),
    put_dict(AddedAgents,Base.agents,Agents),
    dict_default(Layer, default_agent, Base.default_agent, DefaultAgent),
    dict_default(Layer, skill_files, [], AddedFiles),append(Base.skill_files,AddedFiles,SkillFiles),
    dict_default(Layer, selected_skills, Base.selected_skills, SelectedSkills),
    put_dict(_{profile:Profile,mode:Mode,tools:Tools,capabilities:Caps,
               runtime_options:Options,budget:Budget,hooks:Hooks,agents:Agents,
               default_agent:DefaultAgent,skill_files:SkillFiles,selected_skills:SelectedSkills}, Base, Config).
tool_name(tool(Schema,_), Name) :- Name = Schema.name.
dict_default(Dict, Key, Default, Value) :- (get_dict(Key,Dict,Found) -> Value=Found ; Value=Default).
override_option(Option, Old, New) :-
    runtime_option_key(Option, Key), exclude(has_key(Key), Old, Rest), append(Rest,[Option],New).
has_key(Key, Option) :- compound_name_arity(Option, Key, 1).
budget_merge(Base, Requested, Ceiling, Budget) :-
    must_be(dict, Requested), dict_pairs(Requested, _, Pairs),
    forall(member(Key-Value, Pairs),
       (get_dict(Key, Ceiling, Limit), valid_budget_value(Key, Value), Value =< Limit
       -> true ; throw(error(agentprolog_config(invalid_budget(Key,Value)), _)))),
    put_dict(Requested, Base, Budget).

valid_budget_value(Key, Value) :-
    (memberchk(Key,[time_limit,max_cost_usd]) -> number(Value) ; integer(Value)),
    (memberchk(Key,[max_tool_calls,max_recursion_depth,max_cost_usd]) -> Value >= 0 ; Value > 0).

register_config_tools(Config, Registry) :-
    forall(member(tool(Schema,Handler), Config.tools),
      (tool_register(Registry, Schema, Handler, Outcome),
       (Outcome = ok(_) -> true ; throw(error(agentprolog_config(tool_registration_failed(Outcome)), _))))).

% Introspection over the upstream configuration packages for this process.
% status returns the upstream load record only for a registered (admitted)
% source package; an unknown/unadmitted package fails rather than reporting.
config_package_status(Package, Load) :-
    package_registered(Package),
    rlm_config:config_package_loaded(Package, Load).
config_package_source(Package, Path, Module) :-
    atom_concat(agentprolog_source_, Module, Package),
    package_registered(Package),
    known_source(Module, Path).

% Generic trusted hook dispatch: runs the registered upstream hook chain for
% Hook. Fails when no handler is registered; a rejected/failed/exception hook
% surfaces as error(agentprolog_config(hook_failed(ConfigError))).
run_config_hook(Hook, Input, Result) :-
    rlm_config:config_hooks(Hook, Handlers),
    Handlers \== [],
    rlm_config:config_run_hooks(Hook, Input, Outcome),
    ( Outcome = ok(Result) -> true
    ; Outcome = error(Error), throw(error(agentprolog_config(hook_failed(Error)), _))
    ).

% Artifact validation dispatch for a completed native result. When the
% effective configuration declares validate_artifact, AgentProlog runs the
% single upstream-registered handler for it through rlm_config:config_run_hooks/3.
% The handler returns ok(complete(Artifact)) or ok(approval(Artifact)) per the
% existing artifact hook contract; handler failure/rejection surfaces as
% error(agentprolog_config(artifact_hook_failed(ConfigError))). With no hook
% configured, the result completes as complete(_{text:Text}).
artifact_hook(Config, Result, Decision) :-
    ( get_dict(hooks, Config, Hooks),
      get_dict(validate_artifact, Hooks, _Closure)
    -> (   rlm_config:config_hooks(validate_artifact, [_|_])
       ->  rlm_config:config_run_hooks(validate_artifact, Result, HookOutcome),
           ( HookOutcome = ok(Decision) -> true
           ; HookOutcome = error(Error),
             throw(error(agentprolog_config(artifact_hook_failed(Error)), _)) )
       ;   throw(error(agentprolog_config(artifact_hook_failed(no_handler_registered)), _))
       )
    ; Decision = complete(_{text:Result.value})
    ).
