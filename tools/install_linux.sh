#!/usr/bin/env bash
set -euo pipefail

# The existing task entry point is shared with macOS.
case "$(uname -s)" in
  Darwin)
    xcrun --find clang >/dev/null
    xcrun --find metal >/dev/null
    if [[ -z "${LK_CUSTOM_WEBRTC:-}" || ! -d "$LK_CUSTOM_WEBRTC/include" || ! -d "$LK_CUSTOM_WEBRTC/lib" ]]; then
      printf 'Set LK_CUSTOM_WEBRTC to an existing macOS SDK matching %s.\n' "$(uname -m)" >&2
      exit 1
    fi
    ;;
  Linux) ;;
  *) printf 'This installer supports Unix Zed hosts on Linux and macOS.\n' >&2; exit 1 ;;
esac

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_root="$project_root/zed-source"
patch="$project_root/patches/zed-native-agent-remote-control.patch"
pinned_revision="3b41dc26161f439597e42a189131869c46775d8c"
zed_upstream="https://github.com/zed-industries/zed.git"

if [[ ! -d "$source_root/.git" ]]; then
  if [[ -e "$source_root" ]]; then
    printf 'Refusing to replace existing non-Git path: %s\n' "$source_root" >&2
    exit 1
  fi
  git clone "$zed_upstream" "$source_root"
  git -C "$source_root" checkout --detach "$pinned_revision"
fi

actual_revision="$(git -C "$source_root" rev-parse HEAD)"
if [[ "$actual_revision" != "$pinned_revision" ]] &&
  ! git -C "$source_root" merge-base --is-ancestor "$pinned_revision" "$actual_revision"; then
  printf 'Expected Zed revision %s or a ZedLink branch based on it; found %s. No changes made.\n' \
    "$pinned_revision" "$actual_revision" >&2
  exit 1
fi

if git -C "$source_root" apply --reverse --check "$patch"; then
  printf 'ZedLink source patch is already applied.\n'
elif git -C "$source_root" apply --check "$patch"; then
  git -C "$source_root" apply "$patch"
  printf 'Applied pinned ZedLink source patch.\n'
else
  printf 'Patch cannot be applied cleanly; inspect zed-source before building.\n' >&2
  exit 1
fi

zed_toolchain="$(sed -n 's/^channel = "\([^"]*\)"/\1/p' "$source_root/rust-toolchain.toml")"
if [[ -z "$zed_toolchain" ]] || ! rustup run "$zed_toolchain" rustc --version >/dev/null 2>&1; then
  printf 'Missing required Zed Rust toolchain: %s. Install it outside this repository before building; no toolchain was downloaded.\n' "$zed_toolchain" >&2
  exit 1
fi

if [[ -z "${LK_CUSTOM_WEBRTC:-}" ]]; then
  webrtc_cache="${XDG_CACHE_HOME:-$HOME/.cache}/zedlink-webrtc/linux-x64-release"
  if [[ -f "$webrtc_cache/webrtc.ninja" && -d "$webrtc_cache/include" && -d "$webrtc_cache/lib" ]]; then
    export LK_CUSTOM_WEBRTC="$webrtc_cache"
  else
    printf 'Missing existing WebRTC SDK. Set LK_CUSTOM_WEBRTC to a disk-backed SDK outside the project; no SDK was downloaded.\n' >&2
    exit 1
  fi
fi

CARGO_BUILD_JOBS=1 CARGO_INCREMENTAL=0 RUSTUP_TOOLCHAIN="$zed_toolchain" cargo build --manifest-path "$source_root/Cargo.toml" -p zed --locked -j 1
RUSTUP_TOOLCHAIN=stable cargo build --manifest-path "$project_root/gateway/Cargo.toml" --locked -j 1
printf 'Built patched Zed and ZedLink gateway. Open ZedLink: Configure in Zed.\n'
