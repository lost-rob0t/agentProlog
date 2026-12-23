:- module(hourly_budget_test, []).
:- use_module('../prolog/agentprolog_hourly_budget').
:- use_module(library(plunit)).

:- begin_tests(hourly_budget).

test(fits_now) :-
    hourly_window_init(2.0, 3600, S0),
    hourly_window_spend(S0, 1.5, 1000, S1),
    hourly_window_wait_seconds(S1, 0.4, 1000, W), W =:= 0.

test(waits_for_oldest_to_expire) :-
    hourly_window_init(2.0, 3600, S0),
    hourly_window_spend(S0, 1.5, 1000, S1),
    hourly_window_spend(S1, 0.5, 2000, S2),
    hourly_window_wait_seconds(S2, 0.5, 2000, W),
    % 1000+3600=4600 releases 1.5 -> wait 2600
    W =:= 2600.

test(old_entries_pruned) :-
    hourly_window_init(2.0, 3600, S0),
    hourly_window_spend(S0, 1.9, 0, S1),
    hourly_window_wait_seconds(S1, 1.9, 4000, W), W =:= 0.

test(waits_do_not_fail) :-
    hourly_window_init(2.0, 3600, S0),
    hourly_window_spend(S0, 2.0, 500, S1),
    hourly_window_wait_seconds(S1, 0.01, 500, W), W =:= 3600.

:- end_tests(hourly_budget).
