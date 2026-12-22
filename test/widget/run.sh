#!/bin/bash
# Tests OmiWinkBarWidget.qml against stub helpers, in Quickshell instances of
# their own behind the windows. PREV=<dir> also runs the crash cases on an
# older version. Takes about 45 seconds.
exec python3 -I "$(dirname "$(readlink -f "$0")")/test.py" "$@"
