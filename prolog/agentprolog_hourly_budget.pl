:- module(agentprolog_hourly_budget,
          [ hourly_window_init/3,
            hourly_window_spend/4,
            hourly_window_wait_seconds/4
          ]).

/** <module> Rolling hourly spend window (park-and-wait, never fail).

   TODO(upstream): promote to prolog-rlm. The rate limit belongs in the
   runtime budget layer (`budget_ceiling` / `rlm_context_budget`), not
   here: `budget_ceiling` should gain `max_cost_usd_per_window` semantics,
   and on window exhaustion the direct loop must PARK the resumable run
   (`rlm_direct_resume`) and sleep until the window slides instead of
   failing. Likewise a provider 402/429 (low balance / rate limit) should
   park with backoff honoring Retry-After, not error out. Until upstream
   lands that, this module is the local specification pure enough to move
   verbatim: an operator/session hook consults it before each model call.
   AgentProlog must not fork a second scheduler.

   Operator option (proposed): budget_window(_{usd_per_hour:2.0, window_seconds:3600})
   - on cap hit: wait_seconds > 0 -> park run, sleep, resume (no failure)
   - on 402/429 low balance: park, backoff, resume on success
   - spend is REPORTED cost (provider-priced), same caveat as max_cost_usd
*/

%!  hourly_window_init(+SpendPerHourUSD, +WindowSeconds, -State) is det.
hourly_window_init(LimitUSD, WindowSeconds, window{limit:LimitUSD, window_seconds:WindowSeconds, entries:[]}) :-
    number(LimitUSD), LimitUSD > 0,
    number(WindowSeconds), WindowSeconds > 0.

%!  hourly_window_spend(+State, +AmountUSD, +Now, -NewState) is det.
%   Record spend at Now, dropping entries outside the window.
hourly_window_spend(State, AmountUSD, Now, NewState) :-
    number(AmountUSD), AmountUSD >= 0,
    prune(State, Now, Pruned),
    append(Pruned.entries, [Now-AmountUSD], Entries),
    NewState = Pruned.put(entries, Entries).

%!  hourly_window_wait_seconds(+State, +AmountUSD, +Now, -WaitSeconds) is det.
%   0 if AmountUSD fits now; else seconds until enough old entries expire.
hourly_window_wait_seconds(State, AmountUSD, Now, WaitSeconds) :-
    prune(State, Now, Pruned),
    sum_amounts(Pruned.entries, Spent),
    (   Spent + AmountUSD =< Pruned.limit
    ->  WaitSeconds = 0
    ;   release_time(Pruned.entries, Pruned.limit, AmountUSD, Pruned.window_seconds, Spent, 0, ReleaseAt),
        WaitSeconds is max(0, ReleaseAt - Now)
    ).

prune(State, Now, Pruned) :-
    Window = State.window_seconds,
    include(in_window(Now, Window), State.entries, Kept),
    Pruned = State.put(entries, Kept).

in_window(Now, Window, T-_) :- Now - T < Window.

sum_amounts([], 0).
sum_amounts([_-A|Rest], Sum) :- sum_amounts(Rest, RestSum), Sum is RestSum + A.

% Earliest T+Window such that expiring entries up to there frees enough room.
% Spent0 includes A for the head entry already (caller passed total);
% walk cumulative: after expiring entries up to T, remaining = Spent - expired.
release_time([], _, _, _, _, _, 0) :- !.
release_time([T-A|Rest], Limit, AmountUSD, Window, SpentTotal, Expired0, ReleaseAt) :-
    Expired1 is Expired0 + A,
    Remaining is SpentTotal - Expired1,
    (   Remaining + AmountUSD =< Limit
    ->  ReleaseAt is T + Window
    ;   release_time(Rest, Limit, AmountUSD, Window, SpentTotal, Expired1, ReleaseAt)
    ).
