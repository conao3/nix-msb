{ pkgs }:

let
  stub = pkgs.writeShellScriptBin "msb" ''
    set -euo pipefail
    printf '%s\0' "$@" > "$NIX_MSB_TEST/args"
    while [ "$1" != -- ]; do
      rootfs=$1
      shift
    done
    shift
    printf '%s\n' "$rootfs" > "$NIX_MSB_TEST/rootfs"
    test "$(stat -c %a "$(dirname "$rootfs")")" = 700
    test -f "$rootfs/etc/passwd"
    test -f "$rootfs/first dir/first.txt"
    test -f "$rootfs/first dir/second.txt"
    test -w "$rootfs/first dir/second.txt"
    case "$1" in
      /signal)
        trap 'test -d "$rootfs" || exit 97; exit 23' TERM
        touch "$NIX_MSB_TEST/ready"
        while true; do sleep 0.02; done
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
  sandbox = buildSandbox {
    name = "fixture";
    inherit image;
    config = {
      cpus = 2;
      memory = "512M";
      net = "none";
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
  invalid = options: !(builtins.tryEval (buildSandbox ({ name = "validation"; } // options))).success;
in
{
  sandbox-validation =
    assert invalid { };
    assert invalid {
      inherit image;
      contents = [ ];
    };
    assert invalid { image = 1; };
    assert invalid {
      inherit image;
      config = [ ];
    };
    assert invalid {
      inherit image;
      config.cmd = [ ];
    };
    assert invalid {
      inherit image;
      config.cmd = [ "" ];
    };
    assert invalid {
      inherit image;
      config.cmd = [
        "/demo"
        1
      ];
    };
    assert invalid {
      inherit image;
      config.net = "typo";
    };
    assert invalid {
      inherit image;
      config.cpus = 0;
    };
    assert invalid {
      inherit image;
      config.memory = 512;
    };
    assert invalid {
      inherit image;
      config.ports = "8080:8000";
    };
    assert invalid {
      inherit image;
      config.env."BAD=NAME" = "value";
    };
    assert invalid {
      inherit image;
      config.env.COUNT = 1;
    };
    pkgs.runCommand "nix-msb-validation" { } "touch $out";

  sandbox-launch = pkgs.runCommand "nix-msb-launch-tests" { nativeBuildInputs = [ pkgs.jq ]; } ''
    set -euo pipefail
    export NIX_MSB_TEST="$PWD"
    export TMPDIR="$PWD/temp"
    mkdir -p "$TMPDIR"
    launch=${pkgs.lib.getExe sandbox.launch}
    check_cleanup() {
      test ! -e "$(cat rootfs)"
      test -z "$(ls -A "$TMPDIR")"
    }

    "$launch"
    check_cleanup
    printf '%s\0' run --pull never --no-net --cpus 2 --memory 512M --port 8080:8000 --env \
      "SAMPLE=a b's" "$(cat rootfs)" -- /demo 'a b' "" $'line\nbreak' "it's literal" > expected
    cmp expected args

    printf '%s\n' 'stdin is preserved' | "$launch" /input > actual
    grep -Fx 'stdin is preserved' actual
    check_cleanup
    status=0
    "$launch" /fail || status=$?
    test "$status" -eq 41
    check_cleanup

    "$launch" /signal &
    launcher=$!
    for ((i = 0; i < 250; i++)); do
      test ! -f ready || break
      sleep 0.02
    done
    if [ ! -f ready ]; then
      kill -TERM "$launcher" || true
      exit 1
    fi
    kill -TERM "$launcher"
    status=0
    wait "$launcher" || status=$?
    test "$status" -eq 23
    check_cleanup

    ${pkgs.lib.getExe sandbox.inspect} > inspection.json
    jq -e '
      .source == "image" and .net == "none" and .cpus == 2 and .memory == "512M"
      and .ports == ["8080:8000"] and .envNames == ["SAMPLE"] and (has("env") | not)
      and .cmd == ["/demo","a b","","line\nbreak","it\u0027s literal"]
    ' inspection.json
    ${pkgs.lib.getExe fallback.inspect} | jq -e '.cmd == ["/bin/sh"]'
    ${pkgs.lib.getExe override.inspect} | jq -e '.cmd == ["/explicit",""]'
    touch "$out"
  '';
}
