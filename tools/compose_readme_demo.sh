#!/usr/bin/env bash
# Assemble a continuous handoff from the two already-paired, silent browser recordings.
set -euo pipefail
cd "$(dirname "$0")/../assets/recordings"
ffmpeg="${FFMPEG:-ffmpeg}"
font="${ZEDLINK_DEMO_FONT:-/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf}"
test -r "$font"
test -s desktop-browser.mp4 && test -s mobile-browser.mp4

# Hold the desktop reply while the phone opens that same conversation.
# Crop only the desktop sidebar. No replacing or retyping the agent output.
"$ffmpeg" -nostdin -loglevel error -y -threads 2 -i desktop-browser.mp4 -threads 2 -i mobile-browser.mp4 \
  -filter_complex_threads 2 -filter_complex "
    [0:v]trim=start=9:end=18.92,setpts=PTS-STARTPTS,crop=996:800:284:0,
      tpad=stop_mode=clone:stop_duration=20,pad=1456:890:24:66:color=0x10151e[desk];
    [1:v]trim=start=1,setpts=PTS-STARTPTS,scale=370:800:flags=lanczos,setsar=1,
      tpad=start_mode=clone:start_duration=9.92[phone];
    [desk][phone]overlay=1062:66,
      drawbox=x=24:y=26:w=12:h=12:color=0x78acf9:t=fill,
      drawbox=x=1062:y=26:w=12:h=12:color=0x74e0c0:t=fill,
      drawtext=fontfile='$font':text='Desktop browser':fontcolor=white:fontsize=20:x=49:y=24,
      drawtext=fontfile='$font':text='Mobile browser':fontcolor=white:fontsize=20:x=1087:y=24,
      drawtext=fontfile='$font':text='Orbit Notes   /   Demo':fontcolor=0x9caac0:fontsize=17:x=802:y=25,
      format=yuv420p[film]" \
  -map '[film]' -an -t 29 -c:v libx264 -threads 2 -crf 16 -preset fast -movflags +faststart handoff.mp4

"$ffmpeg" -nostdin -loglevel error -y -threads 2 -i handoff.mp4 -filter_threads 2 \
  -vf 'setpts=0.5*PTS,fps=6,scale=1080:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=160:stats_mode=diff[p];[b][p]paletteuse=dither=none:diff_mode=rectangle' \
  -loop 0 handoff.gif
"$ffmpeg" -nostdin -loglevel error -y -threads 2 -ss 28 -i handoff.mp4 \
  -vf 'scale=1080:-2:flags=lanczos' -frames:v 1 -update 1 handoff.png

# Two passes avoid buffering the entire walkthrough while computing the palette.
palette="$(mktemp --suffix=.png)"
trap 'rm -f -- "$palette"' EXIT
"$ffmpeg" -nostdin -loglevel error -y -threads 2 -i zedlink-in-action.mp4 -filter_threads 2 \
  -vf 'fps=5,scale=960:-2:flags=lanczos,palettegen=max_colors=192:stats_mode=diff' -frames:v 1 -update 1 "$palette"
"$ffmpeg" -nostdin -loglevel error -y -threads 2 -i zedlink-in-action.mp4 -i "$palette" -filter_complex_threads 2 \
  -filter_complex '[0:v]fps=5,scale=960:-2:flags=lanczos[clip];[clip][1:v]paletteuse=dither=none:diff_mode=rectangle' \
  -an -loop 0 walkthrough.gif
