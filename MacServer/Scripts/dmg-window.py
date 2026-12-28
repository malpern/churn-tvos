"""Writes the disk image's .DS_Store: a small window with Churn on the left and
Applications on the right. Made by hand because asking Finder to do it needs a
permission that an unattended release can't answer."""
import plistlib, struct, sys

WIDTH, HEIGHT, ICON = 540, 340, 128


def record(name, code, kind, data):
    if kind == b"blob":
        data = struct.pack(">I", len(data)) + data
    return struct.pack(">I", len(name)) + name.encode("utf-16-be") + code + kind + data


def place(x, y):
    return struct.pack(">II", x, y) + b"\xff" * 6 + b"\0\0"


def binary(values):
    return plistlib.dumps(values, fmt=plistlib.FMT_BINARY)


window = binary({
    "WindowBounds": "{{240, 200}, {%d, %d}}" % (WIDTH, HEIGHT),
    "ShowSidebar": False, "ContainerShowSidebar": False, "ShowToolbar": False,
    "ShowStatusBar": False, "ShowPathbar": False, "ShowTabView": False,
    "PreviewPaneVisibility": False, "SidebarWidth": 0,
})
icons = binary({
    "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": float(ICON), "textSize": 13.0,
    "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "labelOnBottom": True,
    "showIconPreview": True, "showItemInfo": False, "backgroundType": 1,
    "backgroundColorRed": 1.0, "backgroundColorGreen": 0.96, "backgroundColorBlue": 0.91,
})
# In the order Finder keeps them: by name, then by code.
records = [
    record(".", b"bwsp", b"blob", window),
    record(".", b"icvp", b"blob", icons),
    record(".", b"vSrn", b"long", struct.pack(">I", 1)),
    record("Applications", b"Iloc", b"blob", place(400, 140)),
    record("Churn.app", b"Iloc", b"blob", place(140, 140)),
]

# One leaf, and the allocator that says where it is.
leaf = struct.pack(">II", 0, len(records)) + b"".join(records)
assert len(leaf) <= 4096
tree = struct.pack(">IIIII", 2, 0, len(records), 1, 4096)
blocks = [2048 | 11, 32 | 5, 4096 | 12]
root = struct.pack(">II", len(blocks), 0)
root += b"".join(struct.pack(">I", b) for b in blocks) + b"\0" * 4 * (256 - len(blocks))
root += struct.pack(">I", 1) + b"\x04DSDB" + struct.pack(">I", 1)
for size in range(32):
    free = [1 << size] if size in range(6, 11) or size in range(13, 31) else []
    root += struct.pack(">I", len(free)) + b"".join(struct.pack(">I", f) for f in free)

space = bytearray(8192)
space[0:32] = b"Bud1" + struct.pack(">III", 2048, 2048, 2048) + b"\0" * 16
space[32:32 + len(tree)] = tree
space[2048:2048 + len(root)] = root
space[4096:4096 + len(leaf)] = leaf
with open(sys.argv[1], "wb") as out:
    out.write(b"\0\0\0\1" + space)
