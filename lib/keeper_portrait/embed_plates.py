"""Embed square RGB8 PPM paintings and their downsampled levels for small portraits."""

from pathlib import Path
import sys


def read_plate(path):
    magic, dimensions, maximum, pixels = path.read_bytes().split(b"\n", 3)
    width, height = map(int, dimensions.split())
    if (magic != b"P6" or maximum != b"255" or width < 1 or width != height
            or len(pixels) != width * height * 3):
        raise ValueError(f"{path} must be a square binary RGB8 PPM")
    return width, pixels


def halve(edge, pixels):
    reduced = bytearray()
    stride = edge * 3
    for y in range(0, edge, 2):
        for x in range(0, edge, 2):
            start = y * stride + x * 3
            for i in range(start, start + 3):
                total = pixels[i] + pixels[i + 3] + pixels[i + stride] + pixels[i + stride + 3]
                reduced.append((total + 2) // 4)
    return edge // 2, reduced


def emit(path):
    edge, pixels = read_plate(path)
    print(f"let {path.stem} = [|")
    while True:
        data = "".join(ESCAPED[channel] for channel in pixels)
        print(f'  ({edge}, "{data}");')
        if edge % 2:
            break
        edge, pixels = halve(edge, pixels)
    print("|]")


ESCAPED = tuple(f"\\x{value:02x}" for value in range(256))
for argument in sys.argv[1:]:
    emit(Path(argument))
