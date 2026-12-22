#!/bin/bash
# Builds the native face. Needs gcc, wayland and wayland-protocols.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
xdg="$(pkg-config --variable=pkgdatadir wayland-protocols)/stable/xdg-shell/xdg-shell.xml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
for x in wlr-layer-shell-unstable-v1.xml viewporter.xml fractional-scale-v1.xml "$xdg"; do
  n="$(basename "$x" .xml)"
  wayland-scanner client-header "$x" "$tmp/$n.h"
  wayland-scanner private-code "$x" "$tmp/$n.c"
done
cc -O3 -fno-math-errno -fno-trapping-math -Wall -Wextra -Wno-unused-parameter -I"$tmp" -o "$tmp/omiwink-face" \
  omiwink-face.c "$tmp"/*.c $(pkg-config --cflags --libs wayland-client) -lm
mv -f "$tmp/omiwink-face" ./omiwink-face
echo "built $PWD/omiwink-face"
