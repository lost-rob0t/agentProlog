:- module(agentprolog_ask_profile,[ask_profile_binding/3,ask_profile_execute/6,valid_ask_profiles/1]).
/** Explicit trusted aliases to supervised read-only LLM profiles.
    This is not symbolic expert fallback. No alias is inferred from a question. */
:- use_module(library(option)).
:- use_module('./agentprolog_army').
:- use_module('./agentprolog_config',[valid_ask_profiles/1]).


ask_profile_binding(Config,Name,Binding) :-
    option(ask_profiles(Pairs),Config.runtime_options,[]),
    (valid_ask_profiles(Pairs)
     -> (memberchk(Name-Profile,Pairs)
         -> atom_concat(expert_,Name,Tool),
            (member(tool(S,_),Config.tools),S.name==Tool
             -> Binding=error(_{kind:ambiguous_expert_alias,phase:tool})
             ; Binding=profile(Profile))
         ; Binding=none)
     ; Binding=error(_{kind:invalid_expert_aliases,phase:tool})).

ask_profile_execute(Config,Run,Name,Profile,Question,Outcome) :-
    % Recheck the trusted binding at the execution boundary; callers cannot
    % substitute a profile, bypass symbolic collisions or rely on fallback.
    ask_profile_binding(Config,Name,Binding),
    (Binding==profile(Profile)
     -> army_execute(Config,Run,[Profile],Question,Outcome)
     ; Outcome=error(_{kind:invalid_expert_profile_binding,phase:tool})).
