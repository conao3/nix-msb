<p align="center"><img src="docs/assets/banner.png" alt="msb: Nix tooling for running OCI images inside microsandbox microVMs" width="880"></p>

<p align="center"><strong>Nix tooling for running OCI images inside microsandbox microVMs</strong></p>

<p align="center"><a href="LICENSE"><img src="https://img.shields.io/github/license/conao3/nix-msb" alt="License"></a> <a href="https://github.com/conao3/nix-msb/stargazers"><img src="https://img.shields.io/github/stars/conao3/nix-msb?style=flat" alt="GitHub stars"></a></p>

<p align="center"><a href="#what-it-provides">What it provides</a> | <a href="#usage">Usage</a> | <a href="#examples">Examples</a> | <a href="#requirements">Requirements</a> | <a href="#license">License</a></p>

<h1>msb</h1>

A thin Nix library and launch wrapper for running closures inside [microsandbox](https://microsandbox.dev/) microVMs. It folds the boilerplate of building an OCI image with `pkgs.dockerTools.buildLayeredImage`, extracting it to a writable rootfs, and starting `msb run` into a single function call.

## What it provides

Calling `microsandboxTools.buildSandbox { name; contents | image; config }` returns an attrset:

| attr | content |
|---|---|
| `rootfs` | Read-only rootfs derivation. Image layers are extracted with OCI whiteouts applied, and minimal `/etc` (`passwd`, `group`, `os-release`), `/tmp`, and `/var/empty` entries are stubbed in when absent |
| `image` | OCI image archive derivation (either normalized from `image`, or built internally from `contents`) |
| `launch` | Package derivation (runnable with `nix run`) that copies `rootfs` into a writable directory under `TMPDIR`, runs `msb run`, and cleans up on exit |
| `inspect` | Package derivation (runnable with `nix run`) that prints the default command and effective launcher settings as JSON without starting a VM |
| `sandboxfile` | `Sandboxfile`-string derivation (currently a stub) |

`name` must be 1 to 128 ASCII characters starting with a letter or digit and containing only letters, digits, `-`, `+`, `.`, or `_`.

You build the image one of two ways. They are mutually exclusive:

- **`contents = [ ... ];`**: `buildSandbox` calls `dockerTools.buildLayeredImage` internally with your `contents` and `config`. Each element must be a derivation, a Nix path, or a store path string with Nix context.
- **`image = <derivation | path>;`**: pass an OCI image archive you already built (for example with `pkgs.dockerTools.buildImage` or `pkgs.dockerTools.buildLayeredImage`, compressed with gzip or zstd). Plain strings without Nix store context are rejected at evaluation time. See `examples/pre-built-image` for the full shape.

Passing both, or neither, fails at evaluation time. Invalid types for supported `config` keys also fail at evaluation time, with the option named in the error. Pre-built inputs must be trusted Docker-format image archives with `manifest.json`, such as the outputs of `dockerTools`; an OCI image-layout directory is not accepted.

Because `rootfs` is stored in `/nix/store`, Nix normalizes file ownership, timestamps, write bits, and special mode bits (setuid, setgid, and sticky bits). At launch time, `launch` copies `rootfs` into a temporary directory under `TMPDIR` using `cp -a --reflink=auto`, restores user write permissions, and sets mode `1777` on `/tmp` (and `/var/tmp` when present). Ensure `TMPDIR` has enough free space for the unpacked closure on filesystems without copy-on-write reflinks (such as `tmpfs`). If the launcher receives `SIGKILL` (`kill -9`), its `EXIT` trap cannot run and an `msb-<name>-*` directory will remain in `TMPDIR`.

Recognised keys in `config`:

- `cmd`: a nonempty argument list, for example `[ "/bin/sh" "-c" "..." ]`. Arguments passed to `launch` replace the entire default command. Without an explicit `cmd`, a pre-built image uses its `Entrypoint` followed by its `Cmd`; if both are absent or empty, it uses `/bin/sh`. Images built from `contents` also default to `/bin/sh`.
- `cpus`, `memory`: a positive CPU count (integer or numeric string, normalized to an integer) and a nonempty memory size string not starting with `-`, such as `"512M"` (`msb run --cpus` / `--memory`; `msb` validates size syntax at runtime).
- `net`: `"none"` passes `--no-net`. `"public"`, `"any"`, and an unset or `null` value leave the pinned runtime's default network policy unchanged.
- `ports`: a list of nonempty port mappings not starting with `-`, such as `[ "8080:8000" ]`, `[ "127.0.0.1:8080:8000" ]`, or `[ "5353:53/udp" ]`; `msb` validates mapping syntax at runtime.
- `env`: `{ KEY = "value"; }` mapping nonempty variable names (without `=` or leading `-`) to strings.
- `user`: a nonempty user or `UID[:GID]` string not starting with `-` (`msb run --user`). The default `/etc/passwd` and `/etc/group` stubs define `root` (`0`) and `nobody` / `nogroup` (`65534`); include a custom `/etc/passwd` in `contents` or pass a numeric UID/GID for other accounts.
- `workdir`: an absolute guest path starting with `/` (`msb run --workdir`).

## Usage

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-msb.url = "github:conao3/nix-msb";
    nix-msb.inputs.nixpkgs.follows = "nixpkgs";
  };
  outputs =
    { nixpkgs, nix-msb, ... }:
    let
      supportedSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ nix-msb.overlays.default ];
          };
          sandbox = pkgs.microsandboxTools.buildSandbox {
            name = "hello";
            contents = [ pkgs.busybox ];
            config = {
              cmd = [ "/bin/sh" "-c" "echo hello && uname -a" ];
              net = "none";
            };
          };
        in
        sandbox // { default = sandbox.launch; }
      );
    };
}
```

Run the default command or override it after `--`:

```sh
nix run .
# -> hello
# -> Linux msb-xxxxxxxx 6.12.68 #1 SMP ... x86_64 GNU/Linux (example guest kernel from libkrunfw)

nix run . -- /bin/sh -c 'uname -a'
```

Inspect the resolved command and launcher configuration as JSON without KVM or a temporary rootfs:

```sh
# In the consumer flake above:
nix run .#inspect

# In a checkout of this repository:
nix run .#example-inspect
```

The JSON includes the command and the names (not the values) of configured environment variables. Do not put secrets in `config.env` or `config.cmd`: generated scripts and image settings live in the Nix store. With a pre-built image, only the default command is taken from image metadata; set `env`, `user`, and `workdir` explicitly if you need them.

## Examples

Self-contained flakes under `examples/`. You can run them straight from GitHub without cloning:

| Example | Command | What it shows |
|---|---|---|
| `hello` | `nix run 'github:conao3/nix-msb?dir=examples/hello'` | Minimal busybox sandbox running a shell script (`net = "none"`) |
| `python-http` | `nix run 'github:conao3/nix-msb?dir=examples/python-http'` | `python -m http.server` published on host port 8888 (verify with `curl http://localhost:8888/` from another terminal) |
| `pre-built-image` | `nix run 'github:conao3/nix-msb?dir=examples/pre-built-image'` | Build an OCI image with `dockerTools` outside of `buildSandbox` and pass it in via the `image` argument |

See each example's `README.md` for details. Copy the `microsandboxTools.buildSandbox { ... }` call from any example and adapt the `contents` / `config` to bootstrap your own sandbox.

> The flake URLs are quoted because zsh treats `?` as a glob character. Bash needs no quotes, but quoting works in either shell.

## Bundled packages

- `pkgs.microsandbox`: Packaging of the `msb` CLI and `libkrunfw` for `x86_64-linux` and `aarch64-linux`.
- `pkgs.microsandboxTools.buildSandbox`: The sandbox builder library.

## Requirements

- Linux (`x86_64-linux` or `aarch64-linux`) with KVM (the invoking user must be able to access `/dev/kvm`)
- nixpkgs `nixpkgs-unstable` (glibc 2.39 or newer)

## Development

```sh
git ls-files -z -- '*.nix' | xargs -0r nix fmt -- --check
nix flake check --option cores 2 --max-jobs 1
```

`./pkgs/update.sh` checks `superradcompany/microsandbox` for a newer release, verifies the `x86_64` and `aarch64` archive SHA-256 checksums and `libkrunfw` versions, and updates `pkgs/microsandbox.nix`. GitHub Actions dependencies in `.github/workflows/` are pinned in `.github/workflows/actions.lock` (`gh actions-lock`).

The flake checks cover evaluation-time validation, archive layers, OCI whiteouts, default commands, `msb` CLI flag compatibility, shell static analysis, and argument passing, exit status, signal forwarding, and cleanup through the actual launcher with a test double in place of `msb`. These checks do not require KVM. `nix run .` exercises the real VM on a compatible host.

## License

[Apache-2.0](./LICENSE)
