"""What the document renderer's worker does without its container."""

import contextlib
import io
from pathlib import Path
import runpy
import sys
import tarfile
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

PROGRAM = Path(__file__).resolve().parents[1] / "assets/document-renderer/worker.py"
WORKER = runpy.run_path(str(PROGRAM))
INLINE = runpy.run_path(str(PROGRAM.with_name("hwpx_inline.py")))
# -I leaves the worker's own folder out of the path that its modules share.
sys.path.append(str(PROGRAM.parent))

import page_blocks  # noqa: E402
import page_export  # noqa: E402

TABLE = "{urn:oasis:names:tc:opendocument:xmlns:table:1.0}"
HP = "{http://www.hancom.co.kr/hwpml/2011/paragraph}"


def words(text: str) -> list[dict[str, object]]:
    return [{"t": "Str", "c": text}]


def para(text: str) -> dict[str, object]:
    return {"t": "Para", "c": words(text)}


def table(*rows: list[tuple[int, int, str]], caption: str = "") -> dict[str, object]:
    """A pandoc table whose cells are (rows spanned, columns spanned, text)."""
    empty = ["", [], []]
    body = [[empty, [[empty, {"t": "AlignDefault"}, r, c, [para(text)]] for r, c, text in row]] for row in rows]
    said = [None, [para(caption)] if caption else []]
    return {"t": "Table", "c": [empty, said, [], [empty, []], [[empty, 0, [], body]], [empty, []]]}


def tar_of(entries: list[tarfile.TarInfo]) -> bytes:
    packed = io.BytesIO()
    with tarfile.open(fileobj=packed, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        for entry in entries:
            entry.size = 1 if entry.isfile() else 0
            archive.addfile(entry, io.BytesIO(b"x"))
    return packed.getvalue()


def link(name: str, target: str) -> tarfile.TarInfo:
    entry = tarfile.TarInfo(name)
    entry.type = tarfile.SYMTYPE
    entry.linkname = target
    return entry


class WorkerTests(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def refusal(self, entries: list[tarfile.TarInfo]) -> str:
        workdir = self.root / "work"
        workdir.mkdir(exist_ok=True)
        said = io.StringIO()
        with self.assertRaises(SystemExit) as ended, contextlib.redirect_stderr(said):
            WORKER["extract_export_input_tar"](tar_of(entries), str(workdir))
        self.assertEqual(ended.exception.code, 2)
        self.assertEqual([path for path in self.root.rglob("*") if path.name == "evil"], [])
        return said.getvalue()

    def test_export_input_stays_in_its_folder(self) -> None:
        for entry in (
            tarfile.TarInfo("../evil"),
            tarfile.TarInfo("/evil"),
            tarfile.TarInfo("media/../evil"),
            tarfile.TarInfo("media/deep/evil"),
            tarfile.TarInfo("other/evil"),
            link("evil", "/etc/passwd"),
        ):
            with self.subTest(entry.name, link=entry.linkname):
                self.assertTrue(self.refusal([entry]).startswith("MASC_DOC_REFUSAL:corrupt:"))

    def test_export_input_names_each_file_once(self) -> None:
        twice = [tarfile.TarInfo("document.md"), tarfile.TarInfo("document.md")]
        self.assertIn("duplicate entry", self.refusal(twice))

    def test_export_input_unpacks_the_document_and_its_media(self) -> None:
        entries = [tarfile.TarInfo("document.md"), tarfile.TarInfo("media/a.png")]
        files = WORKER["extract_export_input_tar"](tar_of(entries), str(self.root))
        self.assertEqual(sorted(files), ["document.md", "media/a.png"])
        self.assertEqual((self.root / "media/a.png").read_bytes(), b"x")

    def test_pages_are_in_the_order_of_their_numbers(self) -> None:
        pages = ["p-10.png", "p-2.png", "p-1.png"]
        self.assertEqual(
            sorted(pages, key=WORKER["natural_sort_key"]), ["p-1.png", "p-2.png", "p-10.png"]
        )

    def hwpx(self, *items: str) -> str:
        section = ET.Element("section")
        for item in items:
            run = ET.SubElement(ET.SubElement(section, HP + "p"), HP + "run")
            if item == "table":
                table = ET.SubElement(run, HP + "tbl")
                ET.SubElement(ET.SubElement(table, HP + "tc"), HP + "p")
            elif item:
                ET.SubElement(run, HP + "t").text = item
        path = self.root / "draft.hwpx"
        with zipfile.ZipFile(path, "w") as document:
            document.writestr("Contents/section0.xml", ET.tostring(section))
        return str(path)

    def test_images_count_top_level_paragraphs_including_table_separators(self) -> None:
        path = self.hwpx("제목", "표 앞", "table", "", "table", "", "같음", "같음")
        blocks = ("paragraph", "table", "table", "paragraph", "paragraph")
        positions = WORKER["hwpx_block_positions"](path, True, blocks)
        self.assertEqual(positions, (1, 2, 4, 6, 7))
        self.assertEqual(WORKER["hwpx_picture_position"](positions, blocks, 4), 7)
        for block in (True, -1, 2, 5):
            with self.subTest(block=block), self.assertRaises(SystemExit) as failure:
                with contextlib.redirect_stderr(io.StringIO()):
                    WORKER["hwpx_picture_position"](positions, blocks, block)
            self.assertEqual(failure.exception.code, 2)

    def test_whitespace_title_has_no_paragraph(self) -> None:
        spec = {"title": "　", "blocks": [
            {"type": "paragraph", "text": ""}, {"type": "heading", "text": "뒤", "level": 1},
        ]}
        scaffold, kinds, _ = INLINE["prepare"](spec)
        self.assertEqual(scaffold["title"], "")
        positions = WORKER["hwpx_block_positions"](
            self.hwpx("", "뒤"), bool(scaffold["title"]), kinds
        )
        self.assertEqual(positions, (0, 1))
        for invalid in ({}, {"blocks": [{}]}, {**spec, "title": "\x1c"}):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                INLINE["prepare"](invalid)

    def test_picture_control_must_match_the_requested_paragraph(self) -> None:
        control = WORKER["hwpx_picture_control"]
        placed = b'{"section":0,"paragraph":6,"ctrl":3,"width":7500,"height":1500}'
        self.assertEqual(control(placed, 6), (3, 7500, 1500))
        for result in (
            b'{"section":0,"paragraph":6}', b'{"section":0,"paragraph":6,"ctrl":null}',
            b'{"section":1,"paragraph":6,"ctrl":0}', b'{"section":0,"paragraph":5,"ctrl":1}',
            b'{"section":0,"paragraph":6,"ctrl":false}', b'{"section":0,"paragraph":6,"ctrl":-1}',
            b'not json',
        ):
            with self.subTest(result=result), self.assertRaises(SystemExit) as failure:
                with contextlib.redirect_stderr(io.StringIO()):
                    control(result, 6)
            self.assertEqual(failure.exception.code, 2)

    def test_export_refuses_unexpected_table_layouts_before_inserting_pictures(self) -> None:
        for content in (("table", "글"), ("table", "글", ""), ("글", "", "글"), ("table", "", "글", "추가")):
            with self.subTest(content=content), self.assertRaises(SystemExit) as failure:
                with contextlib.redirect_stderr(io.StringIO()):
                    WORKER["hwpx_block_positions"](self.hwpx(*content), False, ("table", "paragraph"))
            self.assertEqual(failure.exception.code, 2)

    def test_a_cell_cannot_break_its_table(self) -> None:
        table = WORKER["csv_to_markdown_table"]('name,note\na|b,"two\nlines"\nshort\n')
        self.assertEqual(
            table.splitlines(),
            ["| name | note |", "| --- | --- |", "| a\\|b | two lines |", "| short |  |"],
        )

    def test_a_workbook_keeps_its_text_and_gives_each_sheet_a_name(self) -> None:
        long_name = "가" * 40
        path = self.root / "tables.ods"
        WORKER["build_ods_from_tables"](
            [
                {"name": "Sales", "rows": [["<b>&", 7]]},
                {"name": "sales", "rows": []},
                {"name": "a/b", "rows": []},
                {"name": long_name, "rows": []},
                {"name": long_name, "rows": []},
            ],
            str(path),
        )
        with zipfile.ZipFile(path) as book:
            content = ET.fromstring(book.read("content.xml"))
        sheets = list(content.iter(TABLE + "table"))
        names = [sheet.attrib[TABLE + "name"] for sheet in sheets]
        self.assertEqual(
            names, ["Sales", "sales (2)", "a b", "가" * 31, "가" * 27 + " (2)"]
        )
        cells = ["".join(cell.itertext()) for cell in sheets[0].iter(TABLE + "table-cell")]
        self.assertEqual(cells, ["<b>&", "7"])

    def test_formatted_draft_keeps_the_unformatted_scaffold_and_controls(self) -> None:
        def bold(text: str) -> dict[str, object]:
            return {"text": text, "bold": True, "italic": False, "link": None}

        def italic(text: str) -> dict[str, object]:
            return {"text": text, "bold": False, "italic": True, "link": 0}

        url = "https://example.org:8443/한;글?x=1&y=2#끝"
        formatted = {"runs": [bold("한글\t1\u2007234\n"), italic("큰"), italic("길")], "links": [url]}
        row = ["원문", {"runs": [bold("같음")], "links": []}]
        spec = {"blocks": [{"type": "paragraph", "text": formatted}, {"type": "table", "rows": [row]}]}
        plain, kinds, targets = INLINE["prepare"](spec)
        self.assertEqual(kinds, ("paragraph", "table"))
        self.assertEqual(plain["blocks"], [
            {"type": "paragraph", "text": "한글\t1\u2007234\n큰길"},
            {"type": "table", "rows": [["원문", "같음"]]},
        ])
        self.assertEqual(row[1], {"runs": [bold("같음")], "links": []})

        header = """<hh:header xmlns:hh="urn:test">
          <hh:charProperties itemCnt="1"><hh:charPr id="4" height="1550">
            <hh:fontRef hangul="2"/><hh:underline type="NONE"/>
          </hh:charPr></hh:charProperties>
        </hh:header>"""
        section = f"""<section xmlns:hp="{HP[1:-1]}">
          <hp:p><hp:run charPrIDRef="4"><hp:secPr/><hp:pic/>
            <hp:t>한글<hp:tab width="240"/>1<hp:fwSpace/>234<hp:lineBreak/>큰</hp:t>
          </hp:run><hp:run charPrIDRef="4"><hp:t>길</hp:t></hp:run><hp:linesegarray/></hp:p>
          <hp:p><hp:run charPrIDRef="4"><hp:tbl><hp:tr>
            <hp:tc><hp:subList><hp:p><hp:run charPrIDRef="4"><hp:t>원문</hp:t></hp:run></hp:p></hp:subList>
              <hp:cellAddr colAddr="0" rowAddr="0"/></hp:tc>
            <hp:tc><hp:subList><hp:p><hp:run charPrIDRef="4"><hp:t>같음</hp:t></hp:run></hp:p></hp:subList>
              <hp:cellAddr colAddr="1" rowAddr="0"/></hp:tc>
          </hp:tr></hp:tbl></hp:run></hp:p>
          <hp:p/>
        </section>"""
        src, dst = self.root / "base.hwpx", self.root / "formatted.hwpx"
        with zipfile.ZipFile(src, "w") as original:
            original.writestr("mimetype", b"application/hwp+zip", compress_type=zipfile.ZIP_STORED)
            original.writestr("Contents/header.xml", header)
            original.writestr("Contents/section0.xml", section)
            original.writestr("BinData/example.png", b"picture")
        INLINE["write"](str(src), str(dst), (0, 1), targets)
        with zipfile.ZipFile(dst) as document:
            self.assertEqual(document.namelist()[0], "mimetype")
            self.assertEqual(document.getinfo("mimetype").compress_type, zipfile.ZIP_STORED)
            self.assertEqual(document.read("BinData/example.png"), b"picture")
            body = ET.fromstring(document.read("Contents/section0.xml"))
            shapes = ET.fromstring(document.read("Contents/header.xml"))[0]
        hh = "{urn:test}"
        self.assertEqual(shapes.attrib["itemCnt"], "3")
        self.assertIsNone(shapes[0].find(hh + "bold"))
        self.assertEqual([s.attrib["height"] for s in shapes], ["1550"] * 3)
        self.assertEqual([s[0].attrib["hangul"] for s in shapes], ["2"] * 3)
        self.assertIsNotNone(shapes[1].find(hh + "bold"))
        self.assertIsNotNone(shapes[2].find(hh + "italic"))
        self.assertEqual(body[0][-1].tag, HP + "linesegarray")
        for tag in ("pic", "secPr", "fwSpace", "lineBreak"):
            self.assertEqual(len(list(body[0].iter(HP + tag))), 1)
        self.assertEqual(next(body.iter(HP + "tab")).get("width"), "240")
        cells = list(body.iter(HP + "tc"))
        self.assertEqual([next(c.iter(HP + "run")).get("charPrIDRef") for c in cells], ["4", shapes[1].get("id")])
        begin, = body.iter(HP + "fieldBegin")
        end, = body.iter(HP + "fieldEnd")
        self.assertEqual(begin.get("id"), end.get("beginIDRef"))
        self.assertEqual(begin.get("type"), "HYPERLINK")
        param, = begin.iter(HP + "stringParam")
        self.assertEqual(param.get("name"), "Command")
        self.assertEqual(param.text, r"https\://example.org\:8443/한\;글?x=1&y=2\#끝;1;0;0;")
        with self.assertRaises(ValueError):
            INLINE["write"](str(src), str(dst), (2, 1), targets)

    def test_untrusted_fields_cannot_be_activated(self) -> None:
        for url in ("javascript:void(0)", "https://guest@example.org", r"https://ex\a", "/relative"):
            with self.subTest(url=url), self.assertRaises(ValueError):
                INLINE["web_command"](url)
        for link in (False, -1, 1):
            run = {"text": "x", "bold": True, "italic": False, "link": link}
            text = {"runs": [run], "links": ["https://example.org"]}
            with self.subTest(link=link), self.assertRaises(ValueError):
                INLINE["prepare"]({"blocks": [{"type": "paragraph", "text": text}]})

    def test_an_unnumbered_document_keeps_its_heading_levels(self) -> None:
        header = """<hh:head xmlns:hh="urn:test"><hh:refList>
          <hh:paraProperties itemCnt="1"><hh:paraPr id="3"><hh:heading type="OUTLINE" level="1"/></hh:paraPr>
          </hh:paraProperties></hh:refList></hh:head>"""
        section = f"""<section xmlns:hp="{HP[1:-1]}"><hp:p paraPrIDRef="3"><hp:run>
          <hp:secPr outlineShapeIDRef="0"/><hp:t>제목</hp:t></hp:run></hp:p></section>"""
        source, unnumbered, twice = (self.root / name for name in ("a.hwpx", "b.hwpx", "c.hwpx"))
        with zipfile.ZipFile(source, "w") as original:
            original.writestr("Contents/header.xml", header)
            original.writestr("Contents/section0.xml", section)
        INLINE["write_unnumbered"](str(source), str(unnumbered))
        with zipfile.ZipFile(unnumbered) as document:
            shapes = ET.fromstring(document.read("Contents/header.xml"))
            body = ET.fromstring(document.read("Contents/section0.xml"))
        hh = "{urn:test}"
        numbering, = shapes.iter(hh + "numbering")
        self.assertEqual(next(body.iter(HP + "secPr")).get("outlineShapeIDRef"), numbering.get("id"))
        # What a level prints is the text of its paraHead, such as "^1.".
        self.assertEqual("".join(numbering.itertext()).strip(), "")
        levels = {head.get("level") for head in numbering.iter(hh + "paraHead")}
        self.assertIn(next(shapes.iter(hh + "heading")).get("level"), levels)
        with self.assertRaises(ValueError):
            INLINE["write_unnumbered"](str(unnumbered), str(twice))


class PageTests(unittest.TestCase):
    """What a published page becomes once pandoc has read it."""

    def layout(self, *blocks: dict[str, object], **meta: object) -> dict[str, object]:
        document = {"meta": meta, "blocks": list(blocks)}
        return page_blocks.hwpx_spec(document, lambda url: url.startswith("https://"))

    def lines(self, *blocks: dict[str, object]) -> list[object]:
        return [block["text"] for block in self.layout(*blocks)["scaffold"]["blocks"]]

    def test_a_merged_cell_keeps_the_columns_beside_it(self) -> None:
        merged = table([(2, 1, "서울"), (1, 2, "합계")], [(1, 1, "1"), (1, 1, "2")])
        block, = self.layout(merged)["scaffold"]["blocks"]
        self.assertEqual(block["rows"], [["서울", "합계", ""], ["", "1", "2"]])
        # A span cannot reach past the rows that exist.
        past, = self.layout(table([(9, 1, "끝"), (1, 1, "값")]))["scaffold"]["blocks"]
        self.assertEqual(past["rows"], [["끝", "값"]])

    def test_a_nested_list_shows_its_depth_and_marks_each_item_once(self) -> None:
        inner = {"t": "OrderedList", "c": [[3, {}, {}], [[para("안쪽")], [para("다음")]]]}
        outer = {"t": "BulletList", "c": [[para("바깥"), inner, para("이어서")], [para("둘째")]]}
        self.assertEqual(
            self.lines(outer), ["- 바깥", "  3. 안쪽", "  4. 다음", "  이어서", "- 둘째"]
        )

    def test_a_picture_follows_the_text_or_table_that_holds_it(self) -> None:
        shown = {"t": "Image", "c": [["", [], [["width", "320"]]], [], ["media/a.png", ""]]}
        unsized = {"t": "Image", "c": [["", [], []], [], ["media/b.png", ""]]}
        inside = table([(1, 1, "칸")])
        inside["c"][4][0][3][0][1][0][4].append({"t": "Plain", "c": [unsized]})
        spec = self.layout({"t": "Para", "c": [*words("앞"), shown, *words("뒤")]}, inside, para("끝"))
        self.assertEqual(
            [block.get("text", "표") for block in spec["scaffold"]["blocks"]], ["앞뒤", "", "표", "", "끝"]
        )
        self.assertEqual(spec["pictures"], [
            {"block_index": 1, "path": "media/a.png", "width": 320},
            {"block_index": 3, "path": "media/b.png", "width": None},
        ])

    def test_only_an_address_that_opens_becomes_a_link(self) -> None:
        def anchor(url: str) -> dict[str, object]:
            return {"t": "Link", "c": [["", [], []], words("자료"), [url, ""]]}

        followed, plain = self.lines(
            {"t": "Para", "c": [anchor("https://example.org")]}, {"t": "Para", "c": [anchor("#part")]}
        )
        self.assertEqual(followed["links"], ["https://example.org"])
        self.assertEqual(plain, "자료")

    def test_a_page_that_says_nothing_has_no_document(self) -> None:
        self.assertIsNone(self.layout({"t": "Para", "c": []}, {"t": "Div", "c": [["", [], []], []]}))

    def test_an_element_nobody_reads_stops_the_export(self) -> None:
        for block in ({"t": "RawBlock", "c": ["html", "<x>"]},
                      {"t": "Para", "c": [{"t": "RawInline", "c": ["html", "<x>"]}]}):
            with self.subTest(block=block), self.assertRaises(ValueError):
                self.layout(block)

    def test_each_sheet_is_named_by_its_caption_or_the_heading_above(self) -> None:
        heading = {"t": "Header", "c": [2, ["", [], []], words("지점별")]}
        row = [(1, 1, "a")]
        document = {"meta": {}, "blocks": [
            table(row), heading, {"t": "Div", "c": [["", [], []], [table(row)]]}, table(row, caption="요약"),
        ]}
        self.assertEqual([sheet["name"] for sheet in page_blocks.tables(document)], ["Sheet 1", "지점별", "요약"])

    def test_a_slide_gets_each_table_and_picture_as_its_own_block(self) -> None:
        def picture(name: str, alt: str = "") -> dict[str, object]:
            return {"t": "Image", "c": [["", [], []], words(alt), [f"media/{name}.png", ""]]}

        def linked(*inside: dict[str, object]) -> dict[str, object]:
            return {"t": "Link", "c": [["", [], []], list(inside), ["https://example.org", ""]]}

        def figure(caption: str, *inner: dict[str, object]) -> dict[str, object]:
            return {"t": "Figure", "c": [["", [], []], [None, [para(caption)]], list(inner)]}

        def seen(blocks: list[dict[str, object]]) -> list[object]:
            shown: list[object] = []
            for block in blocks:
                match block:
                    case {"t": "Para", "c": [{"t": "Image", "c": [_, alt, [path, _]]}]}:
                        shown.append((path, "".join(word["c"] for word in alt)))
                    case {"t": "Para", "c": [{"t": "Link", "c": [_, [{"t": "Image", "c": [_, _, [path, _]]}], [url, _]]}]}:
                        shown.append((path, url))
                    case {"t": "Header", "c": [level, _, []]}:
                        shown.append(level)
                    case {"t": "Table"}:
                        shown.append([[cell[0]["c"][0]["c"] for cell in row] for row in page_blocks.table_rows(block)])
                    case _:
                        for line in self.lines(block):
                            match line:
                                case {"runs": list(runs), "links": list(links)}:
                                    shown.append(([run["text"] for run in runs], links))
                                case _:
                                    shown.append(line)
            return shown

        held = table([(1, 1, "값")])
        in_cell = table([(1, 1, "칸")])
        in_cell["c"][4][0][3][0][1][0][4].append({"t": "Plain", "c": [picture("cell")]})
        for name, block, expected in (
            ("chart", figure("건수", {"t": "Plain", "c": [picture("chart", "건수")]}, para("원본"), held),
             ["건수", ("media/chart.png", ""), "원본", [["값"]]]),
            ("captioned picture", figure("설명", {"t": "Plain", "c": [picture("a", "다른 말")]}),
             ["설명", ("media/a.png", "다른 말")]),
            ("list", {"t": "BulletList", "c": [[para("가"), held], [para("나")]]}, ["- 가", [["값"]], "- 나"]),
            ("numbered list", {"t": "OrderedList", "c": [[3, {}, {}], [
                [para("가")], [para("나"), held], [{"t": "Plain", "c": [picture("a")]}], [para("라")], [para("마")],
            ]]}, ["3. 가", "4. 나", [["값"]], ("media/a.png", ""), "6. 라", "7. 마"]),
            ("gallery", {"t": "BulletList", "c": [[{"t": "Plain", "c": [picture("a")]}], [{"t": "Plain", "c": [picture("b")]}]]},
             [("media/a.png", ""), ("media/b.png", "")]),
            ("quotation", {"t": "BlockQuote", "c": [held]}, [[["값"]]]),
            ("line of text", {"t": "Para", "c": [*words("앞"), picture("a"), *words("뒤")]}, ["앞뒤", ("media/a.png", "")]),
            ("picture before its text", {"t": "Para", "c": [picture("a"), {"t": "SoftBreak"}, *words("설명")]},
             [("media/a.png", ""), "설명"]),
            ("linked picture", {"t": "Para", "c": [linked(picture("a", "자료"))]}, [("media/a.png", "https://example.org")]),
            ("linked picture in text", {"t": "Para", "c": [*words("앞"), linked(picture("a")), *words("뒤")]},
             ["앞뒤", ("media/a.png", "https://example.org")]),
            ("one link around a picture and its text",
             {"t": "Para", "c": [{"t": "Strong", "c": [linked(picture("a"), *words("설명"))]}, *words("뒤")]},
             [("media/a.png", "https://example.org"), (["설명", "뒤"], ["https://example.org"])]),
            ("a picture between the words of a link", {"t": "Para", "c": [linked(*words("앞"), picture("a"), *words("뒤"))]},
             [(["앞뒤"], ["https://example.org"]), ("media/a.png", "https://example.org")]),
            ("heading with only a picture", {"t": "Header", "c": [2, ["", [], []], [picture("a", "로고")]]},
             [2, ("media/a.png", "로고")]),
            ("table cell", in_cell, [[["칸"]], ("media/cell.png", "")]),
        ):
            with self.subTest(name):
                document = page_blocks.slides({"meta": {}, "blocks": [block, para("끝")]})
                self.assertEqual(seen(document["blocks"]), [*expected, "끝"])

    def test_an_html_file_holds_its_stored_pictures_and_no_others(self) -> None:
        known, unknown = "a" * 64, "b" * 64
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "page.html").write_bytes(
                f"""<img src="/api/v1/attachments/att_{known}?max_px=640">\r
<img src=/api/v1/media/att_{known}><i style="background:url(/api/v1/media/{known})"></i>
<img src="/api/v1/media/{unknown}"><img src="https://example.org/api/v1/media/{known}">""".encode()
            )
            (root / "a.png").write_bytes(b"\x89PNG")
            page = page_export.page_with_pictures(
                {"page.html": str(root / "page.html"), f"media/{known}.png": str(root / "a.png")}
            )
        inside = "data:image/png;base64,iVBORw=="
        self.assertEqual(page, f"""<img src="{inside}">\r
<img src={inside}><i style="background:url({inside})"></i>
<img src="/api/v1/media/{unknown}"><img src="https://example.org/api/v1/media/{known}">""")


if __name__ == "__main__":
    unittest.main()
