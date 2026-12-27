#!/bin/bash
# Started by the widget when the native face is missing or out of date. Asks first, then builds
# it from the source beside this file. Nothing is downloaded and no password is needed.
# Exits 0 only when the face was built.
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
say() { notify-send -a Mochi "$@"; }

# Asked at most three times for one version, so a no stays a no.
state="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/mochi-setup"
version="$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' ../manifest.json | head -n 1)"
read -r asked times 2>/dev/null < "$state" || true
[[ "$asked" == "$version" && "$times" =~ ^[0-9]$ ]] || times=0
(( times < 3 )) || exit 1
mkdir -p "$(dirname "$state")"
echo "$version $((times + 1))" > "$state"

answer="$(say -t 60000 -A build="Finish setup" -A no="No thanks" "Mochi is almost ready" \
  "Build its small drawing program for hearts, a mouth and less CPU use. Takes a few seconds.")"
[[ "$answer" == no ]] && echo "$version 3" > "$state"
[[ "$answer" == build ]] || exit 1

if out="$(./build.sh 2>&1)"; then
  rm -f "$state"
  say "Mochi is ready" "Try rubbing its face."
else
  echo "$out" >&2
  echo "$version 3" > "$state"
  say "Mochi couldn't finish its setup" "It still works, just simpler. The README shows how to build it by hand."
  exit 1
fi
