#!/bin/zsh
cd "$(dirname "$0")"
while [ "$(ls r3/keep 2>/dev/null | wc -l | tr -d ' ')" -lt 192 ]; do sleep 20; done
rm -rf r4
for k in write keep speak move; do
  CLOSE=1 CW=1200 CH=900 /Applications/Blender.app/Contents/MacOS/Blender -b -P scene3.py -- $k $PWD/r4 1200 48 > r4-$k.log 2>&1
  echo "$k $(ls r4/$k | wc -l)"
done
