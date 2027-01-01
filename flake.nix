{
  description = "AgentProlog standalone coding-agent product";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    prolog-rlm = {
      # Pinned runtime with the upstream trusted configuration-package API (rlm_config).
      url = "github:lost-rob0t/prolog-rlm/c54fcfd2bebf1dca9a1eb95fc3afad25feed8f57";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, prolog-rlm }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        upstream = prolog-rlm.packages.${system}.default;
        # Install the pinned upstream pack into SWI-Prolog's standard
        # extra-pack directory so plain swipl resolves library(rlm) without
        # SWIPL_PACK_PATH.
        swiProlog = pkgs."swi-prolog".override {
          extraPacks = [ "'file://${upstream}/share/swi-prolog/pack/prolog_rlm'" ];
        };
        sessionHost = pkgs.writeShellApplication {
          name = "agentprolog-session";
          runtimeInputs = [ swiProlog ];
          text = ''
            exec swipl -q -p library=${./prolog} -s ${./prolog}/agentprolog_session.pl -- "$@"
          '';
        };
        importSkill = pkgs.writeShellApplication {
          name = "agentprolog-import-skill";
          runtimeInputs = [ swiProlog ];
          text = ''
            exec swipl -q -s ${./prolog}/agentprolog_import_skill.pl -- "$@"
          '';
        };
        agentProlog = pkgs.writeShellApplication {
          name = "agentProlog";
          runtimeInputs = [ pkgs.nodejs_22 sessionHost ];
          text = ''
            export AGENTPROLOG_SESSION=${sessionHost}/bin/agentprolog-session
            exec ${pkgs.nodejs_22}/bin/node ${./packages/conversation-ui/src}/cli.js "$@"
          '';
        };
        conversationUi = agentProlog;
        agentPrologZaraRuntime = pkgs.writeShellApplication {
          name = "agentprolog-zara-runtime";
          runtimeInputs = [ upstream ];
          text = ''
            exec ${upstream}/bin/prolog-rlm-zara --profile agentprolog "$@"
          '';
        };
      in {
        packages.agentProlog = agentProlog;
        packages.agentProlog-zara-runtime = agentPrologZaraRuntime;
        packages.default = agentProlog;
        packages.conversation-ui = conversationUi;
        packages.session-host = sessionHost;
        packages.import-skill = importSkill;

        apps.agentProlog = flake-utils.lib.mkApp { drv = agentProlog; };
        apps.zara-runtime = flake-utils.lib.mkApp { drv = agentPrologZaraRuntime; };
        apps.default = self.apps.${system}.agentProlog;
        apps.conversation = flake-utils.lib.mkApp { drv = conversationUi; };
        apps.import-skill = flake-utils.lib.mkApp { drv = importSkill; };

        devShells.default = pkgs.mkShell {
          packages = [ swiProlog pkgs.nodejs_22 pkgs.python3 importSkill ];
        };

        checks.conversation-cli = pkgs.runCommand "agentprolog-conversation-cli" {
          nativeBuildInputs = [ conversationUi ];
        } ''
          agentProlog --help | grep -F "canonical conversation UI"
          touch "$out"
        '';

        checks.generic-native = pkgs.runCommand "agentprolog-generic-native" {
          nativeBuildInputs = [ swiProlog pkgs.nodejs_22 ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" "$TMPDIR/outside-source"
          cd "$TMPDIR/outside-source"
          swipl -q \
            -s ${self}/test/agentprolog_config_test.pl \
            -s ${self}/test/agentprolog_rlm_config_test.pl \
            -s ${self}/test/agentprolog_agents_test.pl \
            -s ${self}/test/agentprolog_skills_test.pl \
            -s ${self}/test/agentprolog_check_tool_test.pl \
            -s ${self}/test/documented_configs_test.pl \
            -s ${self}/test/agentprolog_session_test.pl \
            -s ${self}/test/agentprolog_workspace_tools_test.pl -g "run_tests,halt"
          touch "$out"
        '';

        checks.native-skill-import = pkgs.runCommand "agentprolog-native-skill-import" {
          nativeBuildInputs = [ importSkill swiProlog ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" "$TMPDIR/outside-source"
          cd "$TMPDIR/outside-source"
          agentprolog-import-skill ${self}/skills/markdown-to-prolog "$TMPDIR/imported.pl"
          swipl -q -p library=${self}/prolog -g "use_module(library(agentprolog_skills)),load_skill_units(['$TMPDIR/imported.pl'],[_]),halt"
          touch "$out"
        '';

        checks.documentation = pkgs.runCommand "agentprolog-org-documentation" {
          nativeBuildInputs = [ swiProlog pkgs.nodejs_22 pkgs.python3 ];
        } ''
          export LANG=C.UTF-8
          export LC_ALL=C.UTF-8
          python3 -B ${self}/scripts/check-docs.py --root ${self}
          python3 -B -m unittest discover -s ${self}/test -p test_documentation.py
          python3 -B ${self}/scripts/check-tutorial.py \
            --swipl ${swiProlog}/bin/swipl --node ${pkgs.nodejs_22}/bin/node
          touch "$out"
        '';

        checks.documented-scripts = pkgs.runCommand "agentprolog-documented-scripts" {
          nativeBuildInputs = [ pkgs.nodejs_22 pkgs.bash ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          node --test ${self}/packages/conversation-ui/test/documented-scripts.test.js
          touch "$out"
        '';

        checks.runtime-load = pkgs.runCommand "agentprolog-runtime-load" {
          nativeBuildInputs = [ swiProlog ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" "$TMPDIR/outside-source"
          cd "$TMPDIR/outside-source"
          swipl -q -g "use_module(library(rlm)),rlm:rlm_ready,halt"
          touch "$out"
        '';

        checks.agentprolog-modules-load = pkgs.runCommand "agentprolog-modules-load" {
          nativeBuildInputs = [ swiProlog ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" "$TMPDIR/outside-source"
          cd "$TMPDIR/outside-source"
          swipl -q -p library=${self}/prolog -g "use_module(library(rlm)),use_module(library(agentprolog_config)),use_module(library(agentprolog_skills)),use_module(library(agentprolog_prompt)),use_module(library(agentprolog_workspace_tools),[workspace_tools/2]),use_module(library(agentprolog_check_tool),[syntax_check_tool/3]),halt"
          touch "$out"
        '';

        checks.session-host-usage = pkgs.runCommand "agentprolog-session-host-usage" {
          nativeBuildInputs = [ sessionHost ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" "$TMPDIR/outside-source"
          cd "$TMPDIR/outside-source"
          set +e
          agentprolog-session >usage.txt 2>&1
          status=$?
          set -e
          test "$status" -eq 2
          grep -F "Usage: agentprolog-session" usage.txt
          touch "$out"
        '';

        checks.default-app = pkgs.runCommand "agentprolog-default-app" {
          nativeBuildInputs = [ agentProlog ];
        } ''
          agentProlog --help | grep -F "canonical conversation UI"
          touch "$out"
        '';

        checks.zara-runtime-profile = pkgs.runCommand "agentprolog-zara-runtime-profile" {
          nativeBuildInputs = [ swiProlog agentPrologZaraRuntime ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          swipl -q -g "use_module(library(rlm_zara_runtime)),rlm_zara_runtime:zara_runtime_set_profiles([agentprolog]),rlm_zara_runtime:zara_runtime_descriptor(D),get_dict(id,D,\"prolog-rlm\"),get_dict(profiles,D,[\"agentprolog\"]),halt"
          agentprolog-zara-runtime --help 2>&1 | grep -F "Usage: prolog-rlm-zara"
          touch "$out"
        '';

        checks.headless-workflow = pkgs.runCommand "agentprolog-headless-workflow" {
          nativeBuildInputs = [ upstream ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          cp -R ${./prolog} ./prolog
          cp -R ${./test} ./test
          chmod -R u+w ./prolog ./test
          ${upstreamSwipl} -q -g "load_files('test/headless_workflow_test.pl',[silent(true)]),run_tests(agentprolog_headless),halt"
          touch "$out"
        '';
      });
}
