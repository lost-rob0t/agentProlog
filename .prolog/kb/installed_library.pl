% Installed SWI library use of the pinned prolog-rlm dependency.
runtime_library_entrypoint(prolog_rlm, 'use_module(library(rlm))').
runtime_library_nix_install(swi_prolog_extra_packs, 'extraPacks copies prolog_rlm into swi-prolog lib/swipl/extra-pack').
runtime_library_standard_location(swipl, 'lib/swipl/extra-pack/prolog_rlm').
runtime_library_no_env_var('plain swipl resolves library(rlm) without SWIPL_PACK_PATH when installed in extra-pack').
agentprolog_modules_location('checkout prolog/ loaded with -p library=; not published as an SWI pack').
installed_library_check(nix, runtime_load, 'plain swipl + standard extra-pack, no env var').
installed_library_check(nix, agentprolog_modules_load, 'plain swipl resolves upstream lib and checkout agentprolog modules').
installed_library_check(nix, session_host_usage, 'installed wrapper uses plain swipl and checkout prolog/ library path').
installed_library_check(script, source_mode, 'bash scripts/check.sh /path/to/pinned/prolog-rlm').
installed_library_check(script, installed_mode, 'bash scripts/check.sh --installed').
installed_library_mode_constraint(installed, preflight_library_rlm, rlm_ready).
installed_library_mode_constraint(installed, skips_native_fixture, 'native.runtime.js requires upstream source checkout').
installed_library_mode_constraint(source, verifies_flake_pin_head, true).
installed_library_test_mode(env, PROLOG_RLM_SOURCE, 'source checkout -p library mode').
installed_library_test_mode(default, plain_swipl, 'standard installed pack, no environment variable').
installed_library_acceptance_evidence(installed, runtime_commit, null).
