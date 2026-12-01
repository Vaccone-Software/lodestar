#!/bin/zsh
cd "$(dirname "$0")/.."
for k in "$@"; do
  ffmpeg -y -loglevel error -framerate 24 -start_number 0 -i float/r4/$k/f%04d.png -c:v libvpx-vp9 -pix_fmt yuva420p -crf 32 -b:v 0 -row-mt 1 -deadline good -an doorpages/close-$k.webm
  ffmpeg -y -loglevel error -framerate 24 -start_number 0 -i float/r4/$k/f%04d.png -c:v hevc_videotoolbox -alpha_quality 0.8 -q:v 60 -tag:v hvc1 -movflags +faststart -an doorpages/close-$k.mp4
  cwebp -quiet -q 82 -alpha_q 90 float/r4/$k/f0000.png -o doorpages/close-$k.webp
done
ls -la doorpages/close-*
