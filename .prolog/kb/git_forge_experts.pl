% Durable design and slice plan for the Git expert and Forgejo-first forge
% tool packs. Design doc: docs/wiki/git-and-forge-tools.org; ADR:
% docs/adr/0005-git-forge-experts-tool-packs.org.

ownership(agentprolog, git_forge_experts, 'Product companion SWI modules and rlm_tool_loader packs; prolog-rlm core stays domain-neutral.').
ownership(existing_branch, feat_prolog_rlm_tools_package, 'Reference only: reuse bounded argv/confinement and Forgejo HTTP plumbing; do not merge as-is.').
worktree(agentprolog, '/home/unseen/git/worktrees/agentprolog-feat-git-forge-experts', feat_git_forge_experts, ecaa893f83).
worktree(prolog_rlm_runtime_gap, '/home/unseen/git/worktrees/prolog-rlm-feat-rlm-tool-effect-recovery', feat_rlm_tool_effect_recovery, '86b196f').

expert(git, 'effects: []', 'requires: []', 'fallback: none', child_policy_children, 'Accepts git_classify/1, git_diagnose/1, git_plan/1, git_explain/1; provider-free and read-only.').
expert(forge_provider, 'effects: []', 'requires: []', 'fallback: none', child_policy_never, 'Provider-neutral read-only advisory contract; Forgejo first id forge/forgejo.').
expert_boundary(writes, ordinary_rlm_tool_only, 'No write goal appears in any expert contract; no effectful expert projection.').
expert_boundary(observations, trusted_invocation_context_only, 'Observations and forge configuration come only from Context, never model goal arguments; projected tools use fixed context and fail closed as insufficient_evidence.').

scaffold_module(prolog/psl_git_expert.pl, pure, 'operation/effect/precondition/authority/verification KB plus classify/diagnose/plan/explain API').
scaffold_module(prolog/psl_forge_expert.pl, pure, 'provider-neutral forge ABI, resolution precedence, outcome mapping').
scaffold_module(prolog/psl_forgejo_expert.pl, pure, 'Forgejo provider remote-match and read goal schemas').
scaffold_module(prolog/psl_observations.pl, pure, 'closed observation constructors/normalizers').
scaffold_module(prolog/psl_git_expert_host.pl, host, 'rlm_expert contract registration and thin handler').
scaffold_module(prolog/psl_forge_expert_host.pl, host, 'forge contract registration and delegation adapter').
scaffold_module(prolog/psl_git_config.pl, host_config, 'trusted workspace root, git binary, bounds').
scaffold_module(prolog/psl_git_runtime.pl, host_adapter, 'fixed argv builder, confinement, bounded git process adapter').
scaffold_module(prolog/psl_git_read_tools.pl, host_pack, 'pack psl_git_read category git effect read').
scaffold_module(prolog/psl_git_write_tools.pl, host_pack, 'pack psl_git_write category git write/repository_mutation/network_write').
scaffold_module(prolog/psl_forgejo_config.pl, host_config, 'endpoint id and credential env-name/ref validation').
scaffold_module(prolog/psl_forgejo_client.pl, host_adapter, 'HTTP/auth adapter, bounded JSON, redaction').
scaffold_module(prolog/psl_forgejo_read_tools.pl, host_pack, 'pack psl_forgejo_read category forgejo effect read requires network(forgejo)').
scaffold_module(prolog/psl_forgejo_write_tools.pl, host_pack, 'pack psl_forgejo_write category forgejo effect network_write').
scaffold_module(prolog/psl_bootstrap.pl, host_bootstrap, 'trusted host wiring: config, load packs, register contracts').

slice(s0, 'Git kernel pure KB and golden PlUnit rows, legacy predicate pins', none).
slice(s1, 'Advisory API classify/diagnose/plan/explain with trusted context and self-contained decision refs', s0).
slice(s2, 'Forge ABI and Forgejo pure expert with nested expert_invoke preserving expert_runtime', s0).
slice(s3, 'Expert host contracts and read-only expert_tool_register projection; no write goals in experts', s1).
slice(s3, 'Forge host contract registration', s2).
slice(s4, 'Git read tool pack psl_git_read plus trusted observation collector', none).
slice(s5, 'Git write tool pack psl_git_write with authority/preconditions/postcondition/conflict results', s4).
slice(s6, 'Forgejo read/write tool packs with credential isolation, redaction, exact-head merge, reconciliation', s4).
slice(s7, 'Typed-plan direct/typed_plan/recursive_symbolic integration; no plan-graph Git ops', s3).
slice(s8, 'Write recovery verification with reconcile/cancel hooks and fresh-process crash tests', 'prolog-rlm runtime slice').

runtime_gap(prolog_rlm, rlm_tool_effect_recovery, 'trusted tool_effect_handler with effect_context; static multifile tool_effect_reconcile/4 and tool_effect_cancel/4 keyed by persisted executor key; adapter reconcile/cancel; automatic fresh-process reconciliation without resubmission; preserve /2 binding digests; explicit host resolution remains for indeterminate').
runtime_gap_handoff('/home/unseen/git/worktrees/prolog-rlm-feat-rlm-tool-effect-recovery/.prolog/handoff.pl').
design_doc(docs/wiki/git-and-forge-tools.org).
decision_record(docs/adr/0005-git-forge-experts-tool-packs.org).
