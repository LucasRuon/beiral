"""Read persisted Finder layout from the DS_Store buddy allocator and B-tree."""
import plistlib
import re
import struct


class Reader:
    def __init__(self, data):
        self.data, self.position = data, 0

    def take(self, size):
        end = self.position + size
        if size < 0 or end > len(self.data):
            raise ValueError("Truncated DS_Store record")
        value = self.data[self.position:end]
        self.position = end
        return value

    def uint(self):
        return struct.unpack(">I", self.take(4))[0]


def read_records(data):
    header = Reader(data)
    if header.take(8) != b"\x00\x00\x00\x01Bud1":
        raise ValueError("Invalid DS_Store header")
    offset, size, duplicate = header.uint(), header.uint(), header.uint()
    if offset != duplicate or offset + 4 + size > len(data):
        raise ValueError("Invalid DS_Store allocator")
    allocator = Reader(data[offset + 4:offset + 4 + size])
    count = allocator.uint()
    allocator.uint()
    addresses = [allocator.uint() for _ in range(count)]
    allocator.take(((-count) % 256) * 4)
    directory = {}
    for _ in range(allocator.uint()):
        name = allocator.take(allocator.take(1)[0]).decode("ascii")
        directory[name] = allocator.uint()

    def block(number):
        if number >= len(addresses):
            raise ValueError("Invalid DS_Store block number")
        address = addresses[number]
        start, length = (address & ~31) + 4, 1 << (address & 31)
        if start + length > len(data):
            raise ValueError("Truncated DS_Store block")
        return Reader(data[start:start + length])

    tree = block(directory["DSDB"])
    root, levels, expected, nodes = tree.uint(), tree.uint(), tree.uint(), tree.uint()
    tree.uint()
    records, visited = {}, set()

    def visit(number, depth):
        if number in visited or depth > levels:
            raise ValueError("Invalid DS_Store tree")
        visited.add(number)
        node = block(number)
        rightmost, entries = node.uint(), node.uint()
        for _ in range(entries):
            if rightmost:
                visit(node.uint(), depth + 1)
            name = node.take(node.uint() * 2).decode("utf-16be")
            code, kind = node.take(4), node.take(4)
            if kind == b"blob":
                value = node.take(node.uint())
            elif kind == b"ustr":
                value = node.take(node.uint() * 2).decode("utf-16be")
            elif kind in (b"long", b"shor"):
                value = node.uint()
            elif kind == b"bool":
                value = bool(node.take(1)[0])
            elif kind == b"type":
                value = node.take(4)
            elif kind in (b"comp", b"dutc"):
                value = node.take(8)
            else:
                raise ValueError(f"Unsupported DS_Store record type: {kind!r}")
            key = (name, code.decode("ascii"))
            if key in records:
                raise ValueError("Duplicate DS_Store record")
            records[key] = value
        if rightmost:
            visit(rightmost, depth + 1)

    visit(root, 0)
    if len(records) != expected or len(visited) != nodes:
        raise ValueError("Incomplete DS_Store tree")
    return records


def read_layout(data):
    records = read_records(data)
    window = plistlib.loads(records[".", "bwsp"])
    view = plistlib.loads(records[".", "icvp"])
    bounds = tuple(map(int, re.findall(r"-?\d+", window["WindowBounds"])))
    if len(bounds) != 4:
        raise ValueError("Invalid Finder window bounds")
    positions = {name: struct.unpack(">II", value[:8])
                 for (name, code), value in records.items() if code == "Iloc"}
    return {"bounds": bounds, "icon_size": view["iconSize"],
            "text_size": view["textSize"], "labels_below": view["labelOnBottom"],
            "positions": positions}


def assert_layout(layout):
    # Finder stores the origin from the bottom of the screen, so only the size is portable.
    assert layout["bounds"][2:] == (660, 432), f"Unexpected window size: {layout['bounds']}"
    assert layout["icon_size"] == 96, layout
    expected = {"Beiral.app": (130, 149), "Applications": (530, 149),
                "Read Me - Leia-me.txt": (330, 246)}
    for name, position in expected.items():
        assert layout["positions"][name] == position, (name, layout["positions"])
    assert layout["labels_below"] and layout["text_size"] == 12, layout

    # Finder's 432-point outer window includes a 32-point title bar.
    # These conservative text rectangles use top-left coordinates in the
    # 660x400 background, including font ascent and descent:
    # BEIRAL, Drag to Applications, and the first-launch guide footer.
    text_rectangles = [(36, 40, 150, 75), (235, 70, 420, 95), (197, 350, 465, 375)]
    content_width, content_height = 660, 400
    for name, (x, y) in expected.items():
        # Finder labels may wrap to two lines. Reserve a 200x36 label region
        # below each 96-point icon, plus 4 points of padding around the icon.
        rectangles = [(x - 52, y - 52, x + 52, y + 52),
                      (x - 100, y + 48, x + 100, y + 84)]
        for left, top, right, bottom in rectangles:
            assert 0 <= left < right <= content_width and 0 <= top < bottom <= content_height, name
            for tx1, ty1, tx2, ty2 in text_rectangles:
                assert right <= tx1 or tx2 <= left or bottom <= ty1 or ty2 <= top, (
                    f"{name} overlaps background text", (left, top, right, bottom), (tx1, ty1, tx2, ty2))


if __name__ == "__main__":
    import sys
    try:
        with open(sys.argv[1], "rb") as store:
            assert_layout(read_layout(store.read()))
    except (AssertionError, KeyError, OSError, ValueError) as error:
        sys.exit(f"Finder layout: {error!r}")
