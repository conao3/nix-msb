{
  lib,
  name,
  image ? null,
  contents ? null,
  config ? { },
  returnError ? false,
}:
let
  prefix = message: "microsandboxTools.buildSandbox: ${message}";
  nonempty = value: builtins.isString value && value != "";
  nonFlag = value: nonempty value && !(lib.hasPrefix "-" value);
  isStoreInput =
    value:
    lib.isDerivation value
    || builtins.isPath value
    || (builtins.isString value && lib.isStorePath value && builtins.hasContext value);
  supportedOptions = [
    "cmd"
    "cpus"
    "env"
    "extraFlags"
    "memory"
    "net"
    "ports"
    "user"
    "workdir"
  ];
  unknownOptions = lib.subtractLists supportedOptions (builtins.attrNames config);
  # A null option is equivalent to an omitted one.
  checkOption =
    option: valid: expected:
    if (config.${option} or null) == null || valid config.${option} then
      null
    else
      prefix "config.${option} ${expected}";
  firstError = lib.findFirst (err: err != null) null;
  error =
    if
      !builtins.isString name
      || builtins.match "[A-Za-z0-9][-+._A-Za-z0-9]*" name == null
      || builtins.stringLength name > 128
    then
      prefix "name must be 1 to 128 characters starting with an ASCII letter or digit and containing only [-+._A-Za-z0-9]"
    else if (image == null) == (contents == null) then
      prefix "pass exactly one of image or contents"
    else if image != null && !(isStoreInput image) then
      prefix "image must be a derivation, a Nix path, or a store path string with context"
    else if contents != null && !builtins.isList contents then
      prefix "contents must be a list"
    else if contents != null && !(lib.all isStoreInput contents) then
      prefix "contents elements must be derivations, Nix paths, or store path strings with context"
    else if !builtins.isAttrs config || lib.isDerivation config then
      prefix "config must be an attribute set"
    else if unknownOptions != [ ] then
      prefix "unknown config option(s): ${lib.concatStringsSep ", " unknownOptions} (supported: ${lib.concatStringsSep ", " supportedOptions})"
    else
      firstError [
        (checkOption "cmd" (
          value:
          builtins.isList value
          && value != [ ]
          && nonempty (builtins.head value)
          && lib.all builtins.isString value
        ) "must be a nonempty list of strings with an executable")
        (checkOption "net" (
          value:
          lib.elem value [
            "none"
            "public"
            "any"
          ]
        ) "must be none, public, any, or null")
        (checkOption "cpus" (
          value:
          (builtins.isInt value && value > 0)
          || (
            builtins.isString value
            && builtins.match "0*[1-9][0-9]*" value != null
            && (builtins.tryEval (lib.toIntBase10 value)).success
          )
        ) "must be a positive integer")
        (checkOption "memory" nonFlag
          "must be a nonempty size string not starting with '-' (for example, 512M)"
        )
        (checkOption "user" nonFlag "must be a nonempty string not starting with '-'")
        (checkOption "workdir" (
          value: nonempty value && lib.hasPrefix "/" value
        ) "must be an absolute path starting with '/'")
        (checkOption "ports" (
          value: builtins.isList value && lib.all nonFlag value
        ) "must be a list of nonempty port mappings not starting with '-'")
        (checkOption "env" (
          value:
          builtins.isAttrs value
          && !(lib.isDerivation value)
          && lib.all (
            key:
            key != "" && !(lib.hasPrefix "-" key) && !(lib.hasInfix "=" key) && builtins.isString value.${key}
          ) (builtins.attrNames value)
        ) "must map nonempty names without '=' or leading '-' to strings")
        (checkOption "extraFlags" (
          value: builtins.isList value && lib.all (flag: nonempty flag && flag != "--") value
        ) "must be a list of nonempty strings other than '--'")
      ];
in
if returnError then
  error
else if error == null then
  true
else
  throw error
