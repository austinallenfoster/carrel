#!/usr/bin/env python3
"""Haint Blue's change to wlroots (sway's graphics library), backend/drm/atomic.c:

When it takes a screen over, wlroots sets the connector's "max bpc" (the most bits per colour
the link may use) from its picture format: 8 for ordinary pictures. Intel's driver starts that
property at its highest (12), and neither the firmware nor the boot screen changes it, so
wlroots' first commit changes it, and the kernel counts any change to it as a connector change:
a full mode set, the laptop panel switched off and on (about a second of black between the
boot screen and sway; seen on a MacBook Air, whose 6-bit panel gets 18 bits a pixel either way).

With this change wlroots leaves a value at or above the one it wants as it is. Lowering it
only ever caps the link; leaving it is what the firmware and the boot screen already run with.
    python3 keep-max-bpc.py backend/drm/atomic.c
"""
import sys

path = sys.argv[1]
src = open(path).read()
old = "\t\tatomic_add(atom, conn->id, conn->props.max_bpc, pick_max_bpc(conn, state->primary_fb));\n"
new = """\t\t// Haint Blue: a value at or above the one wanted stays as it is (lowering it forces a
\t\t// full mode set: the panel switched off and on as the compositor takes the screen over).
\t\tuint64_t want_bpc = pick_max_bpc(conn, state->primary_fb), have_bpc = 0;
\t\tif (!get_drm_prop(drm->fd, conn->id, conn->props.max_bpc, &have_bpc) || have_bpc < want_bpc) {
\t\t\tatomic_add(atom, conn->id, conn->props.max_bpc, want_bpc);
\t\t}
"""
if src.count(old) != 1:
    sys.exit(f"keep-max-bpc: the max bpc line isn't in {path} exactly once; this wlroots differs")
open(path, "w").write(src.replace(old, new))
print(f"keep-max-bpc: {path} changed")
