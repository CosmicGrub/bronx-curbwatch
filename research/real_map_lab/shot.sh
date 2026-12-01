#!/bin/bash
# usage: shot.sh name 'hash' [w h]
W=${3:-560};H=${4:-900}
timeout 90 google-chrome --headless=new --no-sandbox --use-angle=swiftshader --enable-unsafe-swiftshader --ignore-gpu-blocklist --window-size=$W,$H --virtual-time-budget=${BUD:-6000} --hide-scrollbars --screenshot=./shots/$1.png "file://./realmap.html#$2" >/dev/null 2>&1
ls -la ./shots/$1.png
