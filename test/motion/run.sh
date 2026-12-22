#!/bin/bash
# Drives OmiWinkMotion.qml in its own Quickshell, off screen, on a fake clock.
#   run.sh [PREV]   PREV: folder of the version before, to compare with
set -u
here=$(cd "$(dirname "$0")" && pwd)
plugin=$(cd "$here/../.." && pwd)
prev=${1:-$plugin/../prev}
shell=${OMARCHY_SHELL:-/usr/share/omarchy/shell}
dir=$(mktemp -d "${TMPDIR:-/tmp}/omiwink-motion.XXXXXX")
trap 'rm -rf "$dir"' EXIT
ln -s "$shell/Commons" "$shell/Ui" "$dir/"
mkdir "$dir/pet" "$dir/old"
cp "$plugin/OmiWinkMotion.qml" "$dir/pet/"
cp "$here/shell.qml" "$here/Helper.qml" "$dir/"
# Without it, those comparisons are left out.
if [ -f "$prev/OmiWinkMotion.qml" ]; then cp "$prev/OmiWinkMotion.qml" "$dir/old/"; fi
env QT_QPA_PLATFORM=offscreen QT_QPA_PLATFORMTHEME= QS_DISABLE_FILE_WATCHER=1 QS_DISABLE_CRASH_HANDLER=1 \
  timeout -k 2 55 quickshell -n -p "$dir/shell.qml" >"$dir/log" 2>&1
sed 's/\x1b\[[0-9;]*m//g' "$dir/log" >"$dir/plain"
[ -n "${VERBOSE:-}" ] && cat "$dir/plain"
grep -oE '(INFO|FAIL|DONE) .*' "$dir/plain" | sed 's/^INFO //'
# An exception in a handler shows up in the log only.
if grep -E '(Type|Reference|Range|Syntax)Error|[Bb]inding loop|Unable to assign|Failed to load' "$dir/plain"; then exit 1; fi
grep -qE 'DONE [0-9]+ checks, 0 failed' "$dir/plain" || { echo "not finished or failed"; tail -5 "$dir/plain"; exit 1; }
