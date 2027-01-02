"""Inspect the attachment produced by the opt-in GitHub-hosted HWPX suite."""

import base64
from collections import Counter
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile
import zlib

HP = "{http://www.hancom.co.kr/hwpml/2011/paragraph}"
HH = "{http://www.hancom.co.kr/hwpml/2011/head}"
HC = "{http://www.hancom.co.kr/hwpml/2011/core}"
SHEET = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
CHART = "{http://schemas.openxmlformats.org/drawingml/2006/chart}"
SLIDE = "{http://schemas.openxmlformats.org/presentationml/2006/main}"
WORD = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
INK = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
DRAWING = "{http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing}"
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
    def check_styles(self, header: ET.Element, section: ET.Element, pictures: list[int]) -> None:
        table, = header.iter(HH + "charProperties")
        shapes = {s.attrib["id"]: s for s in table.findall(HH + "charPr")}
        self.assertEqual(int(table.attrib["itemCnt"]), len(shapes))

        def face(paragraph: ET.Element, text: str) -> tuple[bool, bool]:
            node, = [
                r for r in paragraph.findall(HP + "run")
                if any(t.text == text for t in r.findall(HP + "t"))
            ]
            style = shapes[node.attrib["charPrIDRef"]]
            return style.find(HH + "bold") is not None, style.find(HH + "italic") is not None

        paragraphs = section.findall(HP + "p")
        self.assertEqual(face(paragraphs[1], "요약"), (True, True))
        self.assertEqual(face(paragraphs[pictures[1] - 1], "같은 설명"), (False, False))
        self.assertEqual(face(paragraphs[pictures[1]], "같은 설명"), (True, False))
        cells = [p for tc in section.iter(HP + "tc") for p in tc.iter(HP + "p")]
        self.assertEqual(face(cells[2], "서울"), (True, False))
        self.assertEqual(face(cells[3], "하나"), (False, True))
        story = paragraphs[pictures[-1] + 1]
        self.assertEqual(paragraph_text(story), "오늘 매출 증가 공식 자료")
        self.assertEqual(face(story, "증가"), (True, True))
        self.assertEqual(face(story, "자료"), (True, False))
        ids: set[str] = set()
        for host, expected_url, label in (
            (cells[-1], r"https\://example.org/table;1;0;0;", "둘"),
            (story, r"https\://example.org\:8443/a\;b?x=1&y=2\#part;1;0;0;", "공식 자료"),
        ):
            opened, = host.iter(HP + "fieldBegin")
            closed, = host.iter(HP + "fieldEnd")
            self.assertEqual(opened.get("type"), "HYPERLINK")
            self.assertEqual(opened.attrib["id"], closed.attrib["beginIDRef"])
            self.assertNotIn(opened.attrib["id"], ids)
            ids.add(opened.attrib["id"])
            param, = opened.iter(HP + "stringParam")
            self.assertEqual((param.get("name"), param.text), ("Command", expected_url))
            nodes = list(host.iter())
            content = nodes[nodes.index(opened) + 1:nodes.index(closed)]
            self.assertEqual("".join(t.text or "" for t in content if t.tag == HP + "t"), label)
        self.assertEqual(len(list(section.iter(HP + "fieldBegin"))), 2)
        print("HWPX styles checked on heading, repeated captions, table cells and prose.")
        print("HWPX link fields point to distinct destinations and span exactly their labels.")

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

    def check_page_exports(self, root: Path) -> None:
        """One HTML page, exported by the browser path in every format."""
        width, height = struct.unpack_from(">II", (root / "page.pdf.png").read_bytes(), 16)
        pixels = subprocess.run(
            ["convert", str(root / "page.pdf.png"), "-alpha", "remove", "-depth", "8", "rgb:-"],
            check=True, stdout=subprocess.PIPE,
        ).stdout
        self.assertEqual(len(pixels), width * height * 3)
        for name, color in (("drawing", b"\x7a\x1f\xa2"), ("picture", CHARTS[0][1])):
            self.assertIn(color * 8, pixels, f"the page's {name} is not on the PDF")
        for name in ("page.docx.md", "page.pptx.md", "page.hwpx.md", "page.hwp.md", "page.md"):
            text = (root / name).read_text(encoding="utf-8")
            # The reader of a slide puts a space between a number and the Korean after it.
            joined = "".join(text.split())
            with self.subTest(name):
                # Only the table behind the chart has a row for October.
                for word in ("운영보고", "지점별", "서울", "✅", "12월", "접힌설명", "그림을불러오지못했습니다", "월별건수", "10월", "요일별건수"):
                    self.assertIn(word, joined)
                self.assertNotIn("매출12억", text)
                lines = ["".join(line.split()) for line in text.splitlines()]
                self.assertTrue(any("읽는데5분·대상지점장" in line for line in lines), "a row of the page was cut into lines")
                self.assertFalse(any("설명끝남" in line for line in lines), "a column of two lines took in the one beside it")
                for left, right in (("column", "Done"), ("Corner", "Marker")):
                    self.assertIn(left, joined)
                    self.assertIn(right, joined)
                    self.assertFalse(any(left in line and right in line for line in lines))
                self.assertTrue(any("이김비김이김" in line.replace("*", "") for line in lines), "a row of dots was cut into lines")
                self.assertIn("중앙값________만원", joined.replace("\\", ""), "the reader has no place to write the answer")
                for word in ("세번째라서맞습니다", "다시늘어놓아봅시다"):
                    self.assertIn(word, joined)
                self.assertNotIn("숫자를넣고", joined, "a document tells its reader to press a key")
                self.assertNotIn("그림위이름", joined, "a name on a picture came out as text too")
                self.assertNotIn("스크립트", text)
                # The table behind a chart is out of the way of a reader, and a text file has no end to send it to.
                before, heading, after = joined.partition("차트의숫자")
                self.assertEqual((heading != "", "10월" in before), (name != "page.md", name == "page.md"))
                if heading:
                    self.assertIn("10월", after)
                # What the author folded stays where it was, in one part with the name that the author gave it.
                # The reader of a slide tells its table before its text.
                part = next(part for part in before.split("##") if "16시" in part)
                self.assertRegex(part, "표보기.단위:건")
                self.assertNotIn("원본데이터표", joined, "a document has no part that unfolds")
        sheet = (root / "page.xlsx.md").read_text(encoding="utf-8")
        for word in ("지점", "12월", "서울", "✅"):
            self.assertIn(word, sheet)
        pictures = re.findall(r"data:image/png;base64,([A-Za-z0-9+/=]+)", (root / "page.md").read_text(encoding="utf-8"))
        self.assertEqual(len(pictures), 6)
        # The drawing, the stored picture, two charts, the picture with a name on it and one more chart.
        # Of the first four, only a chart has axes and words in it.
        measured = [
            subprocess.run(
                ["convert", "png:-", "-format", "%k %w", "info:-"],
                input=base64.b64decode(picture), check=True, stdout=subprocess.PIPE,
            ).stdout.split()
            for picture in pictures
        ]
        colors, widths = ([int(part) for part in parts] for parts in zip(*measured, strict=True))
        self.assertGreater(min(colors[2:4]), max(colors[:2]), "a chart was not drawn")
        self.assertLess(widths[3], widths[2], "the chart of half a column was not drawn for it")
        named = subprocess.run(
            ["convert", "png:-", "-alpha", "remove", "-depth", "8", "rgb:-"],
            input=base64.b64decode(pictures[4]), check=True, stdout=subprocess.PIPE,
        ).stdout
        for part, color in (("lines", b"\x7a\x1f\xa2"), ("name", b"\x0b\x6b\x57")):
            self.assertIn(color * 8, named, f"the {part} of a picture are not on it")
        page = (root / "page.html").read_text(encoding="utf-8")
        self.assertIn("data:image/png;base64,", page)
        self.assertNotIn("/api/v1/attachments/", page)
        for name, folder in (("page.docx", "word/media/"), ("page.pptx", "ppt/media/"), ("page.hwpx", "BinData/")):
            with zipfile.ZipFile(root / name) as document:
                pictures = [entry for entry in document.namelist() if entry.startswith(folder)]
            self.assertEqual(len(pictures), 6, f"{name}: {pictures}")
        self.check_workbook(root / "page.xlsx")
        self.check_word(root / "page.docx")
        self.check_slides(root / "page.pptx")
        self.check_hangul(root / "page.hwpx")
        self.check_page_that_ends_with_a_table(root)
        self.check_formulas(root / "budget.xlsx")
        self.check_page_that_scrolls(root)
        self.check_look(root)
        long_page = (root / "long.md").read_text(encoding="utf-8")
        self.assertEqual(long_page.count("data:image/png;base64,"), 40, "a chart of the long page is missing")
        print("Exported one HTML page in every format and read each result back.")

    def check_look(self, root: Path) -> None:
        """What a Keeper gets back when it looks at a page it published."""

        def told(name: str) -> dict[str, object]:
            return json.loads((root / f"{name}.json").read_text(encoding="utf-8"))

        bar, scenes = b"\x7a\x1f\xa2", (b"\xc6\x28\x28", b"\x2e\x7d\x32", b"\x15\x65\xc0")
        for screen, size in (("phone", (780, 1688)), ("laptop", (1280, 800)), ("desktop", (1920, 1080))):
            with self.subTest(screen):
                answer = told(f"scenes-{screen}")
                self.assertEqual(
                    (answer["shown"], answer["screens"], answer["wider_than_screen_px"]), ([1, 2, 3], 3, 0)
                )
                for number, scene in enumerate(scenes, 1):
                    picture = root / f"scenes-{screen}-{number}.png"
                    self.assertEqual(struct.unpack_from(">II", picture.read_bytes(), 16), size)
                    pixels = subprocess.run(
                        ["convert", str(picture), "-alpha", "remove", "-depth", "8", "rgb:-"],
                        check=True, stdout=subprocess.PIPE,
                    ).stdout
                    colors = Counter(pixels[at:at + 3] for at in range(0, len(pixels), 3))
                    shows = f"screen {number} shows {[(color.hex(), count) for color, count in colors.most_common(3)]}"
                    self.assertEqual(pixels[:3], bar, f"the bar is not at the top; {shows}")
                    # A veil, a script or another scene would leave less of this color.
                    self.assertGreater(colors[scene], len(pixels) // 3 // 2, shows)
                    self.assertEqual(CHARTS[0][1] * 8 in pixels, number == 2, "the stored picture is on screen 2")
        for name, order in (("slides-laptop", scenes), ("turned-phone", (*scenes, bar)), ("turned-laptop", (*scenes, bar))):
            answer = told(name)
            self.assertEqual(
                (answer["shown"], answer["screens"], answer["wider_than_screen_px"]),
                ([*range(1, len(order) + 1)], len(order), 0),
            )
            for number, scene in enumerate(order, 1):
                corner = subprocess.run(
                    ["convert", str(root / f"{name}-{number}.png"), "-alpha", "remove", "-crop", "1x1+0+0",
                     "-depth", "8", "rgb:-"],
                    check=True, stdout=subprocess.PIPE,
                ).stdout
                self.assertEqual(corner, scene, f"{name}: another scene is on picture {number}")
        # Each card and each slide has a color of its own, and is whole on some picture.
        held = []
        for number in range(1, told("uneven-phone")["screens"] + 1):
            pixels = subprocess.run(
                ["convert", str(root / f"uneven-phone-{number}.png"), "-alpha", "remove", "-depth", "8", "rgb:-"],
                check=True, stdout=subprocess.PIPE,
            ).stdout
            held.append(Counter(pixels[at:at + 3] for at in range(0, len(pixels), 3)))
        for color, area in (
            *((bytes((0x11 * n, 0, 0)), 320 * 200) for n in range(1, 7)),
            *((bytes((0, 0x11 * n, 0)), 390 * 844) for n in range(1, 4)),
        ):
            most = max(picture[color] for picture in held)
            self.assertEqual(most, area * 4, f"#{color.hex()} is not whole on any picture")
        self.assertEqual(told("wide-phone")["wider_than_screen_px"], 700 - 390)
        self.assertNotIn("formulas", told("wide-phone"))
        self.assertEqual(told("wide-phone")["faint_letters"], {"count": 0, "listed": []})
        self.assertEqual(told("wide-phone")["takes_any_answer"], {
            "count": 3,
            "listed": [
                {"label": "명령", "pattern": r"git reset \-\-soft"}, {"label": "합계 원", "pattern": "12"},
                {"label": "까닭", "pattern": "12"},
            ],
        })
        self.assertNotIn("takes_any_answer", told("faint-phone"))
        long_text = "첫 줄만 묻힌 긴 글이 안에서 따로 움직이는 상자에 있다. 가운데로 옮…"
        for screen in ("phone", "laptop"):
            with self.subTest("faint letters", screen=screen):
                faint = told(f"faint-{screen}")["faint_letters"]
                self.assertEqual(faint["count"], 11)
                # How opacity is rounded decides the color, and not that it is the same.
                seen_through = [group for group in faint["listed"] if group["examples"] == ["비치는 글도 뒤가 묻힌다"]]
                self.assertEqual(
                    [(group["colors"], group["contrast"], group["letters"] == group["behind"]) for group in seen_through],
                    [(["light"], 1, True), (["dark"], 1, True)],
                )
                solid = [group for group in faint["listed"] if group not in seen_through]
                self.assertNotIn("stopped", faint)
                self.assertEqual(
                    [
                        (group["colors"], group["letters"], group["behind"], group["needs"], group.get("screen"),
                         group["texts"], group["examples"])
                        for group in solid
                    ],
                    [
                        (["dark"], "#ffffff", "#ffffff", 4.5, 1, 1, ["바탕과 색이 같은 글"]),
                        (["light", "dark"], "#222222", "#222222", 4.5, 1, 2, ["앞만 보이고 뒤는 묻힌 글", long_text]),
                        (["light", "dark"], "#333333", "#333333", 4.5, 2, 3, ["무늬로 칠한 글", "테두리만 그린 글", "무늬 조각"]),
                        (["light", "dark"], "#fafafa", "#ffffff", 3, 1, 1, ["테두리만 있는 글"]),
                        (["dark"], "#eeeeee", "#ffffff", 4.5, 1, 1, ["밝은 상자에 남은 글"]),
                        (["light", "dark"], "#333333", "#222222", 4.5, 1, 1, ["층 위의 글"]),
                        # No picture shows a screen that the page has in the dark alone.
                        (["dark"], "#888888", "#777777", 4.5, None, 1, ["어두운 화면에만 있는 글"]),
                        (["light", "dark"], "#777777", "#333333", 4.5, 2, 1, ["그림 속 글"]),
                        (["light", "dark"], "#949494", "#ffffff", 4.5, 1, 3, ["흐린 글", "굵은 글", "바탕이 비치는 글"]),
                    ],
                )
                # As WCAG 2.2 computes them from the colors above, cut after two places.
                self.assertEqual([group["contrast"] for group in solid], [1, 1, 1, 1.04, 1.16, 1.25, 1.26, 2.82, 3.03])
        formulas = told("budget-laptop")["formulas"]
        self.assertEqual((formulas["kept"], formulas["problem_count"], formulas["unread"]), (7, 4, 3))
        self.assertEqual(
            [(one["table"], one["cell"], one.get("gives")) for one in formulas["problems"]],
            [("틀린 수식", "B2", "6"), ("틀린 수식", "B3", None), ("안내", "버스 2대, 24명", None), ("안내", "1", None)],
        )

    def check_workbook(self, path: Path) -> None:
        with zipfile.ZipFile(path) as book:
            names = [sheet.get("name") for sheet in ET.fromstring(book.read("xl/workbook.xml")).iter(SHEET + "sheet")]
            self.assertEqual(names, ["안내", "지점별", "채널별", "월별 건수", "요일별 건수", "시간대별 건수"])
            words = ["".join(item.itertext()) for item in ET.fromstring(book.read("xl/sharedStrings.xml")).iter(SHEET + "si")]
            text = ET.fromstring(book.read("xl/worksheets/sheet1.xml"))
            channels = ET.fromstring(book.read("xl/worksheets/sheet3.xml"))
            chart, folded = (ET.fromstring(book.read(f"xl/charts/chart{number}.xml")) for number in (1, 3))
            fills = {color.get("rgb") for color in ET.fromstring(book.read("xl/styles.xml")).iter(SHEET + "fgColor")}
        said = {cell.get("r"): words[int(cell.findtext(SHEET + "v", ""))] for cell in text.iter(SHEET + "c") if cell.get("t") == "s"}
        self.assertEqual(said["A1"], "운영 보고")
        self.assertIn("접힌 설명", said.values())
        places = {link.get("ref"): link.get("location") for link in text.iter(SHEET + "hyperlink")}
        self.assertEqual({said[cell]: place for cell, place in places.items()}, {name: f"'{name}'!A1" for name in names[1:]})
        cells = {cell.get("r"): cell for cell in channels.iter(SHEET + "c")}
        value = {place: cell.findtext(SHEET + "v") for place, cell in cells.items()}
        self.assertEqual((cells["B2"].get("t"), value["B2"]), (None, "1042"))
        self.assertEqual((cells["C3"].get("t"), words[int(value["C3"])]), ("s", "0215771234"))
        # A reader that never calculates still shows the stored result.
        self.assertEqual((cells["B4"].findtext(SHEET + "f"), float(value["B4"])), ("SUM(B2:B3)", 1353.0))
        filtered, = channels.iter(SHEET + "autoFilter")
        self.assertEqual(filtered.get("ref"), "A1:C3")
        plotted = [formula.text for formula in chart.iter(CHART + "f")]
        self.assertEqual(plotted, ["'월별 건수'!$B$1", "'월별 건수'!$A$2:$A$3", "'월별 건수'!$B$2:$B$3"])
        # The bars have the color of this chart in the page, and the heads of the tables that of the page.
        bars, = [series.find(f"{CHART}spPr/{INK}solidFill/{INK}srgbClr") for series in chart.iter(CHART + "ser")]
        self.assertEqual(bars.get("val"), "8A2BE2")
        # A table that the author folded has the colors too, and one that is half see-through is what it comes to on paper.
        pale, = [series.find(f"{CHART}spPr/{INK}solidFill/{INK}srgbClr") for series in folded.iter(CHART + "ser")]
        self.assertRegex(pale.get("val"), "^7[EF]7[EF]FF$")
        self.assertIn("FFE7F0EE", fills)
        # The first row of the table is the top bar, and every bar starts at the left.
        directions = [
            [scale.get("val") for scale in axis.iter(CHART + "orientation")]
            for name in ("catAx", "valAx") for axis in chart.iter(CHART + name)
        ]
        self.assertEqual(directions, [["maxMin"], ["minMax"]])

    def check_formulas(self, path: Path) -> None:
        with zipfile.ZipFile(path) as book:
            text, *sheets = [ET.fromstring(book.read(f"xl/worksheets/sheet{number}.xml")) for number in (1, 2, 3)]
            styles = ET.fromstring(book.read("xl/styles.xml"))
            notes = {
                note.get("ref"): "".join(note.itertext())
                for note in ET.fromstring(book.read("xl/comments1.xml")).iter(SHEET + "comment")
            }
        # The total that the text says is the one of the table, and stays so.
        self.assertEqual(
            [(cell.findtext(SHEET + "f"), cell.findtext(SHEET + "v")) for cell in text.iter(SHEET + "c") if cell.find(SHEET + "f") is not None],
            [
                ("\"SORT\"&\"(정렬)한 모두 \"&TEXT('워크숍'!B5,\"#,##0\")&\"원\"", "SORT(정렬)한 모두 1,247,400원"),
                ("TEXT('워크숍'!C3,\"0\")&\"명\"", "24명"),
                ("\"버스 2대, \"&TEXT('워크숍'!C3,\"0\")&\"명\"", "버스 2대, 24명"),
            ],
        )
        kept, refused = [
            {
                cell.get("r"): (cell.findtext(SHEET + "f"), float(cell.findtext(SHEET + "v")))
                for cell in sheet.iter(SHEET + "c") if cell.get("r").startswith("B") and cell.get("t") is None and cell.find(SHEET + "v") is not None
            }
            for sheet in sheets
        ]
        self.assertEqual(kept, {
            "B2": ("C2*D2", 900000.0), "B3": ("C3*D3", 288000.0), "B4": ("ROUND(SUM(B2:B3)*5%,0)", 59400.0),
            "B5": ("SUM(B2:B4)", 1247400.0),
        })
        # The counts and the prices are there to be changed, and the amounts follow them.
        fills = list(styles.find(SHEET + "fills"))
        shapes = [fills[int(shape.get("fillId"))] for shape in styles.find(SHEET + "cellXfs")]
        colors = {
            cell.get("r"): {color.get("rgb") for color in shapes[int(cell.get("s"))].iter(SHEET + "fgColor")}
            for cell in sheets[0].iter(SHEET + "c") if cell.get("r")[1:] in ("2", "3") and cell.get("t") is None
        }
        marked = colors["C2"]
        self.assertEqual(len(marked), 1)
        self.assertEqual(sorted(cell for cell, color in colors.items() if color == marked), ["C2", "C3", "D2", "D3"])
        # The line that says so stays under its table, clear of a chart beside it.
        self.assertEqual([merged.get("ref") for merged in sheets[0].iter(SHEET + "mergeCell")], ["A7:D7"])
        # To sort this table would move the reserve away from the rows it counts.
        self.assertEqual([len(list(sheet.iter(SHEET + "autoFilter"))) for sheet in sheets], [0, 1])
        self.assertEqual(refused, {"B2": (None, 7.0), "B3": (None, 1.0)})
        self.assertEqual(sorted(notes), ["B2", "B3"])
        self.assertIn("=2*3", notes["B2"])
        self.assertIn("HYPERLINK", notes["B3"])

    def word_look(self, path: Path) -> tuple[str, str]:
        """The foot of each page, and the color of a heading of a part."""
        with zipfile.ZipFile(path) as document:
            foot, = ["".join(ET.fromstring(document.read(name)).itertext()) for name in document.namelist() if re.fullmatch(r"word/footer\d+\.xml", name)]
            styles = ET.fromstring(document.read("word/styles.xml"))
        heading, = [style for style in styles.iter(WORD + "style") if style.get(WORD + "styleId") == "Heading2"]
        color, = heading.iter(WORD + "color")
        return foot, color.get(WORD + "val", "")

    def check_hangul(self, path: Path) -> None:
        with zipfile.ZipFile(path) as document:
            header, section = (ET.fromstring(document.read(f"Contents/{part}.xml")) for part in ("header", "section0"))
        letters, lines, borders = ({shape.get("id"): shape for shape in header.iter(HH + kind)} for kind in ("charPr", "paraPr", "borderFill"))
        foot, = section.iter(HP + "footer")
        self.assertTrue("".join(foot.itertext()).startswith("12월 결산"))
        self.assertEqual([number.get("numType") for number in foot.iter(HP + "autoNum")], ["PAGE"])
        headings = [
            paragraph for paragraph in section.findall(HP + "p")
            if lines[paragraph.get("paraPrIDRef")].find(HH + "heading").get("type") == "OUTLINE"
        ]
        self.assertIn("#0B6B57", {letters[run.get("charPrIDRef")].get("textColor") for paragraph in headings for run in paragraph.iter(HP + "run")})
        margin = next(section.iter(HP + "pagePr")).find(HP + "margin")
        room = int(next(section.iter(HP + "pagePr")).get("width")) - int(margin.get("left")) - int(margin.get("right"))
        heads = 0
        for table in section.iter(HP + "tbl"):
            self.assertLessEqual(int(table.find(HP + "sz").get("width")), room, "a table is wider than the page")
            taken: set[tuple[int, int]] = set()
            for cell in table.iter(HP + "tc"):
                place, span = cell.find(HP + "cellAddr"), cell.find(HP + "cellSpan")
                row, column = int(place.get("rowAddr")), int(place.get("colAddr"))
                held = {(row + down, column + across) for down in range(int(span.get("rowSpan"))) for across in range(int(span.get("colSpan")))}
                self.assertFalse(held & taken, "two cells of a table in one place")
                taken |= held
                # The color is under the head, which comes again on the next page.
                filled = any(True for _ in borders[cell.get("borderFillIDRef")].iter(HC + "winBrush"))
                self.assertEqual(filled, cell.get("header") == "1")
                heads += filled
            self.assertEqual(len(taken), int(table.get("rowCnt")) * int(table.get("colCnt")), "a place of a table has no cell")
        self.assertGreater(heads, 0)

    def check_word(self, path: Path) -> None:
        with zipfile.ZipFile(path) as document:
            body = ET.fromstring(document.read("word/document.xml"))
            settings = document.read("word/settings.xml").decode("utf-8")
            footers = [name for name in document.namelist() if re.fullmatch(r"word/footer\d+\.xml", name)]
        self.assertIn('compatibilityMode', settings)
        self.assertEqual(len(footers), 1)
        # The title of the page though a heading says something else, and the color it has on paper, not on a dark screen.
        foot, color = self.word_look(path)
        self.assertTrue(foot.startswith("12월 결산"), foot)
        self.assertEqual(color, "0B6B57")
        self.assertEqual(len(list(body.iter(WORD + "footerReference"))), 1)
        # A cell of a Word table cuts off a picture that is wider than itself.
        tables = list(body.iter(WORD + "tbl"))
        self.assertEqual([number for number, held in enumerate(tables) if any(held.iter(WORD + "drawing"))], [])
        channels = tables[1]
        name, count, note = [int(column.get(WORD + "w")) for column in channels.iter(WORD + "gridCol")]
        self.assertGreater(note, 2 * max(name, count), "the columns lost the widths of the page")
        sides = [
            [side.get(WORD + "val") for side in cell.iter(WORD + "jc")]
            for cell in list(channels.iter(WORD + "tr"))[1].iter(WORD + "tc")
        ]
        self.assertIn(sides[1], (["right"], ["end"]))
        self.assertNotIn(sides[0], (["right"], ["end"]))

    def check_slides(self, path: Path) -> None:
        with zipfile.ZipFile(path) as deck:
            read = {name: ET.fromstring(deck.read(name)) for name in deck.namelist() if name.endswith((".xml", ".rels"))}
        theme, main = read["ppt/theme/theme1.xml"], read["ppt/slideMasters/slideMaster1.xml"]
        self.assertEqual(theme.find(f".//{INK}accent2/{INK}srgbClr").get("val"), "0B6B57")
        self.assertTrue("".join(main.itertext()).startswith("12월 결산"))
        size = read["ppt/presentation.xml"].find(f"{SLIDE}sldSz")
        width, height = int(size.get("cx")), int(size.get("cy"))
        slides = [name for name in read if re.fullmatch(r"ppt/slides/slide\d+\.xml", name)]
        self.assertGreater(len(slides), 1)
        for name in slides:
            # pandoc starts a slide without a heading for what it finds no place for.
            kinds = [place.get("type") for place in read[name].iter(SLIDE + "ph")]
            self.assertTrue({"title", "ctrTitle"} & set(kinds), f"{name} has no heading")
            for spot in (*read[name].iter(INK + "xfrm"), *read[name].iter(SLIDE + "xfrm")):
                start, area = spot.find(INK + "off"), spot.find(INK + "ext")
                self.assertLessEqual(int(start.get("x")) + int(area.get("cx")), width, name)
                self.assertLessEqual(int(start.get("y")) + int(area.get("cy")), height, name)

    def check_page_that_scrolls(self, root: Path) -> None:
        def shown(picture: str) -> set[bytes]:
            pixels = subprocess.run(
                ["convert", "png:-", "-alpha", "remove", "-depth", "8", "rgb:-"],
                input=base64.b64decode(picture), check=True, stdout=subprocess.PIPE,
            ).stdout
            return {pixels[at:at + 3] for at in range(0, len(pixels), 3)}

        text = (root / "scrolled.md").read_text(encoding="utf-8")
        pictures = [shown(picture) for picture in re.findall(r"data:image/png;base64,([A-Za-z0-9+/=]+)", text)]
        bar = b"\x7a\x1f\xa2"
        wanted = (
            (bar,), (bar,), (bar,), (b"\xc6\x28\x28",), (b"\x2e\x7d\x32",), (b"\x0b\x6b\x57",), (b"\x15\x65\xc0",),
            (b"\x45\x5a\x64", b"\xd8\x43\x15"), (b"\x5d\x40\x37", b"\x00\x83\x8f"),
        )
        self.assertEqual(len(pictures), len(wanted))
        for number, (colors, held) in enumerate(zip(wanted, pictures, strict=True)):
            with self.subTest(picture=number):
                self.assertLessEqual(set(colors), held, "a part that a reader scrolls to is not on the picture")
                self.assertNotIn(b"\xff\xee\x58", held, "the column beside a picture is on it")
        with zipfile.ZipFile(root / "scrolled.xlsx") as book:
            words = ["".join(item.itertext()).strip() for item in ET.fromstring(book.read("xl/sharedStrings.xml")).iter(SHEET + "si")]
            sheet = ET.fromstring(book.read("xl/worksheets/sheet2.xml"))
        held = {cell.get("r"): words[int(cell.findtext(SHEET + "v", ""))] for cell in sheet.iter(SHEET + "c") if cell.get("t") == "s"}
        self.assertEqual([held.get(place) for place in ("B2", "C2", "B3", "C3")], ["칸 안 아홉", "끝 칸", "칸째 열둘", "끝 칸"])
        with zipfile.ZipFile(root / "scrolled.docx") as document:
            table = next(ET.fromstring(document.read("word/document.xml")).iter(WORD + "tbl"))
        rows = [["".join(cell.itertext()).strip() for cell in row.iter(WORD + "tc")] for row in table.iter(WORD + "tr")]
        self.assertEqual(rows[1:], [["11월", "칸 안 아홉", "끝 칸"], ["12월", "칸째 열둘", "끝 칸"], ["1월", "", "끝 칸"]])
        self.assertEqual([part.get("descr") for part in table.iter(DRAWING + "docPr")], ["막대", "막대", "상승"])

    def check_page_that_ends_with_a_table(self, root: Path) -> None:
        # This page has no title, and no color for the document to take.
        foot, color = self.word_look(root / "ended.docx")
        self.assertTrue(foot.startswith("점검"), foot)
        self.assertEqual(color, "1D4F91")
        text = (root / "ended.md").read_text(encoding="utf-8")
        below = ("표 다음 글", "표 다음 목록")
        for word in ("서울", *below, "끝 칸"):
            self.assertIn(word, text)
        with zipfile.ZipFile(root / "ended.docx") as document:
            body = ET.fromstring(document.read("word/document.xml"))[0]
            styles = ET.fromstring(document.read("word/styles.xml"))
        above = {
            style.get(WORD + "styleId"): int(space.get(WORD + "before", "0"))
            for style in styles.iter(WORD + "style")
            if (space := style.find(f"{WORD}pPr/{WORD}spacing")) is not None
        }
        texts = {"".join(part.itertext()).strip(): part for part in body if part.tag == WORD + "p"}
        for word in below:
            named = texts[word].find(f"{WORD}pPr/{WORD}pStyle").get(WORD + "val")
            self.assertGreaterEqual(above.get(named, 0), 100, f"{word} touches the table")
        self.assertIsNotNone(texts["표 다음 목록"].find(f"{WORD}pPr/{WORD}numPr"), "the list lost its mark")

    def test_draft_export_and_reopen(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, color in CHARTS:
                (root / name).write_bytes(chart_png(color))
            subprocess.run([str(Path(sys.argv[1]).resolve()), str(root)], check=True)
            text = (root / "reopened.md").read_text(encoding="utf-8")
            with zipfile.ZipFile(root / "result.hwpx") as document:
                self.assertIsNone(document.testzip())
                header = ET.fromstring(document.read("Contents/header.xml"))
                section = ET.fromstring(document.read("Contents/section0.xml"))
            self.check_page(root / "page.png")
            self.check_page_exports(root)

        paragraphs = section.findall(HP + "p")
        captions = [paragraph_text(p) for p in paragraphs]
        tables = [i for i, p in enumerate(paragraphs) if p.find(f"{HP}run/{HP}tbl") is not None]
        pictures = [i for i, p in enumerate(paragraphs) if p.find(f"{HP}run/{HP}pic") is not None]
        print(f"Top-level HWPX paragraphs {captions}, tables {tables}, pictures {pictures}")
        self.assertEqual(captions[:2], ["한글 시험", "차례 요약"])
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
        self.check_styles(header, section, pictures)
        for word in ("한글 시험", "서울", "부산", "끝 설명", "증가", "자료", "**그대로**", "[로컬](/relative)", "**코드**"):
            self.assertIn(word, text)
        print("Reopened the attachment through the renderer and read both Korean tables.")


if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0]], verbosity=2)
