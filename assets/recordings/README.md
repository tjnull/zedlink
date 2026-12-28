# ZedLink walkthroughs

These silent recordings were made on December 27, 2026 with the OLED gateway, patched Zed **1.33.0**, and **Orbit Notes**, a disposable Python project. The model is a scripted loopback provider. Zed handles the thread, permissions, terminal command and child-agent history.

| Watch | What happens |
| --- | --- |
| [Desktop to phone · 29s](handoff.mp4) | Watch the desktop question and the mobile approval side by side. |
| [Desktop · 28s](desktop-browser.mp4) | Switch between OLED and Light, ask how retries work, then open `src/reconnect.py` in Workspace. |
| [Mobile · 20s](mobile-browser.mp4) | Resume the same thread from a second paired browser, inspect and allow a command, then read the result. |
| [Full walkthrough · 1m 24s](zedlink-in-action.mp4) | Choose a shared conversation, review code, approve the tests and revisit a completed child agent. |

The two short clips use separate Chromium contexts at 1280 × 800 and 390 × 844. The phone viewport uses touch emulation. The recorder checks the desktop response in the second browser and the three-test result in the original native thread. The full walkthrough uses a separate Firefox kiosk and a fresh project. It records the pointer and click cues continuously.

## How the side-by-side preview works

The [handoff video](handoff.mp4) combines the two browser recordings in sequence. The desktop question plays first. Its reply stays on screen while the mobile browser opens the same conversation and requests the tests. Each pane holds a frame while the other plays. The captures were made separately. The [inline GIF](handoff.gif) runs at twice normal speed. A [still frame](handoff.png) is available for reduced motion.

To reproduce the composite after recording both clips, run `bash tools/compose_readme_demo.sh` from the project root. It requires FFmpeg with libx264 and drawtext. Override `FFMPEG` and `ZEDLINK_DEMO_FONT` to select another binary or bold TrueType font.

The same script converts the full recording into a [looping walkthrough](walkthrough.gif) at five frames per second with the original timing. The README uses the poster for readers who prefer reduced motion. Choose the MP4 for playback controls.

## Full walkthrough chapters

| Time | Action |
| --- | --- |
| 0:01 | Choose the reconnect review under Shared |
| 0:07 | Ask Zed about the project |
| 0:15 | Follow the streamed explanation |
| 0:22 | Open the retry function |
| 0:34 | Review and approve `python3 -m unittest -v test_reconnect.py` |
| 0:50 | Ask a child agent to check the policy |
| 1:07 | Reopen the review from Agent history |
| 1:20 | Return to the original chat |

[Chapter timestamps](chapters.json) · [Native demo assertions](native-demo-evidence.json) · [Gateway screenshots](../screenshots/README.md)

## Record locally

Use the [local build and browser test prerequisites](../../wiki/Development.md), a built gateway and patched Zed, Xvfb, Chromium, Firefox, geckodriver, xdotool, imageio-ffmpeg and Playwright with its matching FFmpeg helper. Activate the recording environment first. Run each command separately from the repository root.

```sh
TMPDIR=/var/tmp ZEDLINK_SCREENSHOT_ISOLATED_DISPLAY=1 env -u WAYLAND_DISPLAY \
  xvfb-run -a -s '-screen 0 1280x800x24' \
  python3 tools/record_readme_demo.py --browser-films

TMPDIR=/var/tmp ZEDLINK_SCREENSHOT_ISOLATED_DISPLAY=1 env -u WAYLAND_DISPLAY \
  xvfb-run -a -s '-screen 0 1280x800x24' \
  python3 tools/record_readme_demo.py

TMPDIR=/var/tmp ZEDLINK_SCREENSHOT_ISOLATED_DISPLAY=1 env -u WAYLAND_DISPLAY \
  xvfb-run -a -s '-screen 0 1280x800x24' \
  python3 tools/record_readme_demo.py --home-screens
```

The first command refreshes both short videos and their posters. The second refreshes the long film, poster, chapter list and evidence file. The third captures Home at desktop and phone widths in both themes. Pairing finishes before capture. The recorder uses temporary projects, profiles, gateway state, certificates and credentials. Only run it on a separate virtual display.

These recordings cover browser workflows with a scripted model. Native iOS and Android apps, physical phones, the owner’s model, and external networks require [separate validation](../../wiki/Project-Status.md).

The capture approach draws on [VHS](https://github.com/charmbracelet/vhs), [Gum](https://github.com/charmbracelet/gum) and [asciinema](https://github.com/asciinema) for deliberate pacing and reproducible examples.
