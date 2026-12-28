#!/usr/bin/env bash
# Build an unsigned archive from a clean local revision. No upload or CI.
set -euo pipefail

if [[ $# -ne 1 || -z "$1" ]]; then
  echo 'Usage: bash tools/package_source.sh NEW_OUTPUT_DIRECTORY' >&2
  exit 2
fi
output="$(realpath -m -- "$1")"
cd "$(dirname "$0")/.."
if [[ "$(git rev-parse --show-toplevel)" != "$(pwd -P)" || -n "$(git status --porcelain --untracked-files=all)" ]]; then
  echo 'Use a clean ZedLink checkout at the reviewed commit.' >&2
  exit 1
fi
case "$output/" in
  "$(pwd -P)/"*) echo 'Choose a directory outside the checkout.' >&2; exit 1 ;;
esac

tree="$(git rev-parse 'HEAD^{tree}')"
name="zedlink-source-$tree"
python3 tools/check_public_release.py
mkdir -- "$output"
git -c tar.umask=0022 archive --format=tar --mtime=2000-01-01T00:00:00Z --prefix="$name/" "$tree" |
  gzip -n -9 > "$output/$name.tar.gz"
cd "$output"
gzip -t "$name.tar.gz"
sha256sum "$name.tar.gz" > SHA256SUMS
sha256sum -c SHA256SUMS
