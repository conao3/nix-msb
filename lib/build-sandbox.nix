{
  lib,
  coreutils,
  dockerTools,
  jq,
  microsandbox,
  runCommand,
  writeShellApplication,
  writeText,
}:

{
  name,
  contents ? null,
  image ? null,
  config ? { },
}:

let
  validated = import ./validate.nix {
    inherit
      lib
      name
      image
      contents
      config
      ;
  };
  defaultCmd = config.cmd or [ "/bin/sh" ];
  net = config.net or null;
  cpus =
    if !(config ? cpus) then
      null
    else if builtins.isInt config.cpus then
      config.cpus
    else
      lib.toIntBase10 config.cpus;
  envNames = builtins.attrNames (config.env or { });

  imageConfig = {
    Cmd = defaultCmd;
  }
  // lib.optionalAttrs (config ? env) {
    Env = lib.mapAttrsToList (k: v: "${k}=${v}") config.env;
  }
  // lib.optionalAttrs (config ? user) { User = config.user; }
  // lib.optionalAttrs (config ? workdir) { WorkingDir = config.workdir; };

  effectiveImage =
    if image != null then
      if lib.isDerivation image then
        image
      else
        runCommand "${name}-image.tar" { archive = image; } ''
          cp -- "$archive" "$out"
        ''
    else
      dockerTools.buildLayeredImage {
        name = lib.toLower name;
        inherit contents;
        tag = "latest";
        config = imageConfig;
      };

  # Read the archive's default command at build time, not at Nix evaluation.
  commandJson =
    if config ? cmd || image == null then
      writeText "${name}-command.json" (builtins.toJSON defaultCmd)
    else
      runCommand "${name}-command.json"
        {
          nativeBuildInputs = [ jq ];
          archive = effectiveImage;
        }
        ''
          set -euo pipefail
          work=$(mktemp -d)
          trap 'rm -rf -- "$work"' EXIT
          tar -xf "$archive" -C "$work"
          cfg=$(jq -er '.[0].Config | select(type == "string" and length > 0)' "$work/manifest.json")
          jq -e '
            def argv:
              if . == null then []
              elif type == "array" and all(.[]; type == "string" and index("\u0000") == null) then .
              else error("image Entrypoint and Cmd must be arrays of strings without NUL")
              end;
            ((.config.Entrypoint | argv) + (.config.Cmd | argv))
            | if length == 0 then ["/bin/sh"]
              elif .[0] == "" then error("image executable must not be empty")
              else .
              end
          ' "$work/$cfg" > "$out"
        '';

  commandArgs = runCommand "${name}-command-args" { nativeBuildInputs = [ jq ]; } ''
    jq -j '
      .[]
      | if index("\u0000") != null then error("command argument contains NUL")
        else ., "\u0000"
        end
    ' ${commandJson} > "$out"
  '';

  rootfs =
    runCommand "${name}-rootfs"
      {
        nativeBuildInputs = [ jq ];
        archive = effectiveImage;
      }
      ''
        set -euo pipefail
        mkdir -p "$out"
        work=$(mktemp -d)
        trap 'rm -rf -- "$work"' EXIT
        tar -xf "$archive" -C "$work"
        jq -e '
          .[0].Layers
          | if type == "array" and all(.[]; type == "string" and length > 0 and index("\u0000") == null)
            then .
            else error("image manifest must list layer paths")
            end
        ' "$work/manifest.json" > "$work/layers.json"
        jq -j '.[] | ., "\u0000"' "$work/layers.json" > "$work/layers"

        while IFS= read -r -d "" layer; do
          # Delay applying directory modes until all members are extracted, then
          # make directories writable so a later layer can add files to them.
          tar --extract --file "$work/$layer" --directory "$out" \
            --delay-directory-restore --no-overwrite-dir --no-same-owner
          find "$out" -type d ! -perm -u+w -exec chmod u+w -- {} +
        done < "$work/layers"

        mkdir -p "$out/etc"
        if [ ! -e "$out/etc/passwd" ] && [ ! -L "$out/etc/passwd" ]; then
          echo 'root:x:0:0:root:/root:/bin/sh' > "$out/etc/passwd"
        fi
        if [ ! -e "$out/etc/group" ] && [ ! -L "$out/etc/group" ]; then
          echo 'root:x:0:' > "$out/etc/group"
        fi
        if [ ! -e "$out/etc/os-release" ] && [ ! -L "$out/etc/os-release" ]; then
          printf '%s\n' ${lib.escapeShellArg "NAME=\"${name}\""} ID=nix-msb > "$out/etc/os-release"
        fi
      '';

  flags = [
    "--pull"
    "never"
  ]
  ++ lib.optional (net == "none") "--no-net"
  ++ lib.optionals (cpus != null) [
    "--cpus"
    (toString cpus)
  ]
  ++ lib.optionals (config ? memory) [
    "--memory"
    config.memory
  ]
  ++ lib.optionals (config ? user) [
    "--user"
    config.user
  ]
  ++ lib.optionals (config ? workdir) [
    "--workdir"
    config.workdir
  ]
  ++ lib.concatMap (port: [
    "--port"
    port
  ]) (config.ports or [ ])
  ++ lib.concatMap (key: [
    "--env"
    "${key}=${config.env.${key}}"
  ]) envNames;

  launch = writeShellApplication {
    name = "${name}-launch";
    runtimeInputs = [
      coreutils
      microsandbox
    ];
    text = ''
      rootfs=${rootfs}
      commandArgs=${commandArgs}
      tmpTemplate=${lib.escapeShellArg "msb-${name}-XXXXXX"}
      runFlags=(${lib.escapeShellArgs flags})
    ''
    + builtins.readFile ./launch.sh;
  };

  inspection = writeText "${name}-inspection.json" (
    builtins.toJSON {
      inherit
        name
        net
        cpus
        envNames
        ;
      source = if image == null then "contents" else "image";
      memory = config.memory or null;
      ports = config.ports or [ ];
      user = config.user or null;
      workdir = config.workdir or null;
    }
  );

  inspect = writeShellApplication {
    name = "${name}-inspect";
    runtimeInputs = [ jq ];
    text = ''
      if [ "$#" -ne 0 ]; then
        echo "usage: ${name}-inspect" >&2
        exit 2
      fi
      jq --slurpfile cmd ${commandJson} '. + {cmd: $cmd[0]}' ${inspection}
    '';
  };

  sandboxfile = runCommand "${name}-sandboxfile" { } ''
    cat > "$out" <<'EOF'
    # Sandboxfile for ${name}
    # Generated by nix-msb. Schema rendering is not yet implemented.
    # Use ${name}-launch instead for now.
    EOF
  '';
in
assert validated;
{
  inherit
    rootfs
    launch
    inspect
    sandboxfile
    ;
  image = effectiveImage;
}
