#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  cat >&2 <<'USAGE'
Usage: bash scripts/check.sh /path/to/pinned/prolog-rlm
       bash scripts/check.sh --installed
USAGE
}

mode=source
runtime=
if (($# > 0)) && [[ "$1" == --installed ]]; then
  mode=installed
  shift
  (($# == 0)) || { usage; exit 2; }
elif (($# > 0)) && [[ "$1" == --help ]]; then
  usage
  exit 0
else
  runtime="${1:-${PROLOG_RLM_SOURCE:-}}"
  test -n "$runtime" || { usage; exit 2; }
fi

tutorial_args=()
swipl_args=()
if [[ "$mode" == source ]]; then
  export PROLOG_RLM_SOURCE="$runtime"
  expected=$(sed -n 's/.*github:lost-rob0t\/prolog-rlm\/\([0-9a-f]\{40\}\).*/\1/p' flake.nix)
  test "$(git -C "$runtime" rev-parse HEAD)" = "$expected"
  tutorial_args=(--runtime-lib "$runtime/prolog")
  swipl_args=(-p "library=$runtime/prolog")
else
  unset PROLOG_RLM_SOURCE
  swipl -q -g 'use_module(library(rlm)),rlm:rlm_ready,halt'
fi

python3 -B scripts/check-docs.py
python3 -B -m unittest discover -s test -p 'test_documentation.py'
python3 -B scripts/check-tutorial.py "${tutorial_args[@]}"
swipl -q "${swipl_args[@]}" \
  -s test/agentprolog_config_test.pl \
  -s test/agentprolog_rlm_config_test.pl \
  -s test/agentprolog_agents_test.pl \
  -s test/agentprolog_skills_test.pl \
  -s test/agentprolog_check_tool_test.pl \
  -s test/documented_configs_test.pl \
  -s test/agentprolog_session_test.pl \
  -s test/agentprolog_workspace_tools_test.pl -g 'run_tests,halt'
for package in deepseek-harness zara-profile conversation-ui; do
  (cd "packages/$package"; node --test test/*.test.js)
done
if [[ "$mode" == source ]]; then
  (cd packages/conversation-ui; node --test test/generic.runtime.js test/native.runtime.js)
else
  echo 'Installed-library mode: running generic.runtime.js; native.runtime.js requires the pinned upstream source fixture.'
  (cd packages/conversation-ui; node --test test/generic.runtime.js)
fi
git diff --check
