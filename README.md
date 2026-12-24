<p align="center"><img src="docs/assets/banner.png" alt="msb: Nix tooling for running OCI images inside microsandbox microVMs" width="880"></p>

<p align="center"><strong>nix-msb: unofficial Nix tooling for running OCI images inside microsandbox microVMs</strong></p>

<p align="center"><a href="LICENSE"><img src="https://img.shields.io/github/license/conao3/nix-msb" alt="License"></a> <a href="https://github.com/conao3/nix-msb/stargazers"><img src="https://img.shields.io/github/stars/conao3/nix-msb?style=flat" alt="GitHub stars"></a></p>

<p align="center"><a href="#quick-start">Quick start</a> | <a href="#before-and-after">Before and after</a> | <a href="#what-it-provides">What it provides</a> | <a href="#usage">Usage</a> | <a href="#examples">Examples</a> | <a href="#requirements">Requirements</a> | <a href="#license">License</a></p>

<h1>msb</h1>

`nix-msb` is an independent Nix library and launch wrapper for [microsandbox](https://microsandbox.dev/). The upstream `msb` CLI is developed in [superradcompany/microsandbox](https://github.com/superradcompany/microsandbox).

Running a Nix closure in a microVM takes several manual steps: build an OCI image, extract its layers into a writable rootfs, pass the right flags to `msb run`, and clean up afterwards. `microsandboxTools.buildSandbox` folds them into one function call whose result you start with `nix run`.

## Quick start

On a Linux host with KVM:

```sh
nix run 'github:conao3/nix-msb?dir=examples/hello'
```

This builds a busybox image, boots it in a microVM without network access, prints a greeting with the guest kernel version, and removes the temporary rootfs.

## Before and after

Without `nix-msb`, given an image built by `dockerTools.buildLayeredImage`:

```sh
work=$(mktemp -d)
mkdir "$work/archive" "$work/rootfs"
tar -xf "$(nix build --no-link --print-out-paths .#image)" -C "$work/archive"
jq -r '.[0].Layers[]' "$work/archive/manifest.json" | while IFS= read -r layer; do
  tar -xf "$work/archive/$layer" -C "$work/rootfs" --delay-directory-restore --no-overwrite-dir
done
chmod -R u+w "$work/rootfs"
msb run --pull never --no-net "$work/rootfs" -- /bin/hello
chmod -R u+rwx "$work" && rm -rf "$work"
```

With `nix-msb`:

```nix
(pkgs.microsandboxTools.buildSandbox {
  name = "hello";
  contents = [ pkgs.busybox hello ];
  config = {
    cmd = [ "/bin/hello" ];
    net = "none";
  };
}).launch
```

The generated launcher also applies OCI whiteouts, adds minimal `/etc` files, forwards signals, returns the guest exit status, and cleans up when interrupted.

## What it provides

Calling `microsandboxTools.buildSandbox { name; contents | image; config }` returns an attrset:

| attr | content |
|---|---|
| `rootfs` | Read-only rootfs derivation. Image layers are extracted with OCI whiteouts applied, and minimal `/etc` (`passwd`, `group`, `os-release`), `/tmp`, and `/var/empty` entries are stubbed in when absent |
| `image` | OCI image archive derivation (either normalized from `image`, or built internally from `contents`) |
| `launch` | Package derivation (runnable with `nix run`) that copies `rootfs` into a writable directory under `TMPDIR`, runs `msb run`, and cleans up on exit |
| `inspect` | Package derivation (runnable with `nix run`) that prints the default command and effective launcher settings as JSON without starting a VM |

`name` must be 1 to 128 ASCII characters starting with a letter or digit and containing only letters, digits, `-`, `+`, `.`, or `_`.

You build the image one of two ways. They are mutually exclusive:

- **`contents = [ ... ];`**: `buildSandbox` calls `dockerTools.buildLayeredImage` internally with your `contents` and `config`. Each element must be a derivation, a Nix path, or a store path string with Nix context.
- **`image = <derivation | path>;`**: pass an OCI image archive you already built (for example with `pkgs.dockerTools.buildImage` or `pkgs.dockerTools.buildLayeredImage`, compressed with gzip or zstd). Plain strings without Nix store context are rejected at evaluation time. See `examples/pre-built-image` for the full shape.

Passing both, or neither, fails at evaluation time. Unknown `config` keys and invalid values for supported keys also fail at evaluation time, with the option named in the error. Pre-built inputs must be trusted Docker-format image archives with `manifest.json`, such as the outputs of `dockerTools`; an OCI image-layout directory is not accepted.

Because `rootfs` is stored in `/nix/store`, Nix normalizes file ownership, timestamps, write bits, and special mode bits (setuid, setgid, and sticky bits). At launch time, `launch` copies `rootfs` into a temporary directory under `TMPDIR` using `cp -a --reflink=auto`, restores user write permissions, and sets mode `1777` on `/tmp` (and `/var/tmp` when present). Ensure `TMPDIR` has enough free space for the unpacked closure on filesystems without copy-on-write reflinks (such as `tmpfs`). If the launcher receives `SIGKILL` (`kill -9`), its `EXIT` trap cannot run and an `msb-<name>-*` directory will remain in `TMPDIR`.

Supported keys in `config` (any other key is an error, and `null` is equivalent to omitting the key):

- `cmd`: a nonempty argument list, for example `[ "/bin/sh" "-c" "..." ]`. Arguments passed to `launch` replace the entire default command. Without an explicit `cmd`, a pre-built image uses its `Entrypoint` followed by its `Cmd`; if both are absent or empty, it uses `/bin/sh`. Images built from `contents` also default to `/bin/sh`.
- `cpus`, `memory`: a positive CPU count (integer or numeric string, normalized to an integer) and a nonempty memory size string not starting with `-`, such as `"512M"` (`msb run --cpus` / `--memory`; `msb` validates size syntax at runtime).
- `net`: the network policy, passed to `msb run` as an explicit flag.
  - `"none"`: `--no-net`, no network access unless `extraFlags` adds `--net-rule` entries.
  - `"public"`: `--net public`, access to public addresses.
  - `"any"`: `--net all`, unrestricted access, including private networks and the host.
  - unset: no flag, so the default policy of the `msb` in use applies.
- `ports`: a list of nonempty port mappings not starting with `-`, such as `[ "8080:8000" ]`, `[ "127.0.0.1:8080:8000" ]`, or `[ "5353:53/udp" ]`; `msb` validates mapping syntax at runtime.
- `env`: `{ KEY = "value"; }` mapping nonempty variable names (without `=` or leading `-`) to strings.
- `user`: a nonempty user or `UID[:GID]` string not starting with `-` (`msb run --user`). The default `/etc/passwd` and `/etc/group` stubs define `root` (`0`) and `nobody` / `nogroup` (`65534`); include a custom `/etc/passwd` in `contents` or pass a numeric UID/GID for other accounts.
- `workdir`: an absolute guest path starting with `/` (`msb run --workdir`).
- `extraFlags`: a list of nonempty strings other than `--`, appended verbatim to the `msb run` options after the generated flags. For example, `net = "none"` with `extraFlags = [ "--net-rule" "allow@example.com:tcp:443" ]` builds an egress allowlist. `msb` validates the flags at runtime and rejects single-use flags that `launch` already passes, such as `--pull`.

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

`launch` reads its own arguments as follows, before it creates the temporary rootfs:

- `--help` as the first argument prints the usage (`nix run . -- --help`).
- One leading `--` is consumed. Everything after it goes to the guest unchanged, so `nix run . -- -- --help` runs `--help` as the guest command.
- An empty executable (`""`) exits with status 2.

`launch` forwards `HUP`, `INT`, `QUIT`, and `TERM` to `msb`. When stdin is a terminal, it does not forward `INT`, because Ctrl-C already reaches `msb` through the foreground process group. To stop such a launcher from another process, send `TERM`.

Inspect the resolved command and launcher configuration as JSON without KVM or a temporary rootfs:

```sh
# In the consumer flake above:
nix run .#inspect

# In a checkout of this repository:
nix run .#example-inspect
```

The JSON includes the command, `extraFlags`, and the names (not the values) of configured environment variables. Do not put secrets in `config.env`, `config.cmd`, or `config.extraFlags`: generated scripts and image settings live in the Nix store. With a pre-built image, only the default command is taken from image metadata; set `env`, `user`, and `workdir` explicitly if you need them.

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

`overlays.default` keeps an existing `pkgs.microsandbox`, from nixpkgs or an earlier overlay, and adds the bundled package only when there is none. To choose the package for one sandbox builder, override it:

```nix
pkgs.microsandboxTools.buildSandbox.override { microsandbox = myMicrosandbox; }
```

## Requirements

- Linux (`x86_64-linux` or `aarch64-linux`) with KVM (the invoking user must be able to access `/dev/kvm`)
- nixpkgs `nixpkgs-unstable` (glibc 2.39 or newer)

## Development

```sh
git ls-files -z -- '*.nix' | xargs -0r nix fmt -- --check
nix flake check --option cores 2 --max-jobs 1
```

`./pkgs/update.sh` checks `superradcompany/microsandbox` for a newer release, verifies the `x86_64` and `aarch64` archive SHA-256 checksums and `libkrunfw` versions, and updates `pkgs/microsandbox.nix`. GitHub Actions dependencies in `.github/workflows/` are pinned in `.github/workflows/actions.lock` (`gh actions-lock`).

The flake checks cover evaluation-time validation, archive layers, OCI whiteouts, default commands, `msb` CLI flag compatibility, shell static analysis, overlay precedence, and argument passing, exit status, signal forwarding, and cleanup through the actual launcher with a test double in place of `msb`. These checks do not require KVM. `nix run .` exercises the real VM on a compatible host.

## License

[Apache-2.0](./LICENSE)
