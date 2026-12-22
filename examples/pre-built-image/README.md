# pre-built-image

Build an OCI image *outside* of `buildSandbox` and pass it in via the `image` argument. This example exercises **both** builders that `nixpkgs.dockerTools` ships, so you can confirm that either works as input to `buildSandbox`:

- `dockerTools.buildLayeredImage`: auto-layered (one Nix store path per layer)
- `dockerTools.buildImage`: single flat layer

## Try it

Layered image:

```sh
nix run 'github:conao3/nix-msb?dir=examples/pre-built-image#layered'
```

Flat (single-layer) image:

```sh
nix run 'github:conao3/nix-msb?dir=examples/pre-built-image#flat'
```

`#default` is the layered variant.

Expected output (label changes between the two variants; guest kernel version varies with `libkrunfw`):

```
[pre-built-image] built with: buildLayeredImage
[pre-built-image] uname: Linux msb-xxxxxxxx 6.12.68 #1 SMP PREEMPT_DYNAMIC ... x86_64 GNU/Linux
```

## Shape

```nix
let
  rootContents = pkgs.buildEnv {
    name = "root";
    paths = [ pkgs.busybox myApp ];
  };

  layeredImage = pkgs.dockerTools.buildLayeredImage {
    name = "myapp-layered";
    tag = "latest";
    contents = [ rootContents ];
    config.Cmd = [ "/bin/myapp" ];
  };

  flatImage = pkgs.dockerTools.buildImage {
    name = "myapp-flat";
    tag = "latest";
    copyToRoot = rootContents;
    config.Cmd = [ "/bin/myapp" ];
  };

  sandbox = pkgs.microsandboxTools.buildSandbox {
    name = "myapp";
    image = layeredImage;        # or flatImage
    config.net = "none";
  };
in sandbox.launch
```

`image` and `contents` on `buildSandbox` are mutually exclusive. Pass exactly one. (Note: `dockerTools.buildLayeredImage` accepts `contents` while `dockerTools.buildImage` takes `copyToRoot`. They use different argument schemas even though both produce a Docker image tarball with `manifest.json`.)

## Why both work

`buildSandbox`'s rootfs extractor unpacks each layer with `tar --delay-directory-restore --no-overwrite-dir --no-same-owner`, restores user write and directory traversal permissions between layers, and applies OCI whiteout markers (`.wh.<name>` and `.wh..wh..opq`). That handles `buildImage`'s single-layer archive (whose intermediate directories carry mode `0555`) as well as multi-layer `buildLayeredImage` archives where upper layers overwrite read-only files or remove entries from lower layers. Both gzip- and zstd-compressed archives are supported.

## Default command and image metadata

`msb run <dir>` does not read OCI image metadata when booting an extracted rootfs directory. When `config.cmd` is omitted, `buildSandbox` reads `manifest.json` and the image configuration JSON from the archive at build time and extracts `Entrypoint` followed by `Cmd` (falling back to `[ "/bin/sh" ]` when both are empty). Setting `config.cmd` overrides the image's default command.

Only the default command is read from image metadata; `Env`, `User`, and `WorkingDir` inside a pre-built image are not forwarded automatically, so pass `config.env`, `config.user`, and `config.workdir` in `buildSandbox` if you need them.
