"""Inspect the attachment produced by the opt-in GitHub-hosted HWPX suite."""

from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile
import zlib

HP = "{http://www.hancom.co.kr/hwpml/2011/paragraph}"
CHARTS = (("first.png", b"\xd2\x31\x44"), ("second.png", b"\x11\x77\x22"), ("third.png", b"\x14\x55\xc1"))


def chart_png(color: bytes) -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    width, height = 32, 16
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    pixels = (b"\0" + color * width) * height
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def paragraph_text(paragraph: ET.Element) -> str:
    return "".join(t.text or "" for t in paragraph.findall(f"{HP}run/{HP}t"))


class DraftRoundtrip(unittest.TestCase):
    def check_page(self, path: Path) -> None:
        width, height = struct.unpack_from(">II", path.read_bytes(), 16)
        pixels = subprocess.run(
            ["convert", str(path), "-alpha", "remove", "-depth", "8", "rgb:-"],
            check=True, stdout=subprocess.PIPE,
        ).stdout
        stride = width * 3
        self.assertEqual(len(pixels), stride * height)
        bottom = -1
        for name, color in CHARTS:
            rows = [
                y for y in range(height)
                if color * 2 in pixels[y * stride:(y + 1) * stride]
            ]
            self.assertTrue(rows, f"{name} was not visible on the first page")
            print(f"{name} on {width}x{height} page, rows {rows[0]} through {rows[-1]}")
            self.assertGreater(rows[0], bottom)
            bottom = rows[-1]

    def test_draft_export_and_reopen(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, color in CHARTS:
                (root / name).write_bytes(chart_png(color))
            subprocess.run([str(Path(sys.argv[1]).resolve()), str(root)], check=True)
            text = (root / "reopened.md").read_text(encoding="utf-8")
            with zipfile.ZipFile(root / "result.hwpx") as document:
                self.assertIsNone(document.testzip())
                section = ET.fromstring(document.read("Contents/section0.xml"))
            self.check_page(root / "page.png")

        paragraphs = section.findall(HP + "p")
        captions = [paragraph_text(p) for p in paragraphs]
        tables = [i for i, p in enumerate(paragraphs) if p.find(f"{HP}run/{HP}tbl") is not None]
        pictures = [i for i, p in enumerate(paragraphs) if p.find(f"{HP}run/{HP}pic") is not None]
        print(f"Top-level HWPX paragraphs {captions}, tables {tables}, pictures {pictures}")
        self.assertEqual(captions[:2], ["한글 시험", "차례"])
        self.assertEqual(len(tables), 2)
        self.assertEqual(len(pictures), 3)
        self.assertEqual([captions[i] for i in pictures], ["표 앞", "같은 설명", "끝 설명"])
        self.assertLess(pictures[0], tables[0])
        self.assertLess(pictures[1], tables[1])
        for picture in pictures:
            positions = paragraphs[picture].findall(f"{HP}run/{HP}pic/{HP}pos")
            self.assertEqual([pos.get("treatAsChar") for pos in positions], ["1"])
        for table, picture in zip(tables, pictures[1:], strict=True):
            self.assertLess(table, picture - 1)
            self.assertEqual(captions[picture - 1], captions[picture])
            self.assertNotIn(picture - 1, pictures)
        for word in ("한글 시험", "서울", "부산", "끝 설명"):
            self.assertIn(word, text)
        print("Reopened the attachment through the renderer and read both Korean tables.")


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]], verbosity=2)
