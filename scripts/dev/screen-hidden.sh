#!/bin/bash
# Exit 0 when nobody can see the screen (locked, or the display is asleep), 1 otherwise.
# Outside captures (screencapture -l) fail in that state, and so do synthetic clicks and hit tests in the app's
# windows, so checks that need them report "screen hidden" instead of a failure of the product.
#
# Only the session that owns the console counts: another user's locked background session says nothing about
# the screen in front of us.
if /usr/sbin/ioreg -n Root -d1 2>/dev/null | /usr/bin/python3 -c '
import sys
# ioreg does not promise UTF-8 (a user name may hold other bytes): never fail on decoding.
text = sys.stdin.buffer.read().decode("utf-8", "replace")
start = text.find("\"IOConsoleUsers\"")
line = text[start:text.find("\n", start)] if start >= 0 else ""
# Top-level {...} groups of that line, whatever they nest.
sessions, depth, begin = [], 0, 0
for index, char in enumerate(line):
    if char == "{":
        if depth == 0: begin = index
        depth += 1
    elif char == "}" and depth > 0:
        depth -= 1
        if depth == 0: sessions.append(line[begin:index + 1])
console = [s for s in sessions if "\"kCGSSessionOnConsoleKey\"=Yes" in s]
sys.exit(0 if any("\"CGSSessionScreenIsLocked\"=Yes" in s for s in console) else 1)
'; then exit 0; fi
state="$(/usr/sbin/ioreg -n IODisplayWrangler -r -d1 2>/dev/null | sed -n 's/.*"CurrentPowerState"=\([0-9]*\).*/\1/p' | head -1)"
if [ -n "$state" ] && [ "$state" -lt 4 ]; then exit 0; fi
exit 1
