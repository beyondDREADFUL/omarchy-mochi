#!/bin/bash
# Tests the native face: unit tests, then the real program against a made-up
# compositor and cursor. Nothing is shown and no pointer is moved.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
xdg="$(pkg-config --variable=pkgdatadir wayland-protocols)/stable/xdg-shell/xdg-shell.xml"
for x in wlr-layer-shell-unstable-v1.xml viewporter.xml fractional-scale-v1.xml "$xdg"; do
  n="$(basename "$x" .xml)"
  wayland-scanner client-header "$x" "$tmp/$n.h"
  wayland-scanner private-code "$x" "$tmp/$n.c"
done
build() { cc -Wall -Wextra -Wno-unused-parameter -Wno-unused-function -I"$tmp" "$@" "$tmp"/*.c $(pkg-config --cflags --libs wayland-client) -lm; }
san=(-g -O1 -fno-omit-frame-pointer -fsanitize=address,undefined,float-cast-overflow -fno-sanitize-recover=all)
build "${san[@]}" -o "$tmp/unit" test/unit.c &
build "${san[@]}" -o "$tmp/face-san" omiwink-face.c &
build -O3 -fno-math-errno -fno-trapping-math -o "$tmp/face" omiwink-face.c &
for job in $(jobs -p); do wait "$job"; done
status=0
"$tmp/unit" || status=1
python3 test/live.py "$tmp/face" "$tmp/face-san" "$tmp" || status=1
[ $status = 0 ] && echo "all passed" || echo "FAILED"
exit $status
