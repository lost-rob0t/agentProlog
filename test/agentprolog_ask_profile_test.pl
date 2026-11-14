:- begin_tests(agentprolog_ask_profile).
:- use_module('../prolog/agentprolog_ask_profile').
:- use_module('../prolog/agentprolog_config').
:- use_module('../prolog/agentprolog_session').
:- dynamic called/1.
planner(Request,ok(Output)) :- assertz(called(Request)),
 Output=planner_output{plan:plan([final(literal("profile answer"))]),
 usage:_{prompt_tokens:2,completion_tokens:1,total_tokens:3,cost:0.0}}.
config(C) :- default_configuration(D),
 put_dict(_{capabilities:[model(openai_compatible)],runtime_options:[ask_profiles([review-reader]),subagents(true),
 provider(provider(openai_compatible,[])),provider_name(openai_compatible),
 planner_handler(plunit_agentprolog_ask_profile:planner)],agents:_{reader:_{mode:rlm}}},D,C).
run(C,Objective,Outcome) :- rlm_completion:rlm_cancellation_token(T),
 setup_call_cleanup(assertz(agentprolog_session:run_token(ask_profile_test,T)),
 agentprolog_session:native_execute(C,Objective,ask_profile_test,Outcome),
 retractall(agentprolog_session:run_token(ask_profile_test,_))).
test(real_supervised_profile_usage) :- retractall(called(_)),config(C),
 run(C,"/ask review explain",ok(R)),assertion(R.usage.model_calls=:=1),
 assertion(R.usage.total_tokens=:=3),assertion(sub_string(R.value,_,_,_,"profile answer")),
 findall(X,called(X),[_]).
test(no_implicit_profile_fallback) :- retractall(called(_)),config(C),
 run(C,"/ask reader explain",error(E)),assertion(E.kind==unknown_expert),assertion(\+called(_)).
test(collision_fails_closed) :- retractall(called(_)),config(B),
 put_dict(tools,B,[tool(_{name:expert_review},not_called)],C),
 run(C,"/ask review explain",error(E)),assertion(E.kind==ambiguous_expert_alias),assertion(\+called(_)).
test(disabled_subagents_no_provider) :- retractall(called(_)),config(B),
 select(subagents(true),B.runtime_options,Rest),put_dict(runtime_options,B,Rest,C),
 run(C,"/ask review explain",error(_)),assertion(\+called(_)).
test(exhausted_budget_no_provider) :- retractall(called(_)),config(B),
 put_dict(max_model_calls,B.budget,0,Budget),put_dict(budget,B,Budget,C),
 run(C,"/ask review explain",error(_)),assertion(\+called(_)).
test(no_profile_substitution) :- retractall(called(_)),config(C),
 ask_profile_execute(C,unused,review,other,"question",error(_)),assertion(\+called(_)).
test(write_profile_rejected_no_provider) :- retractall(called(_)),config(B),
 S=_{name:danger,description:"test",capability:tool(danger),effect:write,arguments:_{type:object},result:_{type:object}},
 put_dict(_{tools:[tool(S,plunit_agentprolog_ask_profile:never)],capabilities:[model(openai_compatible),tool(danger)]},B,C),
 run(C,"/ask review explain",error(_)),assertion(\+called(_)).
never(_,_) :- throw(error(should_not_execute,_)).
test(cancel_before_dispatch) :- retractall(called(_)),config(C),rlm_completion:rlm_cancellation_token(T),
 rlm_completion:rlm_cancel(T),
 setup_call_cleanup(assertz(agentprolog_session:run_token(ask_profile_test,T)),
 catch(agentprolog_session:native_execute(C,"/ask review explain",ask_profile_test,_),E,true),
 retractall(agentprolog_session:run_token(ask_profile_test,_))),
 assertion(nonvar(E)),assertion(\+called(_)).
test(alias_validation) :- assertion(valid_ask_profiles([review-reader])),
 assertion(\+valid_ask_profiles([review-reader,review-other])),
 assertion(\+valid_ask_profiles([review-"reader"])),assertion(\+valid_ask_profiles([('bad/name')-reader])).
:- end_tests(agentprolog_ask_profile).
