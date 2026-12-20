#!/bin/zsh
# Turns a simulator recording into an App Store app preview:
# H.264 High, 30 fps, ~11 Mbit/s, silent stereo AAC track, letterboxed to the exact size.
#
#   encode-preview.sh in.mov out.mp4 WIDTHxHEIGHT [start-seconds] [duration-seconds]
#
# Accepted portrait sizes: iPhone 886x1920, iPad 1200x1600 (landscape: swap). 15–30 s.
set -euo pipefail
in=$1 out=$2 size=$3 start=${4:-0} dur=${5:-28}
W=${size%x*} H=${size#*x}
# The simulator records only when the screen changes, so a still ending is missing from
# the file: tpad holds the last frame to make up the length.
ffmpeg -hide_banner -loglevel error -y -ss "$start" -i "$in" \
  -f lavfi -t "$dur" -i anullsrc=channel_layout=stereo:sample_rate=48000 \
  -t "$dur" -vf "fps=30,tpad=stop_mode=clone:stop_duration=40,scale=${W}:${H}:force_original_aspect_ratio=decrease:flags=lanczos,pad=${W}:${H}:(ow-iw)/2:(oh-ih)/2:color=black,setsar=1" \
  -map 0:v:0 -map 1:a:0 -c:v libx264 -preset veryfast -profile:v high -level 4.0 -pix_fmt yuv420p \
  -b:v 11M -maxrate 12M -bufsize 24M -c:a aac -b:a 256k -shortest -movflags +faststart "$out"
ffprobe -v error -show_entries stream=codec_name,width,height,r_frame_rate:format=duration -of csv=p=0 "$out" | tr '\n' ' '
echo " -> ${out:t}"
