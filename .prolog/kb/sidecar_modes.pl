:- module(sidecar_modes, [mode_inherits_runtime_options/2,
                          mode_grants_context_operations/1,
                          mode_has_rlm_capability/2]).

% Verified by prolog/agentprolog_dsh_sidecar_test.pl and the
% sidecar-mode-options flake check.
mode_inherits_runtime_options('symbolic-recursive',
                              [provider, provider_name, cancel_token, session_id]).

% Every mode runs through the managed conversation runtime whose prompt
% exposes the cold-history context handle; the root capability set must grant
% the context operations or a model plan using context(search/slice/peek) is
% rejected as capability_denied. Direct stays non-symbolic (no rlm capability).
mode_grants_context_operations(Mode) :-
    member(Mode, ["direct", "direct-rlm", "symbolic", "symbolic-recursive"]).
mode_has_rlm_capability("direct", false).
mode_has_rlm_capability("direct-rlm", true).
mode_has_rlm_capability("symbolic", true).
mode_has_rlm_capability("symbolic-recursive", true).
