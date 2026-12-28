:- module(psl_default_skills,
          [ psl_default_skills/1,
            psl_default_skill_body/2,
            psl_default_skill_names/1,
            psl_default_skill_roots/2
          ]).

/** <module> Default skills for the prolog-rlm-tools pack

These small skill units describe the tools exposed by this package:
workspace file editing (`file_read`, `file_write`, `diff`, `diff_apply`)
and the Forgejo and GitHub API tools. Each body names the tools it covers
so the prompt compiler can select the relevant unit for a task.

The bodies mirror `skills/default/<name>/SKILL.md`; the files are the
canonical catalog source loaded by `rlm_skill:skill_catalog_load/3`, and
this module is the generated-ready Prolog view of the same units.

The skill/3 triples returned by psl_default_skills/1 are the lightweight
local view only. The canonical path is psl_default_skill_roots/2 ->
rlm_skill:skill_catalog_load/3 -> skill_catalog_prompt_units/3.
Do not feed these triples to skill_prompt_unit/3.
*/

:- use_module(library(lists)).

psl_default_skill_fact_(file_edits,
                        "Edit workspace files with file_read, file_write, diff, and diff_apply tools.",
                        "Tools: `file_read`, `file_write`, `diff`, `diff_apply`.\nRead before writing. Prefer exact small replacements; use `diff_apply` for patches.\n").

psl_default_skill_fact_(forgejo_api,
                        "Use the forgejo api tool for git.starintel.actor issues and pull requests.",
                        "Tools: forgejo api.\nRead and update issues and pull requests; push with git, merge with `tea pr merge` after checks pass.\n").

psl_default_skill_fact_(github_api,
                        "Use the github api tool for github.com issues and pull requests.",
                        "Tools: github api.\nRead and update issues and pull requests; push with git, merge with `gh pr merge` after checks pass.\n").

psl_default_skill_name_(Name) :-
    member(Name, [file_edits, forgejo_api, github_api]).

psl_default_skill_unit(Name, skill(Name, Description, Body)) :-
    psl_default_skill_fact_(Name, Description, Body).

psl_default_skills(Skills) :-
    findall(Name, psl_default_skill_name_(Name), Names),
    Names = [file_edits, forgejo_api, github_api],
    maplist(psl_default_skill_unit, Names, Skills),
    maplist(ground, Skills),
    length(Skills, 3).

psl_default_skill_body(Name0, Body) :-
    skill_name_atom_(Name0, Name),
    psl_default_skill_fact_(Name, _, Body).

psl_default_skill_names(Names) :-
    Names = [file_edits, forgejo_api, github_api].

skill_name_atom_(Name, Name) :- atom(Name), !.
skill_name_atom_(Name0, Name) :- string(Name0), !,
    atom_string(Name, Name0).

%% psl_default_skill_roots(-Roots, -Root)
%
% Canonical on-disk skill packages under <RepoRoot>/skills/default.
% The skill/3 triples above are the lightweight local view only; the
% canonical path is psl_default_skill_roots/2 ->
% rlm_skill:skill_catalog_load/3 -> skill_catalog_prompt_units/3.
% Do not feed these triples to skill_prompt_unit/3.

psl_default_skill_roots(Roots, Root) :-
    source_file(psl_default_skill_roots(_,_), Source),
    file_directory_name(Source, PrologDir),
    file_directory_name(PrologDir, RepoRoot),
    directory_file_path(RepoRoot, 'skills/default', Root),
    once(exists_directory(Root)),
    Roots = [skill_root(psl_default_skills, Root)].
