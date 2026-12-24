#!/bin/bash
# Exit 0 when nobody can see the screen (locked, or the display is asleep), 1 otherwise.
# Outside captures (screencapture -l) fail in that state, and so do synthetic clicks and hit tests in the app's
# windows, so checks that need them report "screen hidden" instead of a failure of the product.
if /usr/sbin/ioreg -n Root -d1 2>/dev/null | grep -q '"CGSSessionScreenIsLocked"=Yes'; then exit 0; fi
state="$(/usr/sbin/ioreg -n IODisplayWrangler -r -d1 2>/dev/null | sed -n 's/.*"CurrentPowerState"=\([0-9]*\).*/\1/p' | head -1)"
if [ -n "$state" ] && [ "$state" -lt 4 ]; then exit 0; fi
exit 1
