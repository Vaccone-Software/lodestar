#!/bin/zsh
cd "$(dirname "$0")"
rm -rf r3
for k in markroot write move keep speak; do
  /Applications/Blender.app/Contents/MacOS/Blender -b -P scene3.py -- $k $PWD/r3 2000 64 > r3-$k.log 2>&1
  echo "$k done $(ls r3/$k | wc -l)"
done
