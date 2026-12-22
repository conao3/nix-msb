#!/usr/bin/env bash
set -euo pipefail

for cmd in gh curl nix python3 sha256sum tar awk sed; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "missing required command: $cmd" >&2
    exit 1
  fi
done

repo_root=$(cd "$(dirname "$0")/.." && pwd)
nix_file="$repo_root/pkgs/microsandbox.nix"

current=$(sed -n 's/^[[:space:]]*version = "\([^"]*\)";$/\1/p' "$nix_file")
if [[ ! "$current" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "failed to detect unique current version in $nix_file (got '$current')" >&2
  exit 1
fi

latest_tag=$(gh release view -R superradcompany/microsandbox --json tagName --jq '.tagName')
if [[ ! "$latest_tag" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
  echo "unexpected upstream release tag format: '$latest_tag'" >&2
  exit 1
fi
latest="${BASH_REMATCH[1]}"

if [ "$current" = "$latest" ]; then
  echo "microsandbox: up to date ($current)"
  exit 0
fi

tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT

base_url="https://github.com/superradcompany/microsandbox/releases/download/${latest_tag}"
curl -fsSL "${base_url}/checksums.sha256" -o "$tmpdir/checksums.sha256"

extract_sha256() {
  local filename=$1
  local matches count
  matches=$(awk -v target="$filename" '
    NF >= 2 {
      name = $2
      sub(/\r$/, "", name)
      sub(/^\*/, "", name)
      if (name == target) {
        print $1
      }
    }
  ' "$tmpdir/checksums.sha256")
  count=$(printf '%s\n' "$matches" | sed '/^$/d' | wc -l)
  if [ "$count" -ne 1 ] || [[ ! "$matches" =~ ^[0-9A-Fa-f]{64}$ ]]; then
    echo "expected exactly 1 valid SHA-256 entry for $filename in $latest_tag (got $count)" >&2
    exit 1
  fi
  printf '%s\n' "$matches"
}

x86_archive="microsandbox-linux-x86_64.tar.gz"
arm_archive="microsandbox-linux-aarch64.tar.gz"
hex_x86=$(extract_sha256 "$x86_archive")
hex_arm=$(extract_sha256 "$arm_archive")

curl -fsSL "${base_url}/${x86_archive}" -o "$tmpdir/${x86_archive}"
curl -fsSL "${base_url}/${arm_archive}" -o "$tmpdir/${arm_archive}"
if ! (
  cd "$tmpdir"
  printf '%s  %s\n' \
    "$hex_x86" "$x86_archive" \
    "$hex_arm" "$arm_archive" \
    | sha256sum -c --status
); then
  echo "SHA-256 checksum verification failed for $latest_tag tarballs" >&2
  exit 1
fi

sri_x86=$(nix hash convert --hash-algo sha256 --to sri "$hex_x86")
sri_arm=$(nix hash convert --hash-algo sha256 --to sri "$hex_arm")

detect_krunfw() {
  local tarball=$1
  local entries line matches=()
  entries=$(tar -tzf "$tarball")
  while IFS= read -r line; do
    if [[ "$line" =~ (^|/)libkrunfw\.so\.([0-9]+\.[0-9]+(\.[0-9]+)*)$ ]]; then
      matches+=("${BASH_REMATCH[2]}")
    fi
  done <<< "$entries"
  if [ "${#matches[@]}" -ne 1 ]; then
    echo "failed to detect a unique libkrunfw version in $(basename "$tarball") (found ${#matches[@]})" >&2
    exit 1
  fi
  printf '%s\n' "${matches[0]}"
}

krunfw_x86=$(detect_krunfw "$tmpdir/$x86_archive")
krunfw_arm=$(detect_krunfw "$tmpdir/$arm_archive")
if [ "$krunfw_x86" != "$krunfw_arm" ]; then
  echo "libkrunfw version mismatch between x86_64 ($krunfw_x86) and aarch64 ($krunfw_arm)" >&2
  exit 1
fi
krunfw=$krunfw_x86
krunfw_abi="${krunfw%%.*}"

NIX_FILE="$nix_file" LATEST="$latest" \
  SRI_X86="$sri_x86" SRI_ARM="$sri_arm" KRUNFW="$krunfw" KRUNFW_ABI="$krunfw_abi" \
  python3 - <<'PY'
import os
import re
from pathlib import Path


def replace_once(text: str, pattern: str, value: str, label: str, flags: int = 0) -> str:
    updated, count = re.subn(
        pattern,
        lambda m: f"{m.group(1)}{value}{m.group(2)}",
        text,
        flags=flags,
    )
    if count != 1:
        raise SystemExit(f"expected exactly 1 match for {label}, got {count}")
    return updated


path = Path(os.environ["NIX_FILE"])
content = path.read_text()
content = replace_once(content, r'(^\s*version\s*=\s*")[^"]+(";)', os.environ["LATEST"], "version", re.MULTILINE)
content = replace_once(
    content,
    r'("x86_64-linux"\s*=\s*\{\s*url\s*=\s*"[^"]*";\s*hash\s*=\s*")[^"]+(";)',
    os.environ["SRI_X86"],
    "x86_64-linux hash",
)
content = replace_once(
    content,
    r'("aarch64-linux"\s*=\s*\{\s*url\s*=\s*"[^"]*";\s*hash\s*=\s*")[^"]+(";)',
    os.environ["SRI_ARM"],
    "aarch64-linux hash",
)
content = replace_once(
    content,
    r'(^\s*libkrunfwVersion\s*=\s*")[^"]+(";)',
    os.environ["KRUNFW"],
    "libkrunfwVersion",
    re.MULTILINE,
)
content = replace_once(
    content,
    r'(^\s*libkrunfwAbi\s*=\s*")[^"]+(";)',
    os.environ["KRUNFW_ABI"],
    "libkrunfwAbi",
    re.MULTILINE,
)
path.write_text(content)
PY

echo "microsandbox: $current -> $latest (libkrunfw $krunfw)"
