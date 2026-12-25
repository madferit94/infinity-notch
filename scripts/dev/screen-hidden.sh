#!/bin/bash
# Exit 0 when nobody can see the screen (locked, or the display is asleep), 1 otherwise.
# Outside captures (screencapture -l) fail in that state, and so do synthetic clicks and hit tests in the app's
# windows, so checks that need them report "screen hidden" instead of a failure of the product.
#
# Only the session that owns the console counts: another user's locked background session says nothing about
# the screen in front of us.
if /usr/sbin/ioreg -n Root -d1 2>/dev/null | /usr/bin/python3 -c '
import re, sys
text = sys.stdin.read()
users = re.search(r"\"IOConsoleUsers\" = \((.*)\)\s*$", text, re.M)
sessions = re.findall(r"\{[^{}]*\}", users.group(1)) if users else []
console = [s for s in sessions if "\"kCGSSessionOnConsoleKey\"=Yes" in s]
sys.exit(0 if any("\"CGSSessionScreenIsLocked\"=Yes" in s for s in console) else 1)
'; then exit 0; fi
state="$(/usr/sbin/ioreg -n IODisplayWrangler -r -d1 2>/dev/null | sed -n 's/.*"CurrentPowerState"=\([0-9]*\).*/\1/p' | head -1)"
if [ -n "$state" ] && [ "$state" -lt 4 ]; then exit 0; fi
exit 1
