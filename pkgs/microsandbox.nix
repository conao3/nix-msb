{
  autoPatchelfHook,
  fetchurl,
  lib,
  libcap_ng,
  stdenv,
  versionCheckHook,
}:

let
  version = "0.8.7";

  sources = {
    "x86_64-linux" = {
      url = "https://github.com/superradcompany/microsandbox/releases/download/v${version}/microsandbox-linux-x86_64.tar.gz";
      hash = "sha256-entpFPWLwIBlhbEozpmyYIiyVypCvodTHvRCQoG0JXI=";
    };
    "aarch64-linux" = {
      url = "https://github.com/superradcompany/microsandbox/releases/download/v${version}/microsandbox-linux-aarch64.tar.gz";
      hash = "sha256-Mt8HP2BkW6S+KLEL6sMLR7bqLRUR1CBk78mknN9+rW0=";
    };
  };

  source =
    sources.${stdenv.hostPlatform.system}
      or (throw "microsandbox: unsupported platform ${stdenv.hostPlatform.system}");

  libkrunfwVersion = "5.6.1";
  libkrunfwAbi = "5";
in
stdenv.mkDerivation (finalAttrs: {
  pname = "microsandbox";
  inherit version;

  src = fetchurl {
    inherit (source) url hash;
  };

  __structuredAttrs = true;
  strictDeps = true;

  nativeBuildInputs = [ autoPatchelfHook ];

  buildInputs = [
    libcap_ng
    stdenv.cc.cc.lib
  ];

  sourceRoot = ".";

  appendRunpaths = [ "${placeholder "out"}/lib" ];

  installPhase = ''
    runHook preInstall

    install -Dm755 msb -t $out/bin
    ln -s msb $out/bin/microsandbox

    install -Dm755 libkrunfw.so.${libkrunfwVersion} -t $out/lib
    ln -s libkrunfw.so.${libkrunfwVersion} $out/lib/libkrunfw.so.${libkrunfwAbi}
    ln -s libkrunfw.so.${libkrunfwAbi} $out/lib/libkrunfw.so

    runHook postInstall
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];
  versionCheckProgram = "${placeholder "out"}/bin/msb";
  versionCheckProgramArg = "--version";

  meta = {
    description = "Self-hostable sandbox for running untrusted code in microVMs";
    homepage = "https://microsandbox.dev/";
    changelog = "https://github.com/superradcompany/microsandbox/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.asl20;
    mainProgram = "msb";
    platforms = lib.attrNames sources;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
})
