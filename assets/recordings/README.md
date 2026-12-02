# Browser recordings

The current walkthrough follows **Orbit Notes**, a disposable Python project, through two separately paired Chromium browser contexts. Both connect to the same exposed native Agent thread in the locally built Zed 1.31.0 through a disposable HTTPS gateway. The model is a scripted loopback provider. Pairing happens before capture.

| Film | What happens on screen |
| --- | --- |
| [Desktop browser](desktop-browser.mp4) | Ask how retries are timed, read the streamed answer, and open `src/reconnect.py` in Workspace. |
| [Mobile browser](mobile-browser.mp4) | Resume the desktop conversation, inspect a pending command, approve it, and read the test result. |

The mobile capture uses a 390 × 844 touch-enabled Chromium viewport. The terminal runs `python3 -m unittest -v test_reconnect.py` inside the disposable project. The recorder checks the native transcript for the three-test result before exporting the mobile film. The poster images are frames from the exported films.

## Reproduce the two films

Use the built gateway and patched Zed binaries, Xvfb, system Chromium, the repository’s Python browser-test dependencies, Pillow, imageio-ffmpeg, and Playwright with its matching FFmpeg helper. If recording dependencies live in a separate environment, activate it or set `PYTHONPATH` first. From the repository root run

```sh
ZEDLINK_SCREENSHOT_ISOLATED_DISPLAY=1 env -u WAYLAND_DISPLAY \
  xvfb-run -a -s '-screen 0 1280x800x24' \
  python3 tools/record_readme_demo.py --browser-films
```

The recorder writes the MP4s and PNGs to this directory. Browser profiles, pairing credentials, TLS keys, and the project live in a temporary directory for the run.

## Earlier native walkthrough

The [archived film](zedlink-in-action.mp4) includes a longer demonstration of native child-agent history. Its original sequence and capture notes follow.

### Archived sequence

1. Choose an exposed conversation.
2. Type a prompt and submit it through the browser.
3. Follow the native thread's streamed response.
4. Open Workspace, browse a folder, and read a source file.
5. Request tests, review the native approval, and allow the command.
6. Delegate a review to a native child agent and open its reader.
7. Revisit the completed child through Agent history.
8. Return to the main conversation.

The recording uses the production browser, HTTPS gateway and maintained native Zed bridge in a disposable **Orbit Notes** project and new profiles. The model is a scripted loopback demo provider: its wording and timing are controlled for the recording. The terminal command actually executes three Python unit tests in that disposable project. Child creation, streaming, approval and history use native Zed paths. This is not a recording of the owner's local GLM or a native iOS/Android app.

Only the isolated kiosk is captured. The owner's desktop, running Zed, urizen project, credentials and operating-system branding are excluded. Pairing is completed before recording so no pairing code appears. The footage is captured continuously at 60 fps, with pointer motion, click cues, and readable pauses. No screenshot slideshow or playback speed-up is used.

### Design references

- [VHS](https://github.com/charmbracelet/vhs): scripted typing, deliberate pauses and reproducible recording sources.
- [Gum](https://github.com/charmbracelet/gum): visible user interaction and focused examples beside the relevant feature.
- [asciinema](https://github.com/asciinema/asciinema): readable playback, explicit recording steps and embedded presentation.

These informed the recording structure; no footage or graphics were copied.

### Original capture environment

These commands document the earlier capture environment and its UI selectors. Use the browser-films command above for the current UI.

```sh
cargo build --manifest-path gateway/Cargo.toml --offline
RUSTUP_TOOLCHAIN=stable cargo build --manifest-path zed-source/Cargo.toml -p zed --offline
ZEDLINK_SCREENSHOT_ISOLATED_DISPLAY=1 env -u WAYLAND_DISPLAY \
  xvfb-run -a -s '-screen 0 1280x800x24' \
  python3 tools/record_readme_demo.py
```

Outputs: `zedlink-in-action.mp4`, `walkthrough-poster.png`, `chapters.json` and `native-demo-evidence.json`. Temporary project files, TLS certificates, model service, gateway state and native/browser profiles are cleaned up. No hosted CI is required. The provenance file contains assertions about this disposable run; it does not stand in for release/device validation.
