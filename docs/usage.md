# nix-msb Usage and Reference

Detailed usage, examples, bundled packages, and requirements for `nix-msb`. See [README.md](../README.md) for quick start.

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
