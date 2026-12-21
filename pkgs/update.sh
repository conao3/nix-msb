#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
nix_file="$repo_root/pkgs/microsandbox.nix"

current=$(sed -n 's/^[[:space:]]*version = "\([^"]*\)";/\1/p' "$nix_file" | head -n 1)
latest_tag=$(gh release view -R superradcompany/microsandbox --json tagName --jq '.tagName')
latest="${latest_tag#v}"

if [ -z "$current" ] || [ -z "$latest" ]; then
  echo "failed to detect version (current=$current, latest=$latest)" >&2
  exit 1
fi

if [ "$current" = "$latest" ]; then
  echo "microsandbox: up to date ($current)"
  exit 0
fi

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

base_url="https://github.com/superradcompany/microsandbox/releases/download/${latest_tag}"
curl -fsSL "${base_url}/checksums.sha256" -o "$tmpdir/checksums.sha256"

hex_x86=$(awk '$2 == "microsandbox-linux-x86_64.tar.gz" { print $1 }' "$tmpdir/checksums.sha256")
hex_arm=$(awk '$2 == "microsandbox-linux-aarch64.tar.gz" { print $1 }' "$tmpdir/checksums.sha256")
if [ -z "$hex_x86" ] || [ -z "$hex_arm" ]; then
  echo "missing linux tarball checksums in $latest_tag" >&2
  exit 1
fi

sri_x86=$(nix hash convert --hash-algo sha256 --to sri "$hex_x86")
sri_arm=$(nix hash convert --hash-algo sha256 --to sri "$hex_arm")

curl -fsSL "${base_url}/microsandbox-linux-x86_64.tar.gz" -o "$tmpdir/x86.tar.gz"
krunfw=$(tar -tzf "$tmpdir/x86.tar.gz" | sed -n 's|^.*/\?libkrunfw\.so\.\([0-9][0-9.]*\)$|\1|p' | head -n 1)
if [ -z "$krunfw" ]; then
  krunfw=$(tar -tzf "$tmpdir/x86.tar.gz" | sed -n 's|^libkrunfw\.so\.\([0-9][0-9.]*\)$|\1|p' | head -n 1)
fi
if [ -z "$krunfw" ]; then
  echo "failed to detect libkrunfw version in tarball" >&2
  exit 1
fi
krunfw_abi="${krunfw%%.*}"

NIX_FILE="$nix_file" CURRENT="$current" LATEST="$latest" \
  SRI_X86="$sri_x86" SRI_ARM="$sri_arm" KRUNFW="$krunfw" KRUNFW_ABI="$krunfw_abi" \
  python3 - <<'PY'
import os, re
from pathlib import Path

p = Path(os.environ["NIX_FILE"])
s = p.read_text()
latest = os.environ["LATEST"]
s = re.sub(r'/releases/download/v[^/]+/microsandbox-linux-x86_64\.tar\.gz',
           f'/releases/download/v{latest}/microsandbox-linux-x86_64.tar.gz', s, count=1)
s = re.sub(r'/releases/download/v[^/]+/microsandbox-linux-aarch64\.tar\.gz',
           f'/releases/download/v{latest}/microsandbox-linux-aarch64.tar.gz', s, count=1)
s = re.sub(r'("x86_64-linux"\s*=\s*\{[^}]*hash\s*=\s*")[^"]+(")',
           rf'\g<1>{os.environ["SRI_X86"]}\2', s, count=1)
s = re.sub(r'("aarch64-linux"\s*=\s*\{[^}]*hash\s*=\s*")[^"]+(")',
           rf'\g<1>{os.environ["SRI_ARM"]}\2', s, count=1)
s = re.sub(r'(libkrunfwVersion\s*=\s*")[^"]+(")', rf'\g<1>{os.environ["KRUNFW"]}\2', s, count=1)
s = re.sub(r'(libkrunfwAbi\s*=\s*")[^"]+(")', rf'\g<1>{os.environ["KRUNFW_ABI"]}\2', s, count=1)
s = re.sub(r'(version\s*=\s*")[^"]+(")', rf'\g<1>{latest}\2', s, count=1)
p.write_text(s)
PY

echo "microsandbox: $current -> $latest (libkrunfw $krunfw)"
