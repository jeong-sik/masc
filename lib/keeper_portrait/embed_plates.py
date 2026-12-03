"""Embed RGB8 PPM paintings with mip levels for portraits and landscape scenes."""

from pathlib import Path
import sys


def read_plate(path):
    magic, dimensions, maximum, pixels = path.read_bytes().split(b"\n", 3)
    width, height = map(int, dimensions.split())
    if (magic != b"P6" or maximum != b"255" or min(width, height) < 1
            or len(pixels) != width * height * 3):
        raise ValueError(f"{path} must be a binary RGB8 PPM")
    return width, height, pixels


def halve(width, height, pixels):
    reduced = bytearray()
    for y in range(0, height, 2):
        row_a = y * width
        row_b = min(y + 1, height - 1) * width
        for x in range(0, width, 2):
            right = min(x + 1, width - 1)
            a, b = 3 * (row_a + x), 3 * (row_a + right)
            c, d = 3 * (row_b + x), 3 * (row_b + right)
            for channel in range(3):
                total = pixels[a + channel] + pixels[b + channel] + pixels[c + channel] + pixels[d + channel]
                reduced.append((total + 2) // 4)
    return (width + 1) // 2, (height + 1) // 2, reduced


def emit(path):
    width, height, pixels = read_plate(path)
    print(f"let {path.stem} = [|")
    while True:
        data = "".join(ESCAPED[channel] for channel in pixels)
        print(f'  ({width}, {height}, "{data}");')
        if width == 1 and height == 1:
            break
        width, height, pixels = halve(width, height, pixels)
    print("|]")


ESCAPED = tuple(f"\\x{value:02x}" for value in range(256))
for argument in sys.argv[1:]:
    emit(Path(argument))
