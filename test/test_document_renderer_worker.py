"""What the document renderer's worker does without its container."""

import contextlib
import io
from pathlib import Path
import runpy
import tarfile
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

PROGRAM = Path(__file__).resolve().parents[1] / "assets/document-renderer/worker.py"
WORKER = runpy.run_path(str(PROGRAM))
INLINE = runpy.run_path(str(PROGRAM.with_name("hwpx_inline.py")))

TABLE = "{urn:oasis:names:tc:opendocument:xmlns:table:1.0}"
HP = "{http://www.hancom.co.kr/hwpml/2011/paragraph}"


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
        self.assertEqual(control(b'{"section":0,"paragraph":6,"ctrl":3}', 6), 3)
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


if __name__ == "__main__":
    unittest.main()
