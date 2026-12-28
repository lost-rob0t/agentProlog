{
  description = "AgentProlog: Prolog-RLM coding-agent layer as a DeepSeek Harness plugin";

  inputs = {
    # Shared with prolog-rlm's lock so both flakes build from one nixpkgs.
    nixpkgs.url = "github:NixOS/nixpkgs/bfc1b8a4574108ceef22f02bafcf6611380c100d";
    flake-utils.url = "github:numtide/flake-utils";
    # Current reviewed Prolog-RLM head. Every sidecar and check consumes the
    # public `prolog_rlm` pack built by that flake; bump this pin together
    # with the downstream streaming integration and verification evidence.
    prolog-rlm = {
      url = "git+https://git.starintel.actor/nsaspy/prolog-rlm?rev=39f21e6f8f841fbcb6f4ee2c4b4cc557cbe12ac3";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, prolog-rlm }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        swiProlog = pkgs.swi-prolog;
        prologRlm = prolog-rlm.packages.${system}.prolog-rlm;
        prologRlmPack = "${prologRlm}/share/swi-prolog/pack";
        prologRlmRev = "39f21e6f8f841fbcb6f4ee2c4b4cc557cbe12ac3";

        # Persistent Prolog sidecar consumed by the DSH plugin as
        # config.command. The wrapper pins both the SWI-Prolog build and the
        # prolog-rlm pack closure, so no host swipl installation is used.
        # The upstream pack includes its skills/core tree because
        # rlm_skill's default catalog resolves relative to its own source
        # location; without it the runtime's operating skills are absent.
        sidecar = pkgs.stdenvNoCC.mkDerivation {
          pname = "agentprolog-sidecar";
          version = "0.1.0";
          src = ./prolog;
          dontBuild = true;
          nativeBuildInputs = [ pkgs.makeWrapper ];
          installPhase = ''
            runHook preInstall
            packRoot="$out/share/swi-prolog/pack"
            mkdir -p "$packRoot/prolog_rlm" "$out/lib/agentprolog" "$out/bin"
            cp -r "${prologRlmPack}/prolog_rlm/." "$packRoot/prolog_rlm/"
            if [ ! -e "$packRoot/prolog_rlm/skills" ]; then
              cp -r "${prolog-rlm}/skills" "$packRoot/prolog_rlm/skills"
            fi
            cp *.pl "$out/lib/agentprolog/"
            makeWrapper ${swiProlog}/bin/swipl "$out/bin/agentprolog-sidecar" \
              --add-flags "-q" \
              --add-flags "-s $out/lib/agentprolog/agentprolog_dsh_sidecar.pl" \
              --add-flags "--" \
              --add-flags "stdio" \
              --prefix SWIPL_PACK_PATH : "$packRoot"
            runHook postInstall
          '';
          passthru = {
            prologRlmRev = prologRlmRev;
            swiPrologVersion = swiProlog.version;
          };
        };
      in
      {
        packages.agentprolog-sidecar = sidecar;
        packages.default = sidecar;

        apps.sidecar = {
          type = "app";
          program = "${sidecar}/bin/agentprolog-sidecar";
        };
        apps.default = self.apps.${system}.sidecar;

        devShells.default = pkgs.mkShell {
          packages = [ swiProlog prologRlm sidecar pkgs.nodejs_24 pkgs.pnpm pkgs.git ];
          SWIPL_PACK_PATH = prologRlmPack;
          AGENTPROLOG_SIDECAR = "${sidecar}/bin/agentprolog-sidecar";
          shellHook = ''
            echo "agentprolog devshell: node $(node --version), pnpm $(pnpm --version), swipl $(swipl --version 2>&1 | cut -d' ' -f1), sidecar $(command -v agentprolog-sidecar)"
          '';
        };

        checks = {
          # Pinned prolog-rlm pack loads and reports ready through the public
          # facade, mirroring upstream's own packaged-library-load check.
          prolog-rlm-pack-load = pkgs.runCommand "prolog-rlm-pack-load" {
            nativeBuildInputs = [ swiProlog ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            cd "$TMPDIR"
            SWIPL_PACK_PATH="${prologRlmPack}" swipl -q -g "use_module(library(rlm)),rlm:rlm_ready,rlm_skill:skill_default_catalog(ok(C)),rlm_skill:skill_catalog_skills(C,[_|_]),halt"
            touch "$out"
          '';

          # The packaged sidecar answers a keyless runtime.describe frame over
          # its real NDJSON stdio transport.
          sidecar-protocol-smoke = pkgs.runCommand "sidecar-protocol-smoke" {
            nativeBuildInputs = [ sidecar ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            cd "$TMPDIR"
            printf '%s\n' '{"version":1,"request_id":"smoke-1","session_id":"smoke","operation":"runtime.describe","payload":{}}' \
              | agentprolog-sidecar 2>/dev/null | grep -F '"protocol_version":1'
            touch "$out"
          '';

          # Mode validation and unknown-session failure paths stay fail-closed
          # through the real sidecar.
          sidecar-mode-validation = pkgs.runCommand "sidecar-mode-validation" {
            nativeBuildInputs = [ sidecar pkgs.jq ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            cd "$TMPDIR"
            {
              printf '%s\n' '{"version":1,"request_id":"m1","session_id":"s","operation":"session.mode","payload":{"mode":"bogus"}}'
              printf '%s\n' '{"version":1,"request_id":"m2","session_id":"ghost","operation":"session.mode","payload":{"mode":"symbolic"}}'
            } | agentprolog-sidecar 2>/dev/null > replies.ndjson
            grep -F '"request_id":"m1"' replies.ndjson | grep -F '"status":"error"' | grep -F 'invalid_mode' >/dev/null
            grep -F '"request_id":"m2"' replies.ndjson | grep -F '"status":"error"' | grep -F 'session_not_found' >/dev/null
            touch "$out"
          '';

          # Guard the sidecar's mode-specific options against dropping the
          # shared provider, session identity, or cancellation token.
          sidecar-mode-options = pkgs.runCommand "sidecar-mode-options" {
            nativeBuildInputs = [ swiProlog ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            cd ${./prolog}
            SWIPL_PACK_PATH="${prologRlmPack}" \
              swipl -q -s agentprolog_dsh_sidecar_test.pl \
                -g run_tests -t halt
            touch "$out"
          '';
        };
      });
}
