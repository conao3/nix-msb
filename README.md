<p align="center"><img src="docs/assets/banner.png" alt="nix-msb: Nix tooling for running OCI images inside microsandbox microVMs" width="880"></p>

<p align="center"><strong>Nix tooling for running OCI images inside microsandbox microVMs</strong></p>

<p align="center"><a href="LICENSE"><img src="https://img.shields.io/github/license/conao3/nix-msb" alt="License"></a> <a href="https://github.com/conao3/nix-msb/stargazers"><img src="https://img.shields.io/github/stars/conao3/nix-msb?style=flat" alt="GitHub stars"></a></p>

<p align="center"><a href="#what-it-provides">What it provides</a> | <a href="#usage">Usage</a> | <a href="#examples">Examples</a> | <a href="#requirements">Requirements</a> | <a href="#license">License</a></p>

<h1>nix-msb</h1>

A thin Nix library and launch wrapper for running closures inside [microsandbox](https://microsandbox.dev/) microVMs. It folds the boilerplate of building an OCI image with `pkgs.dockerTools.buildLayeredImage`, extracting it to a writable rootfs, and starting `msb run` into a single function call.

## What it provides

Calling `microsandboxTools.buildSandbox { name; contents | image; config }` returns an attrset:

| attr | content |
|---|---|
| `rootfs` | Read-only rootfs derivation. Image layers are extracted and a minimal `/etc` (`passwd`, `group`, `os-release`) is stubbed in |
| `image` | OCI image tarball (either the one you passed in, or one built internally from `contents`) |
| `launch` | App derivation that copies `rootfs` into a writable tmpdir, runs `msb run`, and cleans up on exit |
| `inspect` | App derivation that prints the default command and effective launcher settings as JSON without starting a VM |
| `sandboxfile` | `Sandboxfile`-string derivation (currently a stub) |

You build the image one of two ways. They are mutually exclusive:

- **`contents = [ ... ];`** — `buildSandbox` calls `dockerTools.buildLayeredImage` internally with your `contents` and `config`.
- **`image = <derivation>;`** — pass an OCI image you already built (e.g. with `pkgs.dockerTools.buildImage` or `pkgs.dockerTools.buildLayeredImage`). See `examples/pre-built-image` for the full shape.

Passing both, or neither, fails at evaluation time. Invalid types for supported `config` keys also fail at evaluation time, with the option named in the error. Pre-built inputs must be trusted Docker-format image archives with `manifest.json`, such as the outputs of `dockerTools`; an OCI image-layout directory is not accepted.

Recognised keys in `config`:

- `cmd` — a nonempty argument list, for example `[ "/bin/sh" "-c" "..." ]`. Arguments passed to `launch` replace the entire default command. Without an explicit `cmd`, a pre-built image uses its `Entrypoint` followed by its `Cmd`; if both are absent or empty, it uses `/bin/sh`. Images built from `contents` also default to `/bin/sh`.
- `cpus`, `memory` — a positive CPU count and a memory size string such as `"512M"` (`msb run --cpus` / `--memory`)
- `net` — `"none"` passes `--no-net`. `"public"`, `"any"`, and an unset value leave the pinned runtime's default network policy unchanged.
- `ports` — `[ "8080:8000" ]` or `[ "5353:53/udp" ]`; the runtime validates port mapping syntax.
- `env` — `{ KEY = "value"; }`
- `user`, `workdir` — `msb run --user` / `--workdir`

## Usage

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nix-msb.url = "github:conao3/nix-msb";
  };
  outputs =
    { nixpkgs, nix-msb, ... }:
    let
      system = "x86_64-linux";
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
    {
      packages.${system} = sandbox // { default = sandbox.launch; };
    };
}
```

```sh
nix run .
# → hello
# → Linux msb-xxxxxxxx 6.12.68 #1 SMP ... x86_64 GNU/Linux
```

To see what the built-in example would launch, without KVM or a temporary rootfs:

```sh
nix run .#example-inspect
```

In your own flake, expose `sandbox.inspect` as a package just like `sandbox.launch`. The JSON includes the command and the names (not the values) of configured environment variables. Do not put secrets in `config.env` or `config.cmd`: generated scripts and image settings live in the Nix store. With a pre-built image, only the default command is taken from image metadata; set `env`, `user`, and `workdir` explicitly if you need them.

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

- `pkgs.microsandbox` — Packaging of the `msb` CLI for Linux x86_64 and aarch64. This is a temporary in-tree copy that will be removed once [NixOS/nixpkgs#523829](https://github.com/NixOS/nixpkgs/pull/523829) lands and the dependency can be switched to upstream nixpkgs.
- `pkgs.microsandboxTools.buildSandbox` — The library itself.

## Requirements

- Linux with KVM (the invoking user must be able to access `/dev/kvm`)
- nixpkgs `nixos-unstable` (glibc 2.39 or newer)

## Development

```sh
nix fmt -- --check $(git ls-files '*.nix')
nix flake check --option cores 2 --max-jobs 1
```

The flake checks cover evaluation-time validation, archive layers and default commands, and argument passing, exit status, signal forwarding, and cleanup through the actual launcher with a test double in place of `msb`. These checks do not require KVM. `nix run .` exercises the real VM on a compatible host.

## License

[Apache-2.0](./LICENSE)
