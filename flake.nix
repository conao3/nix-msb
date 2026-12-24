{
  description = "Nix tooling for running OCI images inside microsandbox microVMs";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
      pkgsFor =
        system:
        import nixpkgs {
          inherit system;
          overlays = [ self.overlays.default ];
        };
    in
    {
      overlays.default = final: prev: {
        microsandbox = prev.microsandbox or (final.callPackage ./pkgs/microsandbox.nix { });
        microsandboxTools = final.callPackage ./lib { };
      };

      legacyPackages = forAllSystems pkgsFor;

      packages = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
          example = pkgs.microsandboxTools.buildSandbox {
            name = "nix-msb-example";
            contents = [ pkgs.busybox ];
            config = {
              cmd = [
                "/bin/sh"
                "-c"
                "echo 'hello from nix-msb' && uname -a"
              ];
              net = "none";
            };
          };
        in
        {
          microsandbox = pkgs.microsandbox;
          example-rootfs = example.rootfs;
          example-image = example.image;
          example-launch = example.launch;
          example-inspect = example.inspect;
          default = example.launch;
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
        in
        import ./tests { inherit pkgs; }
        // {
          microsandbox = pkgs.microsandbox;
          example-rootfs = self.packages.${system}.example-rootfs;
          example-inspect = self.packages.${system}.example-inspect;

          overlay-precedence =
            let
              sentinel = pkgs.hello;
              overlaid = self.overlays.default pkgs { microsandbox = sentinel; };
              fallback = self.overlays.default pkgs { };
            in
            assert overlaid.microsandbox == sentinel;
            assert fallback.microsandbox.pname == "microsandbox";
            pkgs.runCommand "nix-msb-overlay-precedence" { } "touch $out";

          shellcheck =
            pkgs.runCommand "nix-msb-shellcheck"
              {
                nativeBuildInputs = [ pkgs.shellcheck ];
              }
              ''
                set -euo pipefail
                shellcheck ${self}/pkgs/update.sh
                {
                  printf '%s\n' \
                    '#!/usr/bin/env bash' \
                    'set -euo pipefail' \
                    'rootfs=/nix/store/rootfs' \
                    'commandArgs=/nix/store/command-args' \
                    'tmpTemplate=msb-test-XXXXXX' \
                    'runFlags=(--pull never)'
                  cat ${self}/lib/launch.sh
                } > launch-wrapped.sh
                shellcheck launch-wrapped.sh
                touch "$out"
              '';

          no-forbidden-chars =
            pkgs.runCommand "nix-msb-no-forbidden-chars"
              {
                nativeBuildInputs = [ pkgs.python3 ];
                src = self;
              }
              ''
                python3 - <<'PY'
                import os
                import sys
                from pathlib import Path

                FORBIDDEN = {
                    "\u00b7": "U+00B7 (middle dot)",
                    "\u30fb": "U+30FB (katakana middle dot)",
                    "\u2014": "U+2014 (em dash)",
                }
                BINARY_SUFFIXES = {
                    ".png",
                    ".jpg",
                    ".jpeg",
                    ".gif",
                    ".ico",
                    ".webp",
                    ".tar",
                    ".gz",
                    ".zst",
                }

                root = Path(os.environ["src"])
                violations = []
                for path in sorted(root.rglob("*")):
                    if not path.is_file() or path.suffix.lower() in BINARY_SUFFIXES:
                        continue
                    rel = path.relative_to(root)
                    text = path.read_text(encoding="utf-8")
                    for lineno, line in enumerate(text.splitlines(), 1):
                        for ch, label in FORBIDDEN.items():
                            if ch in line:
                                violations.append(f"{rel}:{lineno}: forbidden character {label}")

                if violations:
                    print("\n".join(violations), file=sys.stderr)
                    sys.exit(1)
                PY
                touch "$out"
              '';
        }
      );

      devShells = forAllSystems (
        system:
        let
          pkgs = pkgsFor system;
        in
        {
          default = pkgs.mkShell {
            packages = [
              pkgs.curl
              pkgs.gh
              pkgs.jq
              pkgs.nixfmt
              pkgs.python3
              pkgs.shellcheck
            ];
          };
        }
      );

      formatter = forAllSystems (system: (pkgsFor system).nixfmt);
    };
}
