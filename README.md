<p align="center"><img src="docs/assets/banner.png" alt="msb: Nix tooling for running OCI images inside microsandbox microVMs" width="880"></p>
<p align="center"><strong>nix-msb: unofficial Nix tooling for running OCI images inside microsandbox microVMs</strong></p>
<p align="center"><a href="LICENSE"><img src="https://img.shields.io/github/license/conao3/nix-msb" alt="License"></a> <a href="https://github.com/conao3/nix-msb/stargazers"><img src="https://img.shields.io/github/stars/conao3/nix-msb?style=flat" alt="GitHub stars"></a></p>
<p align="center"><a href="#quick-start">Quick start</a> | <a href="#before-and-after">Before and after</a> | <a href="#what-it-provides">What it provides</a> | <a href="#documentation">Documentation</a> | <a href="#license">License</a></p>
<h1>msb</h1>

Running an OCI image or a Nix closure inside a [microsandbox](https://github.com/superradcompany/microsandbox) microVM normally requires wiring up the `msb` binary, `libkrunfw`, an extracted rootfs, and VM runtime flags by hand. `nix-msb` packages that workflow into a Nix overlay and a single builder function. One `nix run` command builds the rootfs and boots the microVM reproducibly on Linux.

## Quick start

Add `nix-msb` to your flake inputs, apply its overlay, and define a sandbox package with `pkgs.microsandboxTools.buildSandbox`:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nix-msb.url = "github:conao3/nix-msb";
  };

  outputs = { self, nixpkgs, nix-msb }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        overlays = [ nix-msb.overlays.default ];
      };
    in {
      packages.${system}.demo = pkgs.microsandboxTools.buildSandbox {
        name = "demo-vm";
        contents = [ pkgs.busybox ];
        config = {
          Cmd = [ "/bin/sh" ];
        };
      };
    };
}
```

Boot the microVM directly:

```sh
nix run .#demo
```

## Before and after

Manual microVM startup splits image extraction, firmware discovery, and launcher flags across separate scripts:

```sh
# Before: assemble rootfs, locate libkrunfw, and pass VM flags manually
mkdir -p ./rootfs && tar -xf image.tar -C ./rootfs
LD_LIBRARY_PATH=/path/to/libkrunfw msb run \
  --rootfs ./rootfs --memory 512 --cpus 1 -- /bin/sh
```

With `nix-msb`, the rootfs derivation, firmware dependency, and entrypoint are bundled into one store path:

```sh
# After: reproducible rootfs + self-contained launcher in one command
nix run .#demo
```

## What it provides

| Output | Description |
| --- | --- |
| `pkgs.microsandbox` | Prebuilt `msb` CLI and `libkrunfw` runtime for `x86_64-linux` and `aarch64-linux`. |
| `pkgs.microsandboxTools.buildSandbox` | Accepts `{ name; contents \| image; config }` to build an extracted rootfs and a self-contained launcher script. |

`buildSandbox` supports both Nix package lists via `contents` and existing OCI image tarballs via `image`, so you can run upstream container images or minimal Nix closures with the same interface.

## Documentation

Full usage instructions, OCI image examples, bundled package details, and KVM/Linux requirements are documented in [docs/usage.md](docs/usage.md).

## License

Licensed under the [Apache License 2.0](LICENSE).
