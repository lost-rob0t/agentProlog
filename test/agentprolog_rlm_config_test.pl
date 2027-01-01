:- begin_tests(agentprolog_rlm_config).
:- discontiguous test/2.
:- use_module('../prolog/agentprolog_config').
:- use_module('../prolog/agentprolog_session').
:- use_module(library(filesex)).
:- use_module(library(rlm_config)).

project(Root) :- tmp_file(agentprolog_rlm_config,Root), make_directory(Root).
cleanup_project(Root) :-
    findall(File, (source_file(File), atom_concat(Root,'/',_), atom_concat(Root,_,File)), Files),
    maplist(unload_file, Files),
    delete_directory_and_contents(Root).

write_source(Root, Relative, Text, Path) :-
    directory_file_path(Root,Relative,Path), file_directory_name(Path,Dir),
    make_directory_path(Dir),
    setup_call_cleanup(open(Path,write,S), format(S,'~s',[Text]), close(S)).

write_module(Root, Relative, Module, Body, Path) :-
    format(string(Text),':- module(~w,[agentprolog_config/1]).~nagentprolog_config(~s).~n',
           [Module,Body]),
    write_source(Root,Relative,Text,Path).

package_for(Module, Package) :-
    atom_concat(agentprolog_source_, Module, Package).

example_path(Name, Path) :-
    source_file(plunit_agentprolog_rlm_config:example_path(_,_), File),
    file_directory_name(File, Dir),
    atom_concat('../examples/configurations/', Name, Relative),
    absolute_file_name(Relative, Path, [relative_to(Dir), access(read)]).

% The package loader runs once per load configuration; reuse within the same
% load (upstream status reused) does not re-invoke it.
test(package_load_reuse_unload_and_provenance,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'layer.pl',config_rlm_layer,
      "_{profile:rlm_package,mode:direct,budget:_{max_model_calls:2},runtime_options:[provider_name(pkg)]}",Path),
    package_for(config_rlm_layer,Package),
    setup_call_cleanup(true,
      ( load_configuration(Root,[plugin(Path)],C),
        assertion(C.profile == rlm_package),
        rlm_config:config_package_loaded(Package),
        rlm_config:config_package_loaded(Package,_),
        rlm_config:config_load_package(Package, ok(Reused)),
        assertion(Reused.status == reused),
        rlm_config:config_get(agentprolog:profile, rlm_package),
        rlm_config:config_snapshot(Snapshot),
        assertion(Snapshot.generation >= 2),
        assertion(member(config_setting{key:agentprolog:profile,value:rlm_package,
                                        origin:package(Package),sequence:_},
                         Snapshot.settings)) ),
      ( rlm_config:config_unload_package(Package, ok(Unloaded)),
        assertion(Unloaded.package == Package),
        assertion(\+ rlm_config:config_get(agentprolog:profile, _)),
        assertion(\+ rlm_config:config_package_loaded(Package)) )).

% Reloading the same effective configuration replaces package entries cleanly.
test(package_reload_is_stable_without_accumulation,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'reload.pl',config_rlm_reload,
      "_{profile:rlm_reload,budget:_{max_model_calls:3}}",Path),
    package_for(config_rlm_reload,Package),
    load_configuration(Root,[plugin(Path)],A),
    assertion(A.profile == rlm_reload),
    rlm_config:config_package_loaded(Package,_),
    load_configuration(Root,[plugin(Path)],B),
    assertion(B.profile == rlm_reload),
    rlm_config:config_get(agentprolog:profile, rlm_reload),
    rlm_config:config_snapshot(Snapshot),
    findall(key(Key), (member(config_setting{key:Key},Snapshot.settings)), Keys),
    sort(Keys,Unique), length(Keys,N), length(Unique,M),
    assertion(N =:= M).

% A downstream validation failure rolls back the upstream package entries.
test(downstream_validation_failure_rolls_back_package_entries,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'bad.pl',config_rlm_bad,
      "_{profile:rlm_bad,budget:_{max_model_calls:99}}",Path),
    package_for(config_rlm_bad,Package),
    catch(load_configuration(Root,[plugin(Path)],_),Error,true),
    assertion(Error = error(agentprolog_config(invalid_budget(max_model_calls,99)),_)),
    assertion(\+ rlm_config:config_package_loaded(Package)),
    assertion(\+ rlm_config:config_get(agentprolog:profile, _)),
    assertion(\+ current_predicate(config_rlm_bad:agentprolog_config/1)).

% Artifact validation is registered through the upstream ordered hook registry
% and AgentProlog executes it via config_run_hooks/3.
test(artifact_hook_uses_upstream_hook_registry,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    example_path('artifact-hook.pl', Path),
    load_configuration(Root,[plugin(Path)],C),
    rlm_config:config_hooks(validate_artifact,
      [agentprolog_config:package_artifact_hook(agentprolog_example_artifact_hook:review_artifact)]),
    rlm_config:config_snapshot(Snapshot),
    member(config_hook_entry{hook:validate_artifact,
                             priority:100,
                             handler:agentprolog_config:package_artifact_hook(agentprolog_example_artifact_hook:review_artifact),
                             origin:host,sequence:_},
           Snapshot.hooks),
    rlm_config:config_run_hooks(validate_artifact,_{value:"Draft for review"},OkOutcome),
    ( OkOutcome = ok(Approval), Approval = approval(Artifact),
      assertion(Artifact.text == "Draft for review"),
      assertion(Artifact.published == false)
    -> true ; assertion(fail) ),
    rlm_config:config_run_hooks(validate_artifact,_{value:""},RejectOutcome),
    ( RejectOutcome = error(Error) ->
      assertion(Error.kind == hook_rejected),
      assertion(Error.cause == artifact_hook_failed)
    ; assertion(fail) ),
    catch(agentprolog_config:artifact_hook(C,_{value:""},_),HookError,true),
    assertion(HookError = error(agentprolog_config(artifact_hook_failed(_)),_)),
    ( agentprolog_config:artifact_hook(C,_{value:"Draft for review"},Final) ->
      assertion(Final = approval(_))
    ; assertion(fail) ).

% Hook chain ordering is enforced by upstream rlm_config: priority ascending.
test(hook_chain_runs_in_priority_order_and_fails_closed) :-
    rlm_config:config_reset,
    rlm_config:config_add_hook(test_chain, plunit_agentprolog_rlm_config:hook_add, [priority(10)], ok(_)),
    rlm_config:config_add_hook(test_chain, plunit_agentprolog_rlm_config:hook_double, [priority(20)], ok(_)),
    rlm_config:config_run_hooks(test_chain, 3, ok(Result)),
    assertion(Result =:= 8), % (3+1)*2: ascending priority ran add then double
    rlm_config:config_reset.

hook_add(Input, ok(Next)) :- Next is Input+1.
hook_double(Input, ok(Next)) :- Next is Input*2.
hook_reject(_, error(rejected_for_test)).
hook_ok(Input, ok(Input)).


test(hook_rejection_stops_chain_with_structured_error) :-
    rlm_config:config_reset,
    rlm_config:config_add_hook(test_reject, plunit_agentprolog_rlm_config:hook_reject, ok(_)),
    rlm_config:config_add_hook(test_reject, plunit_agentprolog_rlm_config:hook_add, ok(_)),
    rlm_config:config_run_hooks(test_reject, 3, error(Error)),
    assertion(Error.kind == hook_rejected),
    assertion(Error.cause == rejected_for_test),
    rlm_config:config_reset.

% Named agents are registered through upstream config_define_agent with
% package provenance; downstream selection still narrows capabilities/budget.
test(named_agents_registered_with_provenance_and_narrowed,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'agents.pl',config_rlm_agents,
      "_{profile:rlm_team,capabilities:[context(peek),context(search)],budget:_{max_model_calls:4},agents:_{builder:_{capabilities:[context(peek)],budget:_{max_model_calls:2},runtime_options:[system_prompt(\"BUILD\")]}},default_agent:builder}",Path),
    package_for(config_rlm_agents,Package),
    load_configuration(Root,[plugin(Path),allowed_capabilities([context(peek),context(search)])],C),
    rlm_config:config_agent(builder, Spec),
    assertion(Spec.capabilities == [context(peek)]),
    rlm_config:config_agents(Agents),
    assertion(member(config_agent{name:builder,spec:Spec,origin:package(Package)},Agents)),
    assertion(C.agent == builder),
    assertion(C.capabilities == [context(peek)]),
    assertion(C.budget.max_model_calls == 2),
    assertion(memberchk(system_prompt("BUILD"),C.runtime_options)),
    assertion(memberchk(agent_name(builder),C.runtime_options)).

% Upstream package definitions cannot widen downstream capability gates.
test(parent_agent_capabilities_cannot_expand,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'expand.pl',config_rlm_expand,
      "_{capabilities:[context(peek)],agents:_{builder:_{capabilities:[context(search)]}}}",Path),
    catch(load_configuration(Root,[plugin(Path),agent(builder),
          allowed_capabilities([context(peek),context(search)])],_),Error,true),
    assertion(Error = error(agentprolog_config(agent_capability_expansion(context(search))),_)).

% Session config identity includes package-produced effective configuration and
% rejects reopening with a different configuration.
test(session_identity_rejects_package_config_mismatch,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'session.pl',config_rlm_session,
      "_{profile:session_profile,budget:_{max_model_calls:2}}",Path),
    tmp_file(agentprolog_rlm_session,Directory), make_directory(Directory),
    setup_call_cleanup(true,
      ( load_configuration(Root,[plugin(Path)],Loaded),
        agentprolog_session:initialize(Directory,Loaded),
        put_dict(profile,Loaded,different,Other),
        catch(agentprolog_session:initialize(Directory,Other),Error,true),
        assertion(Error = error(session_configuration_mismatch,_)) ),
      delete_directory_and_contents(Directory)).

% Operator/CLI surfaces remain compatible: config_file expands a local option
% module and feeds trusted plugins/grants through the same rlm_config path.
test(operator_config_file_still_loads,
     [setup(project(R)),cleanup(cleanup_project(R))]) :-
    write_module(R,'operator_plugin.pl',config_rlm_operator_plugin,
      "_{profile:operator_plugin,capabilities:[context(peek)]}",Plugin),
    directory_file_path(R,'operator.pl',Operator),
    setup_call_cleanup(open(Operator,write,S),
      format(S,':- module(config_rlm_operator,[agentprolog_options/1]).~nagentprolog_options([plugin(~q),allowed_capabilities([context(peek)])]).~n',
             [Plugin]), close(S)),
    load_configuration(R,[config_file(Operator)],C),
    assertion(C.profile == operator_plugin),
    assertion(C.capabilities == [context(peek)]),
    assertion(memberchk(Operator,C.sources)),
    rlm_config:config_get(agentprolog:profile, operator_plugin).



% Multi-source loads emit per-source setting provenance and later-source-wins
% same-name hook replacement (single upstream handler = effective closure).
test(multi_source_provenance_and_hook_replacement,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module2_module(Root,'first.pl',config_rlm_multi_a,
      "_{profile:first,hooks:_{validate_artifact:config_rlm_multi_a:validate},agents:_{first_agent:_{budget:_{max_model_calls:2}}}}",Path),
    write_module2_module(Root,'second.pl',config_rlm_multi_b,
      "_{profile:second,hooks:_{validate_artifact:config_rlm_multi_b:validate},agents:_{second_agent:_{budget:_{max_model_calls:1}}}}",Second),
    package_for(config_rlm_multi_a,FirstPkg),
    package_for(config_rlm_multi_b,SecondPkg),
    load_configuration(Root,[plugin(Path),plugin(Second)],C),
    assertion(C.profile == second),
    rlm_config:config_snapshot(Snapshot),
    ( member(config_setting{key:agentprolog:profile,value:first,
                            origin:package(FirstPkg),sequence:_},Snapshot.settings) -> true
    ; assertion(fail) ),
    ( member(config_setting{key:agentprolog:profile,value:second,
                            origin:package(SecondPkg),sequence:_},Snapshot.settings) -> true
    ; assertion(fail) ),
    rlm_config:config_agent(second_agent, A),
    assertion(A.budget.max_model_calls == 1),
    ( member(config_agent{name:second_agent,spec:A,origin:package(SecondPkg)},Snapshot.agents) -> true
    ; assertion(fail) ),
    rlm_config:config_hooks(validate_artifact, Handlers),
    assertion(Handlers == [agentprolog_config:package_artifact_hook(config_rlm_multi_b:validate)]),
    rlm_config:config_run_hooks(validate_artifact,_{value:"Second"},ok(SecondDecision)),
    ( SecondDecision = approval(SecondResult), SecondResult.second == true
    -> true ; assertion(fail) ),
    findall(E, (member(E,Snapshot.hooks), E.hook == validate_artifact, E.origin == host), Es),
    assertion(Es = [config_hook_entry{hook:validate_artifact,
                                     handler:agentprolog_config:package_artifact_hook(config_rlm_multi_b:validate),
                                     origin:host,priority:100,sequence:_}]).

% Write a module exporting agentprolog_config/1 and validate/2 returning the
% expected approval decision with both first/second discriminator keys.
write_module2_module(Root, Relative, Module, Body, Path) :-
    format(string(Text), ':- module(~w,[agentprolog_config/1,validate/2]).~nagentprolog_config(~s).~nvalidate(_, approval(_{first:true,second:true})).~n',
           [Module,Body]),
    write_source(Root,Relative,Text,Path).

% Whole-load rollback removes intermediate source entries, package scopes and
% modules when a later source fails.
test(multi_source_failure_rolls_back_earlier_sources,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'first.pl',config_rlm_multi_first,
      "_{profile:first,mode:direct,budget:_{max_model_calls:2},agents:_{a1:_{budget:_{max_model_calls:1}}}}",First),
    write_module(Root,'second.pl',config_rlm_multi_second,
      "_{profile:second,budget:_{max_model_calls:99}}",Second),
    package_for(config_rlm_multi_first,FirstPkg),
    package_for(config_rlm_multi_second,SecondPkg),
    catch(load_configuration(Root,[plugin(First),plugin(Second)],_),Error,true),
    assertion(Error = error(agentprolog_config(invalid_budget(max_model_calls,99)),_)),
    assertion(\+ rlm_config:config_package_loaded(FirstPkg)),
    assertion(\+ rlm_config:config_package_loaded(SecondPkg)),
    assertion(\+ rlm_config:config_get(agentprolog:profile, _)),
    assertion(\+ rlm_config:config_agent(a1, _)),
    rlm_config:config_hooks(validate_artifact, []),
    assertion(\+ current_predicate(config_rlm_multi_first:agentprolog_config/1)),
    assertion(\+ current_predicate(config_rlm_multi_second:agentprolog_config/1)),
    assertion(\+ agentprolog_config:config_package_status(FirstPkg, _)).

% Upstream package-loader failure (duplicate agent across packages) surfaces
% through package_loader and fails closed without leaking partial entries.
test(upstream_package_loader_failure_rolls_back,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'loader_first.pl',config_rlm_loader_first,
      "_{profile:loader_first,agents:_{shared_agent:_{budget:_{max_model_calls:1}}}}",First),
    write_module(Root,'loader_fail.pl',config_rlm_loader_fail,
      "_{profile:loader_fail,agents:_{shared_agent:_{budget:_{max_model_calls:1}}}}",Path),
    package_for(config_rlm_loader_first,FirstPkg),
    package_for(config_rlm_loader_fail,Package),
    catch(load_configuration(Root,[plugin(First),plugin(Path)],_),Error,true),
    assertion(Error = error(agentprolog_config(package_load_failed(Path,configure_failed(_))),_)),
    assertion(\+ rlm_config:config_package_loaded(Package)),
    assertion(\+ rlm_config:config_package_loaded(FirstPkg)),
    assertion(\+ agentprolog_config:config_package_status(Package, _)),
    assertion(\+ agentprolog_config:config_package_status(FirstPkg, _)).

% New public API surface: status admission, source lookup and generic
% run_config_hook dispatch.
test(public_package_introspection_and_run_config_hook,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    format(string(Text), ':- module(config_rlm_api,[agentprolog_config/1,validate/2]).~nagentprolog_config(_{profile:api_profile,hooks:_{validate_artifact:config_rlm_api:validate}}).~nvalidate(Input, ok(Input)).~n', []),
    write_source(Root,'api.pl',Text,Path),
    package_for(config_rlm_api, Package),
    load_configuration(Root,[plugin(Path)],_C),
    agentprolog_config:config_package_status(Package, Load),
    assertion(Load.package == Package),
    agentprolog_config:config_package_source(Package, Path, config_rlm_api),
    agentprolog_config:run_config_hook(validate_artifact, "value", ok("value")),
    assertion(\+ agentprolog_config:config_package_status(agentprolog_source_unadmitted, _)).


% Module/source associations survive rollback and reset: the same path can be
% reloaded, but the same module name at a different path stays rejected.
test(known_source_retained_after_rollback_and_reset,
     [setup(project(Root)),cleanup(cleanup_project(Root))]) :-
    write_module(Root,'first.pl',config_rlm_known_rollback,
      "_{profile:first,budget:_{max_model_calls:2}}",First),
    write_module(Root,'second.pl',config_rlm_known_rollback_rollback_second,
      "_{profile:second,budget:_{max_model_calls:99}}",Second),
    catch(load_configuration(Root,[plugin(First),plugin(Second)],_),Error,true),
    assertion(Error = error(agentprolog_config(invalid_budget(max_model_calls,99)),_)),
    assertion(\+ current_predicate(config_rlm_known_rollback:agentprolog_config/1)),
    ( agentprolog_config:known_source(config_rlm_known_rollback, First) -> true ; assertion(fail) ),
    % Same path reload after rollback works.
    write_module(Root,'second.pl',config_rlm_known_rollback_rollback_second,
      "_{profile:second,budget:_{max_model_calls:2}}",_),
    load_configuration(Root,[plugin(First),plugin(Second)],C),
    assertion(C.profile == second),
    % A different path claiming the same module name remains rejected.
    write_module(Root,'other.pl',config_rlm_known_rollback,
      "_{profile:other}",Other),
    catch(load_configuration(Root,[plugin(Other)],_),Error2,true),
    assertion(Error2 = error(agentprolog_config(module_conflict(config_rlm_known_rollback,_,_)),_)).
    % (previous load's known_source association is retained across reset).

% A manually built Config with a validate_artifact hook but no registered
% upstream handler fails closed with a structured artifact_hook_failed error.
test(artifact_hook_without_registered_handler_fails_closed) :-
    rlm_config:config_reset,
    Config = config{hooks:_{validate_artifact:plunit_agentprolog_rlm_config:hook_ok}},
    catch(agentprolog_config:artifact_hook(Config,_{value:"x"},_),Error,true),
    assertion(Error = error(agentprolog_config(artifact_hook_failed(no_handler_registered)),_)).

:- end_tests(agentprolog_rlm_config).
