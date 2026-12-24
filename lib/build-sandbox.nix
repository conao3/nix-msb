{
  lib,
  coreutils,
  dockerTools,
  jq,
  microsandbox,
  runCommand,
  writeShellApplication,
  writeText,
  zstd,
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
  # A null option is equivalent to an omitted one.
  settings = lib.filterAttrs (_: value: value != null) config;
  defaultCmd = settings.cmd or [ "/bin/sh" ];
  net = settings.net or null;
  netFlags = {
    none = [ "--no-net" ];
    public = [
      "--net"
      "public"
    ];
    any = [
      "--net"
      "all"
    ];
  };
  extraFlags = settings.extraFlags or [ ];
  cpus =
    if !(settings ? cpus) then
      null
    else if builtins.isInt settings.cpus then
      settings.cpus
    else
      lib.toIntBase10 settings.cpus;
  envNames = builtins.attrNames (settings.env or { });
  platforms =
    microsandbox.meta.platforms or [
      "x86_64-linux"
      "aarch64-linux"
    ];

  imageConfig = {
    Cmd = defaultCmd;
  }
  // lib.optionalAttrs (settings ? env) {
    Env = lib.mapAttrsToList (k: v: "${k}=${v}") settings.env;
  }
  // lib.optionalAttrs (settings ? user) { User = settings.user; }
  // lib.optionalAttrs (settings ? workdir) { WorkingDir = settings.workdir; };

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

  validateManifestJq = ''
    if type != "array" then
      error("image manifest.json must be a JSON array")
    elif length != 1 then
      error("image manifest.json must contain exactly 1 image entry")
    elif (.[0] | type) != "object" then
      error("image manifest entry must be a JSON object")
    elif ((.[0] | has("Config") | not) or (.[0].Config | type != "string" or length == 0 or index("\u0000") != null)) then
      error("image manifest entry is missing a valid Config path")
    elif ((.[0] | has("Layers") | not) or (.[0].Layers | type != "array" or length == 0 or (all(.[]; type == "string" and length > 0 and index("\u0000") == null) | not))) then
      error("image manifest entry is missing valid Layers paths")
    else
      .[0]
    end
  '';

  archiveHelpers = ''
    check_rel_path() {
      local label=$1
      local rel=$2
      if [[ "$rel" == *$'\n'* ]]; then
        echo "microsandboxTools.buildSandbox: unsafe $label path in manifest.json" >&2
        exit 1
      fi
      case "$rel" in
        ""|/*|..|*/..|../*|*/../*)
          echo "microsandboxTools.buildSandbox: unsafe $label path in manifest.json: $rel" >&2
          exit 1
          ;;
      esac
    }

    resolve_archive_member() {
      local label=$1
      local rel=$2
      check_rel_path "$label" "$rel"
      local resolved
      if ! resolved=$(realpath --canonicalize-existing -- "$work/$rel" 2>/dev/null); then
        echo "microsandboxTools.buildSandbox: missing $label in image archive: $rel" >&2
        exit 1
      fi
      case "$resolved" in
        "$work_real"/*) ;;
        *)
          echo "microsandboxTools.buildSandbox: $label escapes archive root: $rel" >&2
          exit 1
          ;;
      esac
      if [ ! -f "$resolved" ]; then
        echo "microsandboxTools.buildSandbox: $label is not a regular file: $rel" >&2
        exit 1
      fi
      printf '%s\n' "$resolved"
    }
  '';

  # Read the archive's default command at build time, not at Nix evaluation.
  commandJson =
    if settings ? cmd || image == null then
      writeText "${name}-command.json" (builtins.toJSON defaultCmd)
    else
      runCommand "${name}-command.json"
        {
          nativeBuildInputs = [
            jq
            zstd
          ];
          archive = effectiveImage;
        }
        (
          ''
            set -euo pipefail
            scratch=$(mktemp -d)
            trap 'chmod -R u+rwx -- "$scratch" 2>/dev/null || true; rm -rf -- "$scratch"' EXIT
            work="$scratch/archive"
            mkdir -p "$work"
            work_real=$(realpath --canonicalize-existing -- "$work")
          ''
          + archiveHelpers
          + ''
            tar -xf "$archive" -C "$work" --no-same-owner --no-overwrite-dir -- manifest.json 2>/dev/null \
              || tar -xf "$archive" -C "$work" --no-same-owner --no-overwrite-dir -- ./manifest.json 2>/dev/null \
              || true
            chmod -R u+rwX -- "$work"
            if [ ! -e "$work/manifest.json" ] && [ ! -L "$work/manifest.json" ]; then
              echo "microsandboxTools.buildSandbox: image archive is missing manifest.json" >&2
              exit 1
            fi
            manifest_path=$(resolve_archive_member "manifest.json" "manifest.json")
            jq -e ${lib.escapeShellArg validateManifestJq} "$manifest_path" > "$scratch/entry.json"
            IFS= read -r -d "" cfg < <(jq -j '.Config, "\u0000"' "$scratch/entry.json")
            check_rel_path "Config" "$cfg"
            tar -xf "$archive" -C "$work" --no-same-owner --no-overwrite-dir --no-wildcards -- "$cfg" 2>/dev/null \
              || tar -xf "$archive" -C "$work" --no-same-owner --no-overwrite-dir --no-wildcards -- "''${cfg#./}" 2>/dev/null \
              || tar -xf "$archive" -C "$work" --no-same-owner --no-overwrite-dir --no-wildcards -- "./''${cfg#./}" 2>/dev/null \
              || true
            chmod -R u+rwX -- "$work"
            cfg_path=$(resolve_archive_member "Config" "$cfg")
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
            ' "$cfg_path" > "$out"
          ''
        );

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
        nativeBuildInputs = [
          jq
          zstd
        ];
        archive = effectiveImage;
        meta = {
          description = "Extracted microsandbox rootfs for ${name}";
          inherit platforms;
        };
      }
      (
        ''
          set -euo pipefail
          mkdir -p "$out"
          out_real=$(realpath --canonicalize-existing -- "$out")
          scratch=$(mktemp -d)
          trap 'chmod -R u+rwx -- "$scratch" 2>/dev/null || true; rm -rf -- "$scratch"' EXIT
          work="$scratch/archive"
          mkdir -p "$work"
          work_real=$(realpath --canonicalize-existing -- "$work")
          stage="$scratch/stage"

          resolve_inside_out() {
            local candidate=$1
            local resolved
            resolved=$(realpath --canonicalize-existing -- "$candidate" 2>/dev/null) || return 1
            case "$resolved" in
              "$out_real"|"$out_real"/*) printf '%s\n' "$resolved" ;;
              *) return 1 ;;
            esac
          }
        ''
        + archiveHelpers
        + ''
          tar -xf "$archive" -C "$work" --no-same-owner --no-overwrite-dir
          chmod -R u+rwX -- "$work"
          if [ ! -e "$work/manifest.json" ] && [ ! -L "$work/manifest.json" ]; then
            echo "microsandboxTools.buildSandbox: image archive is missing manifest.json" >&2
            exit 1
          fi
          manifest_path=$(resolve_archive_member "manifest.json" "manifest.json")
          jq -e ${lib.escapeShellArg validateManifestJq} "$manifest_path" > "$scratch/entry.json"
          IFS= read -r -d "" cfg < <(jq -j '.Config, "\u0000"' "$scratch/entry.json")
          resolve_archive_member "Config" "$cfg" >/dev/null
          jq -j '.Layers[] | ., "\u0000"' "$scratch/entry.json" > "$scratch/layers"

          while IFS= read -r -d "" layer; do
            layer_path=$(resolve_archive_member "layer" "$layer")
            rm -rf -- "$stage"
            mkdir -p -- "$stage"
            tar --extract --file "$layer_path" --directory "$stage" \
              --delay-directory-restore --no-overwrite-dir --no-same-owner \
              --exclude='dev/*' --exclude='./dev/*'
            find "$stage" -type d ! -perm -u+rwx -exec chmod u+rwx -- {} \;
            chmod -R u+rwX -- "$stage"

            while IFS= read -r -d "" opq; do
              rel=''${opq#"$stage/"}
              rel_dir=$(dirname -- "$rel")
              if [ "$rel_dir" = "." ]; then
                target_dir=$out
              else
                target_dir="$out/$rel_dir"
              fi
              if [ ! -L "$target_dir" ] && dir_real=$(resolve_inside_out "$target_dir") && [ -d "$dir_real" ]; then
                find "$dir_real" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
              fi
              rm -f -- "$opq"
            done < <(find "$stage" -name '.wh..wh..opq' -print0)

            find "$stage" -depth -name '.wh..wh.*' -exec rm -rf -- {} +

            while IFS= read -r -d "" wh; do
              rel=''${wh#"$stage/"}
              rel_dir=$(dirname -- "$rel")
              base=$(basename -- "$rel")
              target_name=''${base#.wh.}
              case "$target_name" in
                ""|.|..) ;;
                *)
                  if [ "$rel_dir" = "." ]; then
                    parent_dir=$out
                  else
                    parent_dir="$out/$rel_dir"
                  fi
                  if parent_real=$(resolve_inside_out "$parent_dir") && [ -d "$parent_real" ]; then
                    rm -rf -- "$parent_real/$target_name"
                  fi
                  ;;
              esac
              rm -rf -- "$wh"
            done < <(find "$stage" -depth -name '.wh.*' -print0)

            while IFS= read -r -d "" entry; do
              rel=''${entry#"$stage/"}
              dst="$out/$rel"
              if [ -d "$entry" ] && [ ! -L "$entry" ]; then
                if [ -L "$dst" ] || { [ -e "$dst" ] && [ ! -d "$dst" ]; }; then
                  rm -f -- "$dst"
                fi
              else
                if [ ! -L "$dst" ] && [ -d "$dst" ]; then
                  rm -rf -- "$dst"
                fi
              fi
            done < <(find "$stage" -mindepth 1 -print0)

            tar --create --file - --directory "$stage" . \
              | tar --extract --file - --directory "$out" \
                  --delay-directory-restore --no-overwrite-dir --no-same-owner
            find "$out" -type d ! -perm -u+rwx -exec chmod u+rwx -- {} \;
            chmod -R u+w -- "$out"
          done < "$scratch/layers"

          etc_dir=""
          if [ -L "$out/etc" ]; then
            if resolved_etc=$(resolve_inside_out "$out/etc") && [ -d "$resolved_etc" ]; then
              etc_dir=$resolved_etc
            fi
          elif [ -d "$out/etc" ]; then
            etc_dir="$out/etc"
          elif [ ! -e "$out/etc" ]; then
            mkdir -p -- "$out/etc"
            etc_dir="$out/etc"
          fi

          if [ -n "$etc_dir" ]; then
            if [ ! -e "$etc_dir/passwd" ] && [ ! -L "$etc_dir/passwd" ]; then
              printf '%s\n' \
                'root:x:0:0:root:/root:/bin/sh' \
                'nobody:x:65534:65534:Nobody:/var/empty:/bin/false' \
                > "$etc_dir/passwd"
            fi
            if [ ! -e "$etc_dir/group" ] && [ ! -L "$etc_dir/group" ]; then
              printf '%s\n' \
                'root:x:0:' \
                'nogroup:x:65534:' \
                'nobody:x:65534:' \
                > "$etc_dir/group"
            fi
            if [ ! -e "$etc_dir/os-release" ] && [ ! -L "$etc_dir/os-release" ]; then
              printf '%s\n' ${lib.escapeShellArg "NAME=\"${name}\""} ID=nix-msb > "$etc_dir/os-release"
            fi
          fi

          if [ ! -e "$out/tmp" ] && [ ! -L "$out/tmp" ]; then
            mkdir -p -- "$out/tmp"
          fi
          if [ ! -L "$out/var" ]; then
            if [ ! -e "$out/var" ]; then
              mkdir -p -- "$out/var/empty"
            elif [ -d "$out/var" ] && [ ! -e "$out/var/empty" ] && [ ! -L "$out/var/empty" ]; then
              mkdir -p -- "$out/var/empty"
            fi
          fi
        ''
      );

  flags = [
    "--pull"
    "never"
  ]
  ++ lib.optionals (net != null) netFlags.${net}
  ++ lib.optionals (cpus != null) [
    "--cpus"
    (toString cpus)
  ]
  ++ lib.optionals (settings ? memory) [
    "--memory"
    settings.memory
  ]
  ++ lib.optionals (settings ? user) [
    "--user"
    settings.user
  ]
  ++ lib.optionals (settings ? workdir) [
    "--workdir"
    settings.workdir
  ]
  ++ lib.concatMap (port: [
    "--port"
    port
  ]) (settings.ports or [ ])
  ++ lib.concatMap (key: [
    "--env"
    "${key}=${settings.env.${key}}"
  ]) envNames
  ++ extraFlags;

  launch = writeShellApplication {
    name = "${name}-launch";
    runtimeInputs = [
      coreutils
      microsandbox
    ];
    meta = {
      description = "Launch ${name} inside a microsandbox microVM";
      inherit platforms;
    };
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
        extraFlags
        ;
      source = if image == null then "contents" else "image";
      memory = settings.memory or null;
      ports = settings.ports or [ ];
      user = settings.user or null;
      workdir = settings.workdir or null;
    }
  );

  inspect = writeShellApplication {
    name = "${name}-inspect";
    runtimeInputs = [ jq ];
    meta = {
      description = "Print effective microsandbox configuration for ${name} as JSON";
      inherit platforms;
    };
    text = ''
      if [ "$#" -ne 0 ]; then
        echo "usage: ${name}-inspect" >&2
        exit 2
      fi
      jq --slurpfile cmd ${commandJson} '. + {cmd: $cmd[0]}' ${inspection}
    '';
  };
in
assert validated;
{
  inherit
    rootfs
    launch
    inspect
    ;
  image = effectiveImage;
}
