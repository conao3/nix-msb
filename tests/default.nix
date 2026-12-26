{ pkgs }:

let
  inherit (pkgs) lib;

  stub = pkgs.writeShellScriptBin "msb" ''
    set -euo pipefail
    printf '%s\0' "$@" > "$NIX_MSB_TEST/args"
    rootfs=""
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
      rootfs=$1
      shift
    done
    if [ "$#" -eq 0 ]; then
      echo "stub msb: missing -- separator" >&2
      exit 98
    fi
    shift
    case "$rootfs" in
      /*) ;;
      *)
        echo "stub msb: rootfs is not an absolute path: $rootfs" >&2
        exit 96
        ;;
    esac
    printf '%s\n' "$rootfs" > "$NIX_MSB_TEST/rootfs"
    test "$(stat -c %a "$(dirname "$rootfs")")" = 700
    test "$(stat -c %a "$rootfs/tmp")" = 1777
    test -f "$rootfs/etc/passwd"
    test -f "$rootfs/first dir/first.txt"
    test -f "$rootfs/first dir/second.txt"
    test -w "$rootfs/first dir/second.txt"
    wait_for_signal() {
      local sig=$1
      local code=$2
      sleep 60 &
      local sleeper=$!
      # shellcheck disable=SC2064
      trap "kill $sleeper 2>/dev/null || true; test -d \"\$rootfs\" || exit 97; exit $code" "$sig"
      touch "$NIX_MSB_TEST/ready"
      wait "$sleeper" || true
    }
    case "$1" in
      /signal-hup) wait_for_signal HUP 21 ;;
      /signal-int) wait_for_signal INT 22 ;;
      /signal-term) wait_for_signal TERM 23 ;;
      /signal-quit) wait_for_signal QUIT 24 ;;
      /signal-race)
        trap "" TERM
        touch "$NIX_MSB_TEST/ready"
        sleep 0.06
        exit 37
        ;;
      /signal-race-zero)
        trap "" TERM
        touch "$NIX_MSB_TEST/ready"
        sleep 0.06
        exit 0
        ;;
      /chmod-unwritable)
        mkdir -p "$rootfs/locked_dir" "$rootfs/zero_dir"
        echo locked > "$rootfs/locked_dir/file.txt"
        chmod 0555 "$rootfs/locked_dir"
        chmod 0000 "$rootfs/zero_dir"
        ;;
      /count-int)
        trap 'echo INT >> "$NIX_MSB_TEST/ints"' INT
        trap 'exit 25' TERM
        touch "$NIX_MSB_TEST/ready"
        while true; do sleep 0.05 || true; done
        ;;
      /input) cat ;;
      /fail) exit 41 ;;
    esac
  '';

  buildSandbox = pkgs.callPackage ../lib/build-sandbox.nix { microsandbox = stub; };

  makeImage =
    suffix: command:
    pkgs.runCommand "nix-msb-test-${suffix}.tar" { inherit command; } ''
      mkdir -p 'layer-one/first dir' 'layer-two/first dir'
      echo first > 'layer-one/first dir/first.txt'
      echo second > 'layer-two/first dir/second.txt'
      chmod 0555 'layer-one/first dir'
      tar -cf 'first layer.tar' -C layer-one 'first dir'
      tar -cf 'second layer.tar' -C layer-two 'first dir'
      echo '[{"Config":"config.json","Layers":["first layer.tar","second layer.tar"]}]' > manifest.json
      printf '%s\n' "$command" > config.json
      tar -cf "$out" manifest.json config.json 'first layer.tar' 'second layer.tar'
    '';

  image = makeImage "argv" ''
    {"config":{"Entrypoint":["/demo","a b"],"Cmd":["","line\nbreak","it's literal"]}}
  '';

  zstdImage =
    pkgs.runCommand "nix-msb-test-zstd.tar.zst"
      {
        nativeBuildInputs = [ pkgs.zstd ];
      }
      ''
        mkdir -p layer/app
        echo zstd-payload > layer/app/hello.txt
        tar --zstd -cf layer.tar.zst -C layer app
        echo '[{"Config":"config.json","Layers":["layer.tar.zst"]}]' > manifest.json
        echo '{"config":{"Entrypoint":["/bin/zstd-app"],"Cmd":["--ok"]}}' > config.json
        tar --zstd -cf "$out" manifest.json config.json layer.tar.zst
      '';

  whiteoutImage = pkgs.runCommand "nix-msb-test-whiteout.tar" { } ''
    mkdir -p l1/app l1/opaque l1/dev
    echo remove > l1/app/remove-me.txt
    chmod 0444 l1/app/remove-me.txt
    echo keep > l1/app/keep-me.txt
    echo v1 > l1/app/ro-overwrite.txt
    chmod 0444 l1/app/ro-overwrite.txt
    echo old-a > l1/opaque/old-a.txt
    chmod 0444 l1/opaque/old-a.txt
    echo old-b > l1/opaque/old-b.txt
    echo fake-dev > l1/dev/fake-node
    chmod 0555 l1/app l1/opaque
    tar -cf l1.tar -C l1 .

    chmod -R u+rwx l1
    mkdir -p l2/app l2/opaque
    touch l2/app/.wh.remove-me.txt
    touch l2/app/.wh.
    echo v2 > l2/app/ro-overwrite.txt
    chmod 0444 l2/app/ro-overwrite.txt
    touch l2/opaque/.wh..wh..opq
    echo fresh > l2/opaque/fresh.txt
    touch l2/.wh..wh..aufs
    tar -cf l2.tar -C l2 .

    echo '[{"Config":"config.json","Layers":["l1.tar","l2.tar"]}]' > manifest.json
    echo '{"config":{"Cmd":["/bin/sh"]}}' > config.json
    tar -cf "$out" manifest.json config.json l1.tar l2.tar
  '';

  etcSymlinkImage = pkgs.runCommand "nix-msb-test-etc-symlink.tar" { } ''
    mkdir -p l1
    ln -s /run/outside-etc l1/etc
    tar -cf l1.tar -C l1 etc
    echo '[{"Config":"config.json","Layers":["l1.tar"]}]' > manifest.json
    echo '{"config":{"Cmd":["/bin/sh"]}}' > config.json
    tar -cf "$out" manifest.json config.json l1.tar
  '';

  customPasswdImage = pkgs.runCommand "nix-msb-test-custom-passwd.tar" { } ''
    mkdir -p l1/etc
    echo 'custom:x:1000:1000:Custom:/home/custom:/bin/sh' > l1/etc/passwd
    tar -cf l1.tar -C l1 etc
    echo '[{"Config":"config.json","Layers":["l1.tar"]}]' > manifest.json
    echo '{"config":{"Cmd":["/bin/sh"]}}' > config.json
    tar -cf "$out" manifest.json config.json l1.tar
  '';

  flatDockerImage = pkgs.dockerTools.buildImage {
    name = "nix-msb-flat-fixture";
    tag = "latest";
    copyToRoot = pkgs.busybox;
    config.Cmd = [
      "/bin/sh"
      "-c"
      "echo flat"
    ];
  };

  sandbox = buildSandbox {
    name = "fixture";
    inherit image;
    config = {
      cpus = "02";
      memory = "512M";
      net = "none";
      user = "nobody";
      workdir = "/work";
      ports = [ "8080:8000" ];
      env.SAMPLE = "a b's";
    };
  };

  fallback = buildSandbox {
    name = "fallback";
    image = makeImage "fallback" ''{"config":{"Entrypoint":null,"Cmd":[]}}'';
  };

  override = buildSandbox {
    name = "override";
    inherit image;
    config.cmd = [
      "/explicit"
      ""
    ];
  };

  contentsSandbox = buildSandbox {
    name = "Contents_Box+1.0";
    contents = [ pkgs.busybox ];
    config = {
      net = "public";
      env = {
        EMPTY = "";
        CFLAGS = "-O2";
      };
    };
  };

  nullSandbox = buildSandbox {
    name = "null-options";
    inherit image;
    config = allNull;
  };

  anyNetSandbox = buildSandbox {
    name = "any-net";
    inherit image;
    config = {
      net = "any";
      env.SAMPLE = "1";
      extraFlags = [
        "--net-rule"
        "deny@198.51.100.5"
        "--label"
        "note=it's spaced"
      ];
    };
  };

  publicNetSandbox = buildSandbox {
    name = "public-net";
    inherit image;
    config.net = "public";
  };

  flatSandbox = buildSandbox {
    name = "flat-box";
    image = flatDockerImage;
  };

  normalizedStringSandbox = buildSandbox {
    name = "normalized-image";
    image = "${image}";
  };

  zstdSandbox = buildSandbox {
    name = "zstd-box";
    image = zstdImage;
  };

  whiteoutSandbox = buildSandbox {
    name = "whiteout-box";
    image = whiteoutImage;
  };

  etcSymlinkSandbox = buildSandbox {
    name = "etc-symlink-box";
    image = etcSymlinkImage;
  };

  customPasswdSandbox = buildSandbox {
    name = "custom-passwd-box";
    image = customPasswdImage;
  };

  allNull = lib.genAttrs [
    "cmd"
    "cpus"
    "env"
    "extraFlags"
    "memory"
    "net"
    "ports"
    "user"
    "workdir"
  ] (_: null);

  longName128 = lib.concatStrings (lib.replicate 128 "a");
  longName129 = "${longName128}a";
  fakeStorePath = "${builtins.storeDir}/00000000000000000000000000000000-untracked.tar";

  validateError =
    options:
    import ../lib/validate.nix (
      {
        inherit lib;
        name = "validation";
        returnError = true;
      }
      // options
    );

  expectInvalid =
    expectedSubstring: options:
    let
      fullOpts = {
        name = "validation";
      }
      // options;
      err = validateError options;
      evalResult = builtins.tryEval (buildSandbox fullOpts);
    in
    !evalResult.success && err != null && lib.hasInfix expectedSubstring err;

  expectValid =
    options:
    let
      fullOpts = {
        name = "validation";
      }
      // options;
      err = validateError options;
      built = buildSandbox fullOpts;
    in
    err == null
    && lib.isDerivation built.image
    && lib.isDerivation built.rootfs
    && lib.isDerivation built.launch;
in
{
  sandbox-validation =
    assert expectInvalid "name must be 1 to 128" {
      name = "";
      inherit image;
    };
    assert expectInvalid "name must be 1 to 128" {
      name = 123;
      inherit image;
    };
    assert expectInvalid "name must be 1 to 128" {
      name = ".hidden";
      inherit image;
    };
    assert expectInvalid "name must be 1 to 128" {
      name = "-flag";
      inherit image;
    };
    assert expectInvalid "name must be 1 to 128" {
      name = "bad?name";
      inherit image;
    };
    assert expectInvalid "name must be 1 to 128" {
      name = longName129;
      inherit image;
    };
    assert expectInvalid "pass exactly one of image or contents" { };
    assert expectInvalid "pass exactly one of image or contents" {
      inherit image;
      contents = [ ];
    };
    assert expectInvalid "image must be a derivation" { image = 1; };
    assert expectInvalid "image must be a derivation" { image = "relative.tar"; };
    assert expectInvalid "image must be a derivation" { image = "/tmp/host.tar"; };
    assert expectInvalid "image must be a derivation" { image = fakeStorePath; };
    assert expectInvalid "contents must be a list" { contents = pkgs.busybox; };
    assert expectInvalid "contents elements must be derivations" { contents = [ 1 ]; };
    assert expectInvalid "contents elements must be derivations" { contents = [ "/bin/sh" ]; };
    assert expectInvalid "contents elements must be derivations" { contents = [ fakeStorePath ]; };
    assert expectInvalid "config must be an attribute set" {
      inherit image;
      config = [ ];
    };
    assert expectInvalid "config must be an attribute set" {
      inherit image;
      config = pkgs.busybox;
    };
    assert expectInvalid "unknown config option(s): network (supported: cmd, " {
      inherit image;
      config.network = "none";
    };
    assert expectInvalid "unknown config option(s): memroy, network (" {
      inherit image;
      config = {
        memroy = "1G";
        network = null;
        net = "none";
      };
    };
    assert expectInvalid "config.extraFlags" {
      inherit image;
      config.extraFlags = "--quiet";
    };
    assert expectInvalid "config.extraFlags" {
      inherit image;
      config.extraFlags = [ "" ];
    };
    assert expectInvalid "config.extraFlags" {
      inherit image;
      config.extraFlags = [ 1 ];
    };
    assert expectInvalid "config.extraFlags" {
      inherit image;
      config.extraFlags = [ "--" ];
    };
    assert expectInvalid "config.cmd" {
      inherit image;
      config.cmd = [ ];
    };
    assert expectInvalid "config.cmd" {
      inherit image;
      config.cmd = [ "" ];
    };
    assert expectInvalid "config.cmd" {
      inherit image;
      config.cmd = [
        "/demo"
        1
      ];
    };
    assert expectInvalid "config.net must be none, public, or any" {
      inherit image;
      config.net = "typo";
    };
    assert expectInvalid "config.cpus" {
      inherit image;
      config.cpus = 0;
    };
    assert expectInvalid "config.cpus" {
      inherit image;
      config.cpus = -1;
    };
    assert expectInvalid "config.cpus" {
      inherit image;
      config.cpus = "0";
    };
    assert expectInvalid "config.cpus" {
      inherit image;
      config.cpus = "999999999999999999999999999999";
    };
    assert expectInvalid "config.memory" {
      inherit image;
      config.memory = 512;
    };
    assert expectInvalid "config.memory" {
      inherit image;
      config.memory = "";
    };
    assert expectInvalid "config.memory" {
      inherit image;
      config.memory = "-512M";
    };
    assert expectInvalid "config.user" {
      inherit image;
      config.user = "";
    };
    assert expectInvalid "config.user" {
      inherit image;
      config.user = "-nobody";
    };
    assert expectInvalid "config.workdir" {
      inherit image;
      config.workdir = "";
    };
    assert expectInvalid "config.workdir" {
      inherit image;
      config.workdir = "relative/dir";
    };
    assert expectInvalid "config.ports" {
      inherit image;
      config.ports = "8080:8000";
    };
    assert expectInvalid "config.ports" {
      inherit image;
      config.ports = [ "" ];
    };
    assert expectInvalid "config.ports" {
      inherit image;
      config.ports = [ "-8080:8000" ];
    };
    assert expectInvalid "config.env" {
      inherit image;
      config.env = [ ];
    };
    assert expectInvalid "config.env" {
      inherit image;
      config.env = pkgs.busybox;
    };
    assert expectInvalid "config.env" {
      inherit image;
      config.env."" = "value";
    };
    assert expectInvalid "config.env" {
      inherit image;
      config.env."BAD=NAME" = "value";
    };
    assert expectInvalid "config.env" {
      inherit image;
      config.env."-BAD" = "value";
    };
    assert expectInvalid "config.env" {
      inherit image;
      config.env.COUNT = 1;
    };
    assert expectValid {
      name = "a";
      inherit image;
    };
    assert expectValid {
      name = longName128;
      inherit image;
    };
    assert expectValid {
      inherit image;
      config = allNull;
    };
    assert expectValid {
      contents = [ pkgs.busybox ];
      config = allNull;
    };
    assert
      builtins.attrNames sandbox == [
        "image"
        "inspect"
        "launch"
        "rootfs"
      ];
    assert expectValid {
      image = ./default.nix;
    };
    assert expectValid {
      image = "${image}";
    };
    assert expectValid {
      contents = [
        pkgs.busybox
        "${pkgs.busybox}"
      ];
      config = {
        cpus = "04";
        net = "any";
        user = "nobody";
        workdir = "/srv";
        ports = [ "127.0.0.1:8080:8000" ];
        env = {
          EMPTY = "";
          LDFLAGS = "-Wl,--as-needed";
        };
      };
    };
    pkgs.runCommand "nix-msb-validation" { } "touch $out";

  sandbox-rootfs =
    pkgs.runCommand "nix-msb-rootfs-tests"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.zstd
        ];
        rootfsScript = sandbox.rootfs.buildCommand;
      }
      ''
        set -euo pipefail

        check_guest_exec() {
          local root=$1
          local cur="$root$2"
          local hops=0
          while [ -L "$cur" ]; do
            hops=$((hops + 1))
            test "$hops" -le 16
            local target
            target=$(readlink "$cur")
            case "$target" in
              /*) cur="$root$target" ;;
              *) cur="$(dirname "$cur")/$target" ;;
            esac
          done
          test -f "$cur" && test -x "$cur"
        }

        # 1. contents (buildLayeredImage) path + default stubs
        c_root=${contentsSandbox.rootfs}
        check_guest_exec "$c_root" /bin/sh
        grep -Fx 'root:x:0:0:root:/root:/bin/sh' "$c_root/etc/passwd"
        grep -Fx 'nobody:x:65534:65534:Nobody:/var/empty:/bin/false' "$c_root/etc/passwd"
        grep -Fx 'root:x:0:' "$c_root/etc/group"
        grep -Fx 'nogroup:x:65534:' "$c_root/etc/group"
        grep -Fx 'nobody:x:65534:' "$c_root/etc/group"
        grep -Fx 'NAME="Contents_Box+1.0"' "$c_root/etc/os-release"
        grep -Fx 'ID=nix-msb' "$c_root/etc/os-release"
        test -d "$c_root/tmp"
        test -d "$c_root/var/empty"
        ${lib.getExe contentsSandbox.inspect} | jq -e '
          .source == "contents" and .net == "public" and .cmd == ["/bin/sh"]
          and .envNames == ["CFLAGS", "EMPTY"]
        '

        # 2. dockerTools.buildImage flat archive path + auto-extracted Cmd
        f_root=${flatSandbox.rootfs}
        check_guest_exec "$f_root" /bin/sh
        ${lib.getExe flatSandbox.inspect} | jq -e '
          .source == "image" and .cmd == ["/bin/sh", "-c", "echo flat"]
        '

        # 3. Context-bearing store-path string image normalized to a derivation
        test -f ${normalizedStringSandbox.image}
        test -f "${normalizedStringSandbox.rootfs}/first dir/second.txt"

        # 4. zstd-compressed outer archive and inner layer
        test "$(cat "${zstdSandbox.rootfs}/app/hello.txt")" = "zstd-payload"
        ${lib.getExe zstdSandbox.inspect} | jq -e '.cmd == ["/bin/zstd-app", "--ok"]'

        # 5. OCI whiteouts (.wh.<name>, .wh..wh..opq, .wh..wh..aufs), 0444 overwrite, dev/* exclusion
        w_root=${whiteoutSandbox.rootfs}
        test ! -e "$w_root/app/remove-me.txt"
        test ! -e "$w_root/app/.wh.remove-me.txt"
        test ! -e "$w_root/app/.wh."
        test "$(cat "$w_root/app/keep-me.txt")" = "keep"
        test "$(cat "$w_root/app/ro-overwrite.txt")" = "v2"
        test ! -e "$w_root/opaque/old-a.txt"
        test ! -e "$w_root/opaque/old-b.txt"
        test ! -e "$w_root/opaque/.wh..wh..opq"
        test "$(cat "$w_root/opaque/fresh.txt")" = "fresh"
        test ! -e "$w_root/.wh..wh..aufs"
        test ! -e "$w_root/dev/fake-node"

        # 6. Dangling /etc symlink outside rootfs is preserved without writing outside $out
        test -L "${etcSymlinkSandbox.rootfs}/etc"
        test "$(readlink "${etcSymlinkSandbox.rootfs}/etc")" = "/run/outside-etc"

        # 7. Existing /etc/passwd is preserved without overwriting
        grep -Fx 'custom:x:1000:1000:Custom:/home/custom:/bin/sh' "${customPasswdSandbox.rootfs}/etc/passwd"
        test "$(wc -l < "${customPasswdSandbox.rootfs}/etc/passwd")" -eq 1
        grep -Fx 'nogroup:x:65534:' "${customPasswdSandbox.rootfs}/etc/group"

        # 8. Negative manifest.json and path-traversal checks against the real rootfs builder script
        expect_rootfs_fail() {
          local archive_path=$1
          local expected_err=$2
          local out_dir="$PWD/bad-out"
          rm -rf -- "$out_dir"
          if archive="$archive_path" out="$out_dir" bash -c "$rootfsScript" >out.log 2>err.log; then
            echo "expected failure for $archive_path, but extraction succeeded" >&2
            exit 1
          fi
          grep -F "$expected_err" err.log >/dev/null || {
            echo "expected '$expected_err' in stderr for $archive_path, got:" >&2
            cat err.log >&2
            exit 1
          }
        }

        echo hi > dummy.txt
        tar -cf no-manifest.tar dummy.txt
        expect_rootfs_fail "$PWD/no-manifest.tar" "missing manifest.json"

        echo '{}' > manifest.json
        tar -cf obj-manifest.tar manifest.json
        expect_rootfs_fail "$PWD/obj-manifest.tar" "must be a JSON array"

        echo '[]' > manifest.json
        tar -cf empty-manifest.tar manifest.json
        expect_rootfs_fail "$PWD/empty-manifest.tar" "exactly 1 image entry"

        echo '[{"Layers":["a.tar"]}]' > manifest.json
        tar -cf no-config.tar manifest.json
        expect_rootfs_fail "$PWD/no-config.tar" "missing a valid Config path"

        echo '[{"Config":"config.json"}]' > manifest.json
        echo '{}' > config.json
        tar -cf no-layers.tar manifest.json config.json
        expect_rootfs_fail "$PWD/no-layers.tar" "missing valid Layers paths"

        echo '[{"Config":"../outside.json","Layers":["a.tar"]}]' > manifest.json
        tar -cf traversal-cfg.tar manifest.json
        expect_rootfs_fail "$PWD/traversal-cfg.tar" "unsafe Config path"

        echo '[{"Config":"config.json","Layers":["../../etc/passwd"]}]' > manifest.json
        echo '{}' > config.json
        tar -cf traversal-layer.tar manifest.json config.json
        expect_rootfs_fail "$PWD/traversal-layer.tar" "unsafe layer path"

        mkdir -p sym-archive
        ln -s /tmp sym-archive/sub
        echo '{}' > sym-archive/config.json
        echo '[{"Config":"config.json","Layers":["sub/escape.tar"]}]' > sym-archive/manifest.json
        tar -cf symlink-escape.tar -C sym-archive manifest.json config.json sub
        expect_rootfs_fail "$PWD/symlink-escape.tar" "layer"

        touch "$out"
      '';

  sandbox-launch =
    pkgs.runCommand "nix-msb-launch-tests"
      {
        nativeBuildInputs = [
          pkgs.jq
          pkgs.python3
        ];
      }
      ''
        set -euo pipefail
        export NIX_MSB_TEST="$PWD"
        export TMPDIR="$PWD/temp"
        mkdir -p "$TMPDIR"
        launch=${lib.getExe sandbox.launch}
        inspect=${lib.getExe sandbox.inspect}

        check_cleanup() {
          test ! -e "$(cat rootfs)"
          test -z "$(ls -A "$TMPDIR")"
        }

        wait_ready() {
          local pid=$1
          for ((i = 0; i < 1500; i++)); do
            test ! -f ready || break
            sleep 0.02
          done
          if [ ! -f ready ]; then
            kill -TERM "$pid" 2>/dev/null || true
            exit 1
          fi
        }

        # Default command + normalized cpus ("02" -> 2) + user + workdir
        "$launch"
        check_cleanup
        printf '%s\0' run --pull never --no-net --cpus 2 --memory 512M --user nobody --workdir /work \
          --port 8080:8000 --env "SAMPLE=a b's" "$(cat rootfs)" -- \
          /demo 'a b' "" $'line\nbreak' "it's literal" > expected
        cmp expected args

        # Hyphen-prefixed, whitespace, quote, and newline CLI command override
        "$launch" -c $'echo one\necho two' "arg with 'quotes' and spaces"
        check_cleanup
        printf '%s\0' run --pull never --no-net --cpus 2 --memory 512M --user nobody --workdir /work \
          --port 8080:8000 --env "SAMPLE=a b's" "$(cat rootfs)" -- \
          -c $'echo one\necho two' "arg with 'quotes' and spaces" > expected_override
        cmp expected_override args

        # --help and an empty executable finish before creating a temporary rootfs
        rm -f args
        TMPDIR=/nonexistent "$launch" --help > help.txt
        grep -F 'usage: fixture-launch [--help] [--] [COMMAND [ARG...]]' help.txt
        for separator in "" --; do
          status=0
          TMPDIR=/nonexistent "$launch" ''${separator:+"$separator"} "" ignored 2> empty.txt || status=$?
          test "$status" -eq 2
          grep -Fx 'fixture-launch: the guest executable must not be empty' empty.txt
        done
        test ! -e args

        # Exactly one leading -- is consumed
        guest_args() {
          python3 -c 'import sys; a = open("args").read().split("\0")[:-1]; print(a[a.index("--") + 1:])'
        }
        "$launch" --
        check_cleanup
        cmp <(tail -z -n 5 expected) <(tail -z -n 5 args)
        "$launch" -- --help
        check_cleanup
        test "$(guest_args)" = "['--help']"
        "$launch" -- -- /demo --
        check_cleanup
        test "$(guest_args)" = "['--', '/demo', '--']"

        # Network profiles, extraFlags, and null options
        ${lib.getExe publicNetSandbox.launch} /demo
        check_cleanup
        printf '%s\0' run --pull never --net public "$(cat rootfs)" -- /demo > expected_public
        cmp expected_public args
        ${lib.getExe anyNetSandbox.launch} /demo
        check_cleanup
        printf '%s\0' run --pull never --net all --env SAMPLE=1 --net-rule deny@198.51.100.5 \
          --label "note=it's spaced" "$(cat rootfs)" -- /demo > expected_any
        cmp expected_any args
        ${lib.getExe anyNetSandbox.inspect} | jq -e '
          .net == "any" and .extraFlags == ["--net-rule", "deny@198.51.100.5", "--label", "note=it\u0027s spaced"]
        '
        ${lib.getExe nullSandbox.launch}
        check_cleanup
        printf '%s\0' run --pull never "$(cat rootfs)" -- \
          /demo 'a b' "" $'line\nbreak' "it's literal" > expected_null
        cmp expected_null args
        ${lib.getExe nullSandbox.inspect} | jq -e '
          .net == null and .cpus == null and .memory == null and .user == null and .workdir == null
          and .ports == [] and .envNames == [] and .extraFlags == [] and .cmd[0] == "/demo"
        '

        # Relative TMPDIR canonicalized to an absolute rootfs path
        mkdir -p rel-tmp
        TMPDIR=rel-tmp "$launch"
        case "$(cat rootfs)" in
          "$PWD/rel-tmp"/*) ;;
          *)
            echo "expected canonical path under $PWD/rel-tmp, got $(cat rootfs)" >&2
            exit 1
            ;;
        esac
        test ! -e "$(cat rootfs)"
        test -z "$(ls -A rel-tmp)"

        # Cleanup of 0555 and 0000 directories created inside temporary rootfs
        "$launch" /chmod-unwritable
        check_cleanup

        # Stdin passthrough and non-zero exit propagation
        printf '%s\n' 'stdin is preserved' | "$launch" /input > actual
        grep -Fx 'stdin is preserved' actual
        check_cleanup

        status=0
        "$launch" /fail || status=$?
        test "$status" -eq 41
        check_cleanup

        # Signal forwarding for HUP, INT, TERM, and QUIT
        for pair in "HUP:/signal-hup:21" "INT:/signal-int:22" "TERM:/signal-term:23" "QUIT:/signal-quit:24"; do
          IFS=: read -r sig cmd expected_code <<< "$pair"
          rm -f ready
          env --default-signal=INT,QUIT "$launch" "$cmd" &
          launcher=$!
          wait_ready "$launcher"
          kill -s "$sig" "$launcher"
          status=0
          wait "$launcher" || status=$?
          test "$status" -eq "$expected_code"
          check_cleanup
        done

        # On a terminal, msb receives one INT per Ctrl-C and none from the launcher
        rm -f ready
        timeout 60 python3 ${./tty-interrupt.py} "$launch" /count-int
        check_cleanup

        # Repeated signal burst as child exits must return child status (37), never 127
        rm -f ready
        "$launch" /signal-race &
        launcher=$!
        wait_ready "$launcher"
        for ((i = 0; i < 30; i++)); do
          kill -TERM "$launcher" 2>/dev/null || break
          sleep 0.005
        done
        status=0
        wait "$launcher" || status=$?
        test "$status" -eq 37 || test "$status" -eq 143
        check_cleanup

        # Repeated signal burst as child exits with 0 must return 0 (or 143), never 127
        rm -f ready
        "$launch" /signal-race-zero &
        launcher=$!
        wait_ready "$launcher"
        for ((i = 0; i < 30; i++)); do
          kill -TERM "$launcher" 2>/dev/null || break
          sleep 0.005
        done
        status=0
        wait "$launcher" || status=$?
        test "$status" -eq 0 || test "$status" -eq 143
        check_cleanup

        # inspect JSON schema, normalized integer cpus, and exit code 2 on invalid arguments
        "$inspect" > inspection.json
        jq -e '
          .source == "image" and .net == "none" and .cpus == 2 and (.cpus | type == "number")
          and .memory == "512M" and .user == "nobody" and .workdir == "/work"
          and .ports == ["8080:8000"] and .envNames == ["SAMPLE"] and (has("env") | not)
          and .cmd == ["/demo","a b","","line\nbreak","it\u0027s literal"]
        ' inspection.json
        ${lib.getExe fallback.inspect} | jq -e '.cmd == ["/bin/sh"]'
        ${lib.getExe override.inspect} | jq -e '.cmd == ["/explicit",""]'

        inspect_status=0
        "$inspect" unexpected-arg 2>/dev/null || inspect_status=$?
        test "$inspect_status" -eq 2

        touch "$out"
      '';

  msb-cli-contract = pkgs.runCommand "nix-msb-cli-contract" { } ''
    set -euo pipefail
    ${lib.getExe pkgs.microsandbox} run --help > help.txt
    for flag in --pull --no-net --net --cpus --memory --user --workdir --port --env; do
      grep -F -- "$flag" help.txt >/dev/null || {
        echo "msb run --help is missing expected flag: $flag" >&2
        exit 1
      }
    done

    # Profile names that config.net maps to
    tr -s '[:space:]' ' ' < help.txt > help-flat.txt
    grep -F 'Profiles (`public`, `private`, `host`)' help-flat.txt >/dev/null
    grep -F '`all` and `none` are terminal policies' help-flat.txt >/dev/null

    # Each flag combination must pass argument parsing. The run itself fails later without KVM.
    export HOME="$PWD/home"
    mkdir -p "$HOME" rootfs
    run_msb() {
      status=0
      timeout 30 ${lib.getExe pkgs.microsandbox} run --pull never "$@" "$PWD/rootfs" -- /bin/true \
        < /dev/null > run.log 2>&1 || status=$?
    }
    run_msb --no-net --net public
    test "$status" -eq 2
    grep -F 'Usage:' run.log
    for flags in "--no-net" "--net public" "--net all" "--no-net --net-rule allow@example.com:tcp:443"; do
      read -ra argv <<< "$flags"
      run_msb "''${argv[@]}"
      # Only a runtime error proves that parsing finished. A timeout, a crash, or silence does not.
      if [ "$status" -ne 1 ] || ! grep -q '^error: ' run.log || grep -qF 'Usage:' run.log; then
        echo "msb run did not get past argument parsing (exit $status): $flags" >&2
        cat run.log >&2
        exit 1
      fi
    done
    touch "$out"
  '';
}
