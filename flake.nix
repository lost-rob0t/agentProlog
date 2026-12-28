{
  description = "AgentProlog standalone coding-agent product";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    prolog-rlm = {
      # Zara runtime profile integration pins the merged upstream
      # prolog-rlm#448 main commit; AgentProlog remains downstream and must
      # not fork or redefine the generic runtime ABI.
      url = "github:lost-rob0t/prolog-rlm/fa03bb5b48c858b16ec6061d5b49804ee6f29070";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, flake-utils, prolog-rlm }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };
        upstream = prolog-rlm.packages.${system}.default;
        upstreamSwipl = "${upstream}/bin/prolog-rlm-swipl";
        prologRlmPack = "${upstream}/share/swi-prolog/pack";
        agentProlog = pkgs.writeShellApplication {
          name = "agentProlog";
          runtimeInputs = [ upstream ];
          text = ''
            exec ${upstreamSwipl} -q -g "use_module(library(rlm)),writeln('AgentProlog runtime ready'),halt" -- "$@"
          '';
        };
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
            makeWrapper ${pkgs.swi-prolog}/bin/swipl "$out/bin/agentprolog-sidecar" \
              --add-flags "-q" \
              --add-flags "-s $out/lib/agentprolog/agentprolog_dsh_sidecar.pl" \
              --add-flags "--" \
              --add-flags "stdio" \
              --prefix SWIPL_PACK_PATH : "$packRoot"
            runHook postInstall
          '';
        };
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
        packages.agentprolog-sidecar = sidecar;
        packages.default = agentProlog;

        apps.agentProlog = flake-utils.lib.mkApp { drv = agentProlog; };
        apps.zara-runtime = flake-utils.lib.mkApp { drv = agentPrologZaraRuntime; };
        apps.sidecar = flake-utils.lib.mkApp { drv = sidecar; };
        apps.default = self.apps.${system}.agentProlog;

        devShells.default = pkgs.mkShell {
          packages = [ upstream ];
        };

        checks.runtime-load = pkgs.runCommand "agentprolog-runtime-load" {
          nativeBuildInputs = [ upstream ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          cd "$TMPDIR"
          ${upstreamSwipl} -q -g "use_module(library(rlm)),halt"
          touch "$out"
        '';

        checks.default-app = pkgs.runCommand "agentprolog-default-app" {
          nativeBuildInputs = [ agentProlog ];
        } ''
          agentProlog | grep -F "AgentProlog runtime ready"
          touch "$out"
        '';

        checks.zara-runtime-profile = pkgs.runCommand "agentprolog-zara-runtime-profile" {
          nativeBuildInputs = [ upstream agentPrologZaraRuntime ];
        } ''
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          prolog-rlm-swipl -q -g "use_module(library(rlm_zara_runtime)),rlm_zara_runtime:zara_runtime_set_profiles([agentprolog]),rlm_zara_runtime:zara_runtime_descriptor(D),get_dict(id,D,\"prolog-rlm\"),get_dict(profiles,D,[\"agentprolog\"]),halt"
          agentprolog-zara-runtime --help 2>&1 | grep -F "Usage: prolog-rlm-zara"
          touch "$out"
        '';
      });
}
