{
  lib,
  name,
  image,
  contents,
  config,
}:
let
  fail = message: throw "microsandboxTools.buildSandbox: ${message}";
  nonempty = value: builtins.isString value && value != "";
  check =
    option: valid: expected:
    if !(builtins.hasAttr option config) || valid config.${option} then
      true
    else
      fail "config.${option} ${expected}";
in
if !builtins.isString name || builtins.match "[-+._?=A-Za-z0-9]+" name == null then
  fail "name must be a nonempty Nix package name"
else if (image == null) == (contents == null) then
  fail "pass exactly one of image or contents"
else if
  image != null
  && !(
    lib.isDerivation image
    || builtins.isPath image
    || (builtins.isString image && lib.hasPrefix "/" image)
  )
then
  fail "image must be a derivation or an absolute path"
else if contents != null && !builtins.isList contents then
  fail "contents must be a list"
else if !builtins.isAttrs config then
  fail "config must be an attribute set"
else
  check "cmd" (
    value:
    builtins.isList value
    && value != [ ]
    && nonempty (builtins.head value)
    && lib.all builtins.isString value
  ) "must be a nonempty list of strings with an executable"
  && check "net" (
    value:
    lib.elem value [
      null
      "none"
      "public"
      "any"
    ]
  ) "must be none, public, any, or null"
  && check "cpus" (
    value:
    (builtins.isInt value && value > 0)
    || (builtins.isString value && builtins.match "0*[1-9][0-9]*" value != null)
  ) "must be a positive integer"
  && check "memory" nonempty "must be a nonempty size string (for example, 512M)"
  && check "user" nonempty "must be a nonempty string"
  && check "workdir" nonempty "must be a nonempty string"
  && check "ports" (
    value: builtins.isList value && lib.all nonempty value
  ) "must be a list of nonempty port mappings"
  && check "env" (
    value:
    builtins.isAttrs value
    && lib.all (key: key != "" && !(lib.hasInfix "=" key) && builtins.isString value.${key}) (
      builtins.attrNames value
    )
  ) "must map nonempty names without '=' to strings"
