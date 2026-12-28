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


def chart_png() -> bytes:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))

    width, height = 32, 16
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    pixels = (b"\0" + b"\x11\x77\x22" * width) * height
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b"")


def paragraph_text(paragraph: ET.Element) -> str:
    return "".join(t.text or "" for t in paragraph.findall(f"{HP}run/{HP}t"))


class DraftRoundtrip(unittest.TestCase):
    def test_draft_export_and_reopen(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "chart.png").write_bytes(chart_png())
            subprocess.run([str(Path(sys.argv[1]).resolve()), str(root)], check=True)
            text = (root / "reopened.md").read_text(encoding="utf-8")
            with zipfile.ZipFile(root / "result.hwpx") as document:
                self.assertIsNone(document.testzip())
                section = ET.fromstring(document.read("Contents/section0.xml"))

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
        for table, picture in zip(tables, pictures[1:], strict=True):
            self.assertLess(table, picture - 1)
            self.assertEqual(captions[picture - 1], captions[picture])
            self.assertNotIn(picture - 1, pictures)
        for word in ("한글 시험", "서울", "부산", "끝 설명"):
            self.assertIn(word, text)
        print("Reopened the attachment through the renderer and read both Korean tables.")


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]], verbosity=2)
