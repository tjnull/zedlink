#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pinned_zed_revision="3b41dc26161f439597e42a189131869c46775d8c"

actual_revision="$(git -C "$project_root/zed-source" rev-parse HEAD)"
if [[ "$actual_revision" != "$pinned_zed_revision" ]] &&
  ! git -C "$project_root/zed-source" merge-base --is-ancestor "$pinned_zed_revision" "$actual_revision"; then
  printf 'Expected Zed revision %s or a ZedLink fork branch based on it; got %s\n' \
    "$pinned_zed_revision" "$actual_revision" >&2
  exit 1
fi

zed_toolchain="$(sed -n 's/^channel = "\([^"]*\)"/\1/p' "$project_root/zed-source/rust-toolchain.toml")"
if [[ -z "$zed_toolchain" ]] || ! rustup run "$zed_toolchain" rustc --version >/dev/null 2>&1; then
  printf 'Missing required Zed Rust toolchain: %s. Install it outside this repository before checking; no toolchain was downloaded.\n' "$zed_toolchain" >&2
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

RUSTUP_TOOLCHAIN="$zed_toolchain" cargo fmt --manifest-path "$project_root/zed-source/Cargo.toml" \
  --package acp_thread --package agent --package agent_ui --package settings \
  --package settings_content --package settings_ui -- --check
CARGO_BUILD_JOBS=1 CARGO_INCREMENTAL=0 RUSTUP_TOOLCHAIN="$zed_toolchain" cargo check --manifest-path "$project_root/zed-source/Cargo.toml" \
  -p agent_ui -p settings_ui --offline
git -C "$project_root/zed-source" apply --reverse --check \
  "$project_root/patches/zed-native-agent-remote-control.patch"

cargo test --manifest-path "$project_root/protocol-core/Cargo.toml" --offline
cargo fmt --manifest-path "$project_root/gateway/Cargo.toml" -- --check
cargo check --manifest-path "$project_root/gateway/Cargo.toml" --offline
node --check "$project_root/gateway/web/app.js"
node --check "$project_root/gateway/web/service-worker.js"
node "$project_root/tools/test_web_push_worker.js"
node "$project_root/tools/test_cloudflare_worker.mjs"
python3 -m json.tool "$project_root/.zed/tasks.json" >/dev/null
bash -n "$project_root/tools/install_linux.sh"
bash -n "$project_root/tools/setup_zed_ide.sh"
python3 -m py_compile "$project_root/tools/zedlink_probe_client.py" \
  "$project_root/tools/zedlink_gateway_client.py" \
  "$project_root/tools/launch_patched_zed.py" \
  "$project_root/tools/test_gateway_transport.py" \
  "$project_root/tools/test_native_agent_smoke.py" \
  "$project_root/tools/test_connection_routes.py" \
  "$project_root/tools/connection_support.py" \
  "$project_root/tools/test_connection_support.py" \
  "$project_root/tools/test_ssh_routes.py" \
  "$project_root/tools/test_desktop_launcher.py" \
  "$project_root/tools/test_zed_settings.py" \
  "$project_root/tools/test_tailnet_bind.py" \
  "$project_root/tools/test_moshi_discovery.py" \
  "$project_root/tools/test_native_fixture.py" \
  "$project_root/tools/test_native_cancel.py" \
  "$project_root/tools/test_native_gateway_cancel.py" \
  "$project_root/tools/test_native_debugger.py" \
  "$project_root/tools/test_real_browser_cancel.py" \
  "$project_root/tools/test_native_browser_commands.py" \
  "$project_root/tools/pair_phone.py" \
  "$project_root/tools/zedlink_manager.py" \
  "$project_root/tools/zed_task_installer.py" \
  "$project_root/tools/deterministic_model_fixture.py"
python3 "$project_root/tools/test_desktop_launcher.py"
python3 "$project_root/tools/test_zed_settings.py"
printf 'Linux checks passed. Gateway transport integration requires tools/test_gateway_transport.py with loopback access.\n'
