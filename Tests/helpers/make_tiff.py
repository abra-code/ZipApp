"""Write a small TIFF file that declares the size it is told to.

    make_tiff.py <file> <type> <width> <height>

<type> is the TIFF type of the two sizes: 3 is 16-bit, 4 is 32-bit. 16 is 64-bit,
which does not fit in the entry, so the entry holds the value's position; file(1)
prints that position as if it were the size.
"""
import struct
import sys


def main(argv):
    path, kind, width, height = argv[1], int(argv[2]), int(argv[3]), int(argv[4])
    count = 10
    end = 8 + 2 + 12 * count + 4

    def entry(tag, value, kind=3):
        return struct.pack("<HHII", tag, kind, 1, value)

    far = kind == 16
    entries = [entry(256, end if far else width, kind), entry(257, end + 8 if far else height, kind),
               entry(258, 1), entry(259, 1), entry(262, 1), entry(273, end + 16, 4), entry(277, 1),
               entry(278, height, 4), entry(279, 1000, 4), entry(284, 1)]
    with open(path, "wb") as f:
        f.write(b"II*\0" + struct.pack("<IH", 8, count) + b"".join(entries) + struct.pack("<I", 0)
                + struct.pack("<QQ", width, height) + b"\0" * 1000)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
