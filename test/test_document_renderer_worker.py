"""What the document renderer's worker does without its container."""

import contextlib
from datetime import date
from decimal import Decimal
import io
import json
import os
import re
from pathlib import Path
import runpy
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest import mock
import xml.etree.ElementTree as ET
import zipfile

PROGRAM = Path(__file__).resolve().parents[1] / "assets/document-renderer/worker.py"
WORKER = runpy.run_path(str(PROGRAM))
# -I leaves the worker's own folder out of the path that its modules share.
sys.path.append(str(PROGRAM.parent))
INLINE = runpy.run_path(str(PROGRAM.with_name("hwpx_inline.py")))

import hwpx_look  # noqa: E402
import page_blocks  # noqa: E402
import page_browser  # noqa: E402
import page_color  # noqa: E402
import page_export  # noqa: E402
import page_letters  # noqa: E402
import page_look  # noqa: E402
import sheet_formula  # noqa: E402
import slide_plan  # noqa: E402
import slide_reference  # noqa: E402
import word_reference  # noqa: E402
import workbook  # noqa: E402

WORD = "{" + word_reference.W + "}"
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

    def test_each_sheet_gets_a_name_that_excel_takes(self) -> None:
        used: set[str] = set()
        long_name = "가" * 40
        names = [
            workbook.sheet_name(name, index, used)
            for index, name in enumerate(["Sales", "sales", "a/b", long_name, long_name, "'인용'", "???"], start=1)
        ]
        self.assertEqual(names, ["Sales", "sales (2)", "a b", "가" * 31, "가" * 27 + " (2)", "인용", "Sheet 7"])

    def test_a_cell_becomes_a_number_only_when_it_reads_back_the_same(self) -> None:
        for text, value, shape in (
            ("742", "742", "0"), ("1,331", "1331", "#,##0"), ("-0.50", "-0.50", "0.00"),
            ("57.8%", "0.578", "0.0%"), ("1,284.5", "1284.5", "#,##0.0"), ("0", "0", "0"),
            ("+5", "5", "+0;-0"), ("+3.2%", "0.032", "+0.0%;-0.0%"),
        ):
            with self.subTest(text):
                self.assertEqual(workbook.read(text), workbook.Number(Decimal(value), shape))
        for text in ("0215771234", "1,33", "12건", "=1+1", "-0", "1e5", "٣", "1234567890123456", "", "-", "2026-02-30", "1900-01-01"):
            with self.subTest(text):
                self.assertEqual(workbook.read(text), text)
        self.assertEqual(workbook.read("2026-10-12"), date(2026, 10, 12))

    def test_a_column_of_codes_stays_text_as_a_whole(self) -> None:
        sheet = workbook.Sheet("지점", [["1", "우편번호", "건수"], ["2025", "06236", "7"], ["2026", "13529"]], head=1)
        self.assertEqual(workbook.read_cells(sheet), [
            ["1", "우편번호", "건수"],
            [workbook.Number(Decimal(2025), "0"), "06236", workbook.Number(Decimal(7), "0")],
            [workbook.Number(Decimal(2026), "0"), "13529", ""],
        ])

    def test_a_total_is_a_formula_only_when_it_is_the_exact_sum(self) -> None:
        def total(*body: str) -> Decimal | None:
            sheet = workbook.Sheet("합계", [["이름", "값"], *(["가", cell] for cell in body), ["합", "?"]], head=1, foot=1)
            return workbook.total(sheet, [[workbook.read(cell) for cell in row] for row in sheet.rows], 1)

        self.assertEqual(total("0.1", "0.2"), Decimal("0.3"))
        self.assertEqual(total("1,000", "", "24"), Decimal(1024))
        self.assertIsNone(total("1", "모름"))
        self.assertIsNone(total("", ""))

    def test_a_formula_is_written_from_what_was_read(self) -> None:
        for source, expected in (
            ("=C3*D3", "C3*D3"), (" = b2 - ( c2 - $d$2 ) ", "B2-(C2-$D$2)"), ("=(B2*C2)+(D2)", "B2*C2+D2"),
            ("=ROUND(SUM(B2:B6)*5%,-3)", "ROUND(SUM(B2:B6)*5%,-3)"), ("=-(A1+1)%", "-(A1+1)%"),
            ("=A1/(B1*C1)", "A1/(B1*C1)"), ("=(-A1)%", "(-A1)%"), ("=SUM(B$6:$A2,3)", "SUM($A2:B$6,3)"),
            ("=max(aa10,min(B1,0.50))", "MAX(AA10,MIN(B1,0.50))"),
        ):
            with self.subTest(source):
                term = sheet_formula.read(source)
                self.assertEqual(sheet_formula.written(term), expected)
                self.assertEqual(sheet_formula.read("=" + expected), term)

    def test_what_the_grammar_does_not_hold_is_not_a_formula(self) -> None:
        for source in (
            "", "C2*D2", "=", "=1+", "=(1", "=1)", "=A1:A2", "=SUM()", "=ROUND(1)", "=ROUND(A1:A2,0)", "=A0", "=ß1", "=１+1",
            '=HYPERLINK("https://example.org")', '=WEBSERVICE("https://example.org")', "=cmd|'/c calc'!A1",
            "=[other.xlsx]Sheet1!A1", "=Sheet2!A1", "=IF(A1,1,2)", "=A1&B1", "=2^3", "=1234567890123456", "=A12345678",
            "=" + "(" * 65 + "1" + ")" * 65, "=" + "(" * 5000, "=1" + "+1" * 5000, f"=SUM({','.join(['1'] * 256)})",
        ):
            with self.subTest(source[:40]), self.assertRaises(sheet_formula.Unworkable):
                sheet_formula.read(source)

    def formulas(self, rows: list[list[str]], written: dict[str, str], foot: int = 0) -> dict[str, object]:
        """What becomes of the formulas of a table under one header row, by the names of their cells."""
        named = {name: sheet_formula.cell_at(name) for name in written}
        sheet = workbook.Sheet(
            "표", rows, head=1, foot=foot, formulas=tuple((named[name].row, named[name].column, said) for name, said in written.items())
        )
        return {
            sheet_formula.address(sheet_formula.Cell(*place)): result.value if isinstance(result, sheet_formula.Kept) else result
            for place, result in workbook.read_formulas(sheet, workbook.read_cells(sheet)).items()
        }

    def test_a_formula_stays_only_when_it_gives_the_number_the_cell_shows(self) -> None:
        budget = [["항목", "금액", "수량", "단가", "비중"], ["버스", "900,000", "2", "450,000", "75.8%"], ["점심", "288,000", "24", "12,000", "24.2%"]]
        total = ["합계", "1,188,000", "", "", ""]
        found = self.formulas(
            [*budget, total], {"B2": "=C2*D2", "B3": "=C3*D3", "E2": "=B2/$B$4", "E3": "=B3/$B$4"}, foot=1
        )
        self.assertEqual(
            {name: found[name] for name in ("B2", "B3", "B4")},
            {"B2": Decimal(900000), "B3": Decimal(288000), "B4": Decimal(1188000)},
        )
        self.assertEqual(found["E2"], Decimal("0.757575757575758"))
        for name, shown, source, gives in (
            ("another number", "7", "=2*3", Decimal(6)), ("fewer decimals", "12", "=C2*1.2", Decimal("2.4")),
            ("the last zero of a percentage", "20.0%", "=203/1000", Decimal("0.203")),
            ("a zero that Excel shows as -0", "0", "=C2*-0.1", Decimal("-0.2")),
        ):
            with self.subTest(name):
                refused = self.formulas([["", "값", "수"], ["가", shown, "2"]], {"B2": source})["B2"]
                self.assertIsInstance(refused, sheet_formula.Refused)
                self.assertEqual(refused.gives, gives)
        for name, shown, source, value in (
            ("rounded as shown", "33.3%", "=1/3", Decimal("0.333333333333333")), ("half away from zero", "-3", "=-2.5", Decimal("-2.5")),
            ("fifteen digits before a rounding", "1", "=ROUND(1/3+1/3+1/3-0.5,0)", Decimal(1)),
            ("a sum passes over words and blanks", "2", "=SUM(A2:A3,C2:C3)", Decimal(2)), ("a blank is zero", "5", "=C3+5", Decimal(5)),
            ("a smallest number of none", "0", "=MIN(A2:A3)", Decimal(0)),
        ):
            with self.subTest(name):
                self.assertEqual(self.formulas([["", "값", "수"], ["가", shown, "2"], ["나", "", ""]], {"B2": source}), {"B2": value})

    def test_a_formula_that_cannot_be_worked_out_leaves_the_shown_number(self) -> None:
        rows = [["이름", "값", "언제"], ["가", "1", "2026-10-12"], ["나", "2", ""], ["다", "3", ""], ["라", "글", ""]]
        for name, cell, source in (
            ("words", "B2", "=A2*1"), ("a date", "B2", "=C2*1"), ("the days of a date", "B2", "=SUM(C2:C3)+1"), ("nothing", "B2", "=1/C3"),
            ("no average", "B2", "=AVERAGE(A2:A3)"), ("no such cell", "B2", "=B9"), ("an area past the table", "B2", "=SUM(B3:B9)"),
            ("itself", "B2", "=B2"), ("a sum with itself", "B4", "=SUM(B2:B4)"), ("words in the cell", "B5", "=1"),
            ("a header", "B1", "=1"), ("too large", "B2", "=ROUND(1,-900000000000000)"),
        ):
            with self.subTest(name):
                self.assertIsInstance(self.formulas(rows, {cell: source})[cell], sheet_formula.Refused)
        # The others count with the number that such a cell shows.
        found = self.formulas(rows, {"B2": "=B3", "B3": "=B2", "B4": "=B2+B3"})
        self.assertEqual([type(found[name]) for name in ("B2", "B3")], [sheet_formula.Refused] * 2)
        self.assertEqual(found["B4"], Decimal(3))

    def test_a_formula_counts_with_what_the_sheet_will_hold(self) -> None:
        rows = [["", "값", "세 배"], ["가", "33", "99"], ["나", "33", "100"], ["다", "33", "99"], ["합", "99", ""]]
        thirds = {f"B{row}": "=100/3" for row in (2, 3, 4)}
        found = self.formulas(rows, {**thirds, "C2": "=B2*3", "C3": "=B3*3"}, foot=1)
        # The page rounds each third to 33, and Excel multiplies and adds up the whole of it.
        self.assertEqual(found["C2"], sheet_formula.Refused("계산한 값이 보이는 숫자와 다릅니다", Decimal(100)))
        self.assertEqual(found["C3"], Decimal(100))
        self.assertNotIn("B5", found)
        # A cell that lost its formula holds the number of the page.
        lost = self.formulas(rows, {"B2": "=100/4", "C2": "=B2*3"}, foot=1)
        self.assertEqual((type(lost["B2"]), lost["C2"], lost["B5"]), (sheet_formula.Refused, Decimal(99), Decimal(99)))

    def test_a_total_that_would_change_is_left_as_a_number(self) -> None:
        rows = [["이름", "값", "몫"], ["가", "1", "0.4"], ["나", "1", "0.4"], ["합", "2", ""]]
        found = self.formulas(rows, {"B2": "=C2+1", "B3": "=C3+1"}, foot=1)
        self.assertEqual(found, {"B2": Decimal("1.4"), "B3": Decimal("1.4")})

    def test_what_the_page_writes_on_a_total_comes_before_the_sum(self) -> None:
        rows = [["이름", "값"], ["가", "1"], ["나", "2"], ["합", "3"]]
        self.assertEqual(self.formulas(rows, {}, foot=1), {"B4": Decimal(3)})
        self.assertIsInstance(self.formulas(rows, {"B4": "=COUNT(B2:B3)+1"}, foot=1)["B4"], sheet_formula.Refused)

    def test_a_running_sum_that_takes_in_its_own_row_is_left_out(self) -> None:
        rows = [["", "값", "합"], *(["가", "1", str(row)] for row in range(1, 6))]
        own = {f"C{row}": f"=SUM(C$2:C{row})" for row in range(2, 7)}
        self.assertEqual({type(result) for result in self.formulas(rows, own).values()}, {sheet_formula.Refused})
        # A cell that only leads into a circle counts with the numbers of the page.
        rows = [["", "값"], ["가", "1"], ["나", "1"], ["다", "2"]]
        found = self.formulas(rows, {"B2": "=B2", "B3": "=B2", "B4": "=B2+B3"})
        self.assertEqual((type(found["B2"]), found["B3"], found["B4"]), (sheet_formula.Refused, Decimal(1), Decimal(2)))

    def test_the_author_is_told_of_every_cell_that_does_not_follow(self) -> None:
        def budget(name: str, total: str, *formulas: tuple[int, int, str]) -> workbook.Sheet:
            rows = [["", "값", "평균"], ["가", "33", "1"], ["나", "33", "3"], ["합", total, "2"]]
            return workbook.Sheet(name, rows, head=1, foot=1, formulas=formulas)

        thirds = ((1, 1, "=100/3"), (2, 1, "=100/3"))
        kept, problems = workbook.check_formulas([
            budget("예산", "66", *thirds), budget("예산", "67", *thirds, (3, 1, "=SUM(B2:B3)")), budget("틀림", "66", (1, 1, "=2*3")),
        ])
        # The last sheet keeps the sum of its shown numbers. An average under no formula is nobody's problem.
        self.assertEqual(kept, 2 + 3 + 1)
        self.assertEqual(
            [(one.sheet, one.cell, one.source, one.gives) for one in problems],
            [("예산", "B4", None, None), ("틀림", "B2", "=2*3", Decimal(6))],
        )
        wrong = budget("틀림", "66", (1, 1, "=2*3"))
        told = workbook.told([wrong] * 60, 63)
        self.assertEqual((told["problem_count"], len(told["problems"])), (60, workbook.MOST_PROBLEMS_TOLD))
        self.assertEqual(told["problems"][0], {"table": "틀림", "cell": "B2", "why": problems[1].why, "formula": "=2*3", "gives": "6"})
        self.assertEqual(told["unread"], 3)

    def test_the_numbers_to_change_are_those_that_formulas_read(self) -> None:
        def changed(*formulas: tuple[int, int, str]) -> set[str]:
            rows = [["항목", "금액", "수량", "단가", "작년"], ["버스", "900", "2", "450", "800"], ["예비비", "50", "", "", "40"],
                    ["합계", "950", "", "", "840"]]
            sheet = workbook.Sheet("예산", rows, head=1, foot=1, formulas=formulas)
            values = workbook.read_cells(sheet)
            found = workbook.inputs(sheet, values, workbook.read_formulas(sheet, values))
            return {sheet_formula.address(sheet_formula.Cell(*place)) for place in found}

        # The reserve is a number that only the sum below it reads.
        self.assertEqual(changed((1, 1, "=C2*D2")), {"C2", "D2", "B3", "E2", "E3"})
        # A page that wrote no formula, or only one that does not hold, asks for no change.
        self.assertEqual(changed(), set())
        self.assertEqual(changed((1, 1, "=C2*3")), set())

    def test_a_line_follows_the_one_cell_that_it_names(self) -> None:
        quote = workbook.Sheet(
            "납품", [["품목", "금액"], ["가", "300"], ["나", "1,200"], ["합계", "1,500"]], head=1, foot=1, formulas=((3, 1, "=B2+B3"),),
        )
        rates = workbook.Sheet("원두's", [["무엇", "값"], ["할인", "3.5%"], ["증감", "-20"]], head=1)

        def said(text: str, source: str, *sheets: workbook.Sheet) -> str | None:
            line = workbook.Words(text, 0, (workbook.Link(0, len(text), source),))
            return workbook.line_formula(line, workbook.fill(list(sheets), [sheet.name for sheet in sheets]))[0]

        both = (quote, rates)
        self.assertEqual(said("1,500원", "='납품'!B4", *both), """=TEXT('납품'!B4,"#,##0")&"원\"""")
        self.assertEqual(said("3.5%", "='원두''s'!$b$2", *both), """=TEXT('원두''s'!$B$2,"0.0%")""")
        self.assertEqual(said('"총액"\n1,500', "=B4", quote), '="""총액"""&CHAR(10)&TEXT(\'납품\'!B4,"#,##0")')
        for text, source in (
            ("1,500", "=B4"), ("1,500", "='없음'!B4"), ("1,500", "='납품'!B9"), ("1,500", "='납품'!A4"), ("1,400", "='납품'!B4"),
            ("1,500", "='납품'!B4*1"), ("5", "='같음'!B2"), ("1,500원 3건", "='납품'!B4"), ("없음", "='납품'!B4"), ("1,500", "=[1]납품!B4"),
        ):
            with self.subTest(text, source=source):
                same = [workbook.Sheet("같음", [["a", "b"], ["c", "5"]], head=1)] * 2
                self.assertIsNone(said(text, source, *both, *same))
        # XlsxWriter looks for the names of functions in quoted words and names, too.
        self.assertEqual(said("SORT(가) 1,500", "=B4", quote), '="SORT"&"(가) "&TEXT(\'납품\'!B4,"#,##0")')
        self.assertEqual(workbook.sheet_name("SORT(표)", 1, set()), "SORT (표)")
        # What Excel takes as one piece of a formula is short, and so is the whole.
        pieces = re.findall('"(글+)"', said("글" * 300 + "1,500", "=B4", quote))
        self.assertEqual(("".join(pieces), max(map(len, pieces))), ("글" * 300, workbook.LONGEST_WORDS_IN_FORMULA))
        self.assertIsNone(said("글" * sheet_formula.LONGEST_FORMULA + "1,500", "=B4", quote))

    def test_the_text_sheet_says_what_no_sheet_name_says(self) -> None:
        sheet = workbook.Sheet("예산", [["a"]])
        title, place = workbook.Heading(1, "2027 예산안"), workbook.TableHere(0)
        for lines, expected in (
            ([], False), ([workbook.Heading(1, "예산"), place], False), ([title, place], True), ([place, workbook.Words("메모")], True),
        ):
            with self.subTest(lines):
                self.assertEqual(workbook.says_more([sheet], lines), expected)

    def test_every_total_row_is_looked_at(self) -> None:
        def quote(*formulas: tuple[int, int, str]) -> list[str]:
            rows = [["", "금액", "수량"], ["가", "200", "2"], ["나", "300", "3"], ["합계", "500", ""], ["부가세", "50", ""], ["총액", "550", ""]]
            sheet = workbook.Sheet("견적", rows, head=1, foot=3, formulas=((1, 1, "=C2*100"), (2, 1, "=C3*100"), *formulas))
            return [problem.cell for problem in workbook.check_formulas([sheet])[1]]

        self.assertEqual(quote(), ["B5", "B6"])
        self.assertEqual(quote((4, 1, "=ROUND(B4*10%,0)")), ["B6"])
        self.assertEqual(quote((4, 1, "=ROUND(B4*10%,0)"), (5, 1, "=B4+B5")), [])
        # The sum that the export writes by itself is a formula to follow, too.
        rows = [["", "금액"], ["가", "2"], ["나", "3"], ["합계", "5"], ["작년", "4"]]
        kept, problems = workbook.check_formulas([workbook.Sheet("표", rows, head=1, foot=2)])
        self.assertEqual((kept, [problem.cell for problem in problems]), (1, ["B5"]))

    def test_large_letters_need_less_contrast(self) -> None:
        for size, weight, expected in (
            (16, 400, 4.5), (23.9, 400, 4.5), (24, 400, 3), (18, 700, 4.5), (19, 700, 3), (19, 600, 4.5),
        ):
            with self.subTest(size=size, weight=weight):
                self.assertEqual(page_letters.needed(size, weight), expected)

    def test_faint_letters_that_look_alike_are_told_together(self) -> None:
        def seen(text: str, contrast: float, color: str, needs: float = 4.5) -> page_letters.Letters:
            return page_letters.Letters(text, needs, True, contrast, color, "#ffffff", 0)

        dim = seen("둘째 화면에도\n  있는 글", 4.496, "#777777")
        groups = page_letters.grouped(
            {
                "light": {4: dim},
                "dark": {
                    1: seen("가" * 60, 1.5, "#dddddd"),
                    4: dim,
                    7: seen("먼저 보이는 글", 4.496, "#777777"),
                    9: seen("큰 글", 2.9, "#777777", needs=3),
                },
            },
            {4: 3, 7: 2, 9: 2},
        )
        told = page_letters.told(page_letters.Read(groups, None))
        self.assertEqual(told["count"], 3)
        self.assertNotIn("stopped", told)
        faintest, large, both = told["listed"]
        self.assertEqual((faintest["colors"], faintest["examples"]), (["dark"], ["가" * 39 + "…"]))
        self.assertNotIn("screen", faintest)
        self.assertEqual((large["needs"], large["texts"]), (3, 1))
        self.assertEqual(
            (both["colors"], both["contrast"], both["screen"], both["texts"], both["examples"]),
            (["light", "dark"], 4.49, 2, 2, ["둘째 화면에도 있는 글", "먼저 보이는 글"]),
        )

    def test_a_page_of_faint_letters_is_told_in_part(self) -> None:
        many = {
            number: page_letters.Letters("글", 4.5, True, 1 + number / 100, f"#{number:06x}", "#ffffff", 0)
            for number in range(60)
        }
        told = page_letters.told(page_letters.Read(page_letters.grouped({"light": many}, {}), None))
        self.assertEqual((told["count"], len(told["listed"])), (60, page_letters.MOST_TOLD))
        self.assertEqual(told["listed"][0]["contrast"], 1)

    def test_the_pictures_stay_when_the_letters_cannot_be_read(self) -> None:
        """The browser draws two screens and reads the light colors, and fails in the dark."""
        faint = [0, "흐린 글", 16, 400, True, 2, "#bbbbbb", "#ffffff", 0]
        answers = {
            page_look.LAY_THE_WAY: [2, 0], page_look.COUNT_FORMULAS: 0, page_letters.READ_LETTERS: [faint],
            page_look.FIND_OPEN_QUESTIONS: [20, [["\n합계  원", "가" * 90]]],
        }

        class Browser:
            def __enter__(self) -> "Browser":
                return self

            def __exit__(self, *error: object) -> None:
                pass

            def within(self, seconds: float) -> contextlib.AbstractContextManager[None]:
                return contextlib.nullcontext()

            def run(self, program: str) -> object:
                return next((answer for asked, answer in answers.items() if program[:80] == asked[:80]), None)

            def end_entrances(self) -> None:
                pass

            def draw_with(self, scale: int) -> None:
                pass

            def screen_picture(self) -> bytes:
                return b"drawn"

            def prefer(self, colors: str) -> None:
                raise page_browser.PageError("the browser ended before it answered")

        with (
            mock.patch.object(page_export, "open_page", lambda *page: Browser()),
            mock.patch.object(page_export, "finish_loading"),
        ):
            seen = page_look.look({}, "", page_look.SCREENS["laptop"], 1)
        self.assertEqual(seen.pictures, ((1, b"drawn"), (2, b"drawn")))
        self.assertEqual(
            seen.open_questions.told(),
            {"count": 20, "listed": [{"label": "합계 원", "pattern": "가" * (page_letters.LONGEST_TEXT - 1) + "…"}]},
        )
        told = page_letters.told(seen.faint)
        self.assertEqual(told["stopped"], "the browser ended before it answered")
        self.assertEqual([(group["colors"], group["examples"]) for group in told["listed"]], [(["light"], ["흐린 글"])])

    def test_a_silent_browser_is_not_waited_for_past_the_limit(self) -> None:
        browser = page_browser.PageBrowser(b"", {}, "")
        browser.answers, writes = os.pipe()
        self.addCleanup(os.close, browser.answers)
        self.addCleanup(os.close, writes)
        os.write(writes, b'{"id": 1}\0')
        with browser.within(0.05):
            self.assertEqual(browser.receive(), {"id": 1})
            with self.assertRaisesRegex(page_browser.PageError, "longer than 0.05 seconds"):
                browser.receive()
            # An answer that comes after the limit is not read either.
            os.write(writes, b'{"id": 2}\0')
            with self.assertRaisesRegex(page_browser.PageError, "longer than 0.05 seconds"):
                browser.receive()
        self.assertEqual(browser.receive(), {"id": 2})

    def test_a_browser_that_reads_nothing_is_not_waited_for_past_the_limit(self) -> None:
        browser = page_browser.PageBrowser(b"", {}, "")
        reads, browser.commands = os.pipe()
        os.set_blocking(browser.commands, False)
        self.addCleanup(os.close, reads)
        self.addCleanup(os.close, browser.commands)
        with browser.within(0.05), self.assertRaisesRegex(page_browser.PageError, "longer than 0.05 seconds"):
            browser.send("Runtime.evaluate", {"expression": "가" * (1 << 20)})

    def test_a_sorted_table_keeps_the_formulas_of_its_rows(self) -> None:
        body = range(1, 4)  # rows 2 to 4, over a total in row 5
        for source, row, expected in (
            ("=B2*C2", 1, True), ("=SUM(B2:D2)", 1, True), ("=B2/$B$5", 1, True), ("=B2/SUM($B$2:$B$4)", 1, True),
            ("=B3", 1, False), ("=$B$2*C2", 1, False), ("=B2/B5", 1, False), ("=SUM(B$2:B2)", 1, False), ("=B2/$B$3", 1, False),
            ("=SUM(B2:B4)", 4, True), ("=B5*2", 4, True), ("=B2+B3", 4, False), ("=SUM(B2:B3)", 4, False),
        ):
            with self.subTest(source, row=row):
                self.assertEqual(sheet_formula.survives_sorting(sheet_formula.read(source), row, body), expected)

    def test_a_note_holds_what_the_page_wrote_on_one_line(self) -> None:
        said = workbook.note("=\x01\n" + "A" * 5000, sheet_formula.Refused("이유", Decimal("1234.5")))
        self.assertTrue(all(line.isprintable() and len(line) < 200 for line in said.split("\n")))
        self.assertIn("1,234.5", said)

    def test_the_axes_of_a_chart_write_what_the_table_wrote(self) -> None:
        for name, rows, expected in (
            ("dates and large numbers", [["2026-10-01", "742"], ["2026-10-09", "1,331"]], ("yyyy-mm-dd", "#,##0")),
            ("percentages", [["10월", "57.8%"], ["11월", "12%"], ["12월", ""]], ("General", "0%")),
            ("marks between small percentages", [["10월", "0.5%"], ["11월", "1%"]], ("General", "0.00%")),
            ("marks between close amounts", [["10월", "1,000"], ["11월", "1,003"]], ("General", "#,##0.0")),
            ("one amount", [["10월", "-1,331"]], ("General", "#,##0")),
            ("only some dates", [["2026-10-01", "-7"], ["그 뒤", "+5"]], ("General", workbook.PLAIN_SHAPE)),
            ("names that are numbers", [["10%", "1"], ["20%", "2"]], ("0%", workbook.PLAIN_SHAPE)),
            ("counts beside percentages", [["10월", "1"], ["11월", "150%"]], ("General", workbook.PLAIN_SHAPE)),
            ("no amount", [["10월", ""]], ("General", workbook.PLAIN_SHAPE)),
        ):
            with self.subTest(name):
                sheet = workbook.Sheet("추이", [["때", "값"], *rows], head=1)
                self.assertEqual(workbook.axis_shapes(sheet, workbook.read_cells(sheet)), expected)

    def test_a_draft_table_has_one_header_row(self) -> None:
        sheet, = workbook.draft_sheets([{"name": "Sheet 1", "rows": [["이름", "값"], ["가", "1"]]}])
        self.assertEqual((sheet.head, list(sheet.body)), (1, [1]))
        for broken in ({}, [{"rows": []}], [[]]):
            with self.subTest(broken), self.assertRaises(ValueError):
                workbook.draft_sheets(broken)

    def test_word_styles_keep_the_other_parts_of_the_reference(self) -> None:
        parts = {
            "[Content_Types].xml": "<Types></Types>", "word/document.xml": "<old/>", "word/styles.xml": "<old/>",
            "word/settings.xml": "<w:settings><m:mathPr></m:mathPr></w:settings>",
            "word/_rels/document.xml.rels": "<Relationships></Relationships>", "word/theme/theme1.xml": "<theme/>",
        }

        def packed(entries: dict[str, str]) -> bytes:
            made = io.BytesIO()
            with zipfile.ZipFile(made, "w") as archive:
                for name, text in entries.items():
                    archive.writestr(name, text)
            return made.getvalue()

        with zipfile.ZipFile(io.BytesIO(word_reference.reference(packed(parts)))) as made:
            self.assertEqual(made.read("word/theme/theme1.xml"), b"<theme/>")
            links = ET.fromstring(made.read("word/_rels/document.xml.rels"))
            document = ET.fromstring(made.read("word/document.xml"))
            footer, = document.iter(WORD + "footerReference")
            self.assertEqual(
                {link.get("Id"): link.get("Target") for link in links}[footer.get(f"{{{word_reference.R}}}id")], "footer1.xml"
            )
            fields = [field.text.strip() for field in ET.fromstring(made.read("word/footer1.xml")).iter(WORD + "instrText")]
            self.assertEqual(fields, ["PAGE", "NUMPAGES"])
            styles = ET.fromstring(made.read("word/styles.xml"))
            known = {style.get(WORD + "styleId") for style in styles.iter(WORD + "style")}
            for style in styles.iter(WORD + "style"):
                for link in ("basedOn", "next"):
                    for named in style.iter(WORD + link):
                        self.assertIn(named.get(WORD + "val"), known)
        with self.assertRaises(ValueError):
            word_reference.reference(packed({**parts, "word/settings.xml": "<w:settings/>"}))

        made_once = word_reference.reference(packed(parts))
        with zipfile.ZipFile(io.BytesIO(word_reference.dressed(made_once, "A & <B>", page_color.Color(11, 107, 87)))) as dressed:
            self.assertEqual(dressed.read("word/theme/theme1.xml"), b"<theme/>")
            self.assertEqual(len(dressed.namelist()), len(set(dressed.namelist())))
            self.assertIn("A & <B>", "".join(ET.fromstring(dressed.read("word/footer1.xml")).itertext()))

    def test_lines_of_a_word_file_stand_apart_but_not_far(self) -> None:
        # The ascent, the descent and the size that Malgun Gothic itself says.
        height = (2229 + 495) / 2048
        styles = ET.fromstring(f'<w:styles xmlns:w="{word_reference.W}">{word_reference.styles()}</w:styles>')
        steps = []
        for spacing in styles.iter(WORD + "spacing"):
            if (line := spacing.get(WORD + "line")) is not None:
                self.assertEqual(spacing.get(WORD + "lineRule"), "auto")
                steps.append(int(line) / 240 * height)
        self.assertGreater(len(steps), 1)
        for step in steps:
            self.assertGreater(step, 1.2, "the lines run into each other")
            self.assertLess(step, 1.7, "the lines fall apart")

    def test_a_word_heading_takes_only_a_color_that_can_be_read(self) -> None:
        def colors(said: str) -> tuple[str, str]:
            accent = page_color.read(said)
            styles = ET.fromstring(f'<w:styles xmlns:w="{word_reference.W}">{word_reference.styles(accent)}</w:styles>')
            named = {style.get(WORD + "styleId"): style for style in styles.iter(WORD + "style")}
            return named["Heading2"].find(f".//{WORD}color").get(WORD + "val"), named["Heading1"].find(f".//{WORD}bottom").get(WORD + "color")

        self.assertEqual(colors("006b57"), ("006B57", "006B57"))
        self.assertEqual(colors("ffd200"), (word_reference.INK, "FFD200"))

    def test_a_chart_in_excel_has_the_colors_that_its_page_drew(self) -> None:
        def read(said: str) -> list[str]:
            drawn = table([(1, 1, "달"), (1, 1, "수")], [(1, 1, "1월"), (1, 1, "5")])
            drawn["c"][0][2].append(["masc-chart-colors", said])
            [sheet], _ = page_blocks.tables({"meta": {}, "blocks": [drawn]})
            return [color.code for color in sheet.colors]

        self.assertEqual(read("006b57 ffd200"), ["006B57", "FFD200"])
        # What is not a color was not written by the browser, and then none of them is used.
        for said in ("", "006b57 red", "006b57 ffd20"):
            self.assertEqual(read(said), [])

    def test_an_empty_cell_takes_no_color_from_the_slices_after_it(self) -> None:
        sheet = workbook.Sheet("몫", [["이름", "수"], ["가", "5"], ["나", ""], ["다", "3"]], head=1)
        amounts = [row[1] for row in workbook.read_cells(sheet)[1:]]
        first, _, last = workbook.slice_places(amounts)
        self.assertEqual((first, last), (0, 1))

    def test_a_document_is_named_by_its_title_or_its_first_heading(self) -> None:
        def header(text: str) -> dict[str, object]:
            return {"t": "Header", "c": [2, ["", [], []], words(text)]}

        title = {"title": {"t": "MetaInlines", "c": words("예산안")}}
        for meta, blocks, expected in (
            (title, [header("머리")], "예산안"), ({}, [para("글"), header(""), header("머리"), header("둘째")], "머리"), ({}, [para("글")], ""),
        ):
            with self.subTest(expected):
                self.assertEqual(page_blocks.document_name({"meta": meta, "blocks": blocks}), expected)
        tagged = header("제목")
        tagged["c"][2] = [{"t": "RawInline", "c": ["html", "<b>"]}, *tagged["c"][2], {"t": "RawInline", "c": ["html", "</b>"]}, {"t": "Note", "c": [para("각주")]}]
        self.assertEqual(page_blocks.document_name({"meta": {}, "blocks": [{"t": "RawBlock", "c": ["html", "<div>"]}, tagged]}), "제목")
        # The page keeps its title to itself where a heading says it, so the browser is asked.
        self.assertEqual(page_blocks.document_name({"meta": {}, "blocks": [header("1. 배경")]}, " 1분기\n예산안\x01 "), "1분기 예산안")
        named = ET.fromstring(word_reference.footer("긴" * 200))
        self.assertEqual("".join(named.itertext()).split("…")[0], "긴" * (word_reference.LONGEST_FOOTER_TITLE - 1))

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


def header(level: int, text: str) -> dict[str, object]:
    return {"t": "Header", "c": [level, ["", [], []], words(text)]}


def picture(name: str) -> dict[str, object]:
    return {"t": "Para", "c": [{"t": "Image", "c": [["", [], []], words(name), ["a.png", ""]]}]}


def with_head(made: dict[str, object], columns: int) -> dict[str, object]:
    """The table with its first row as its head."""
    shape, said, _, _, [[body_shape, labels, over, rows]], foot = made["c"]
    sized = [[{"t": "AlignDefault"}, {"t": "ColWidthDefault"}]] * columns
    return {"t": "Table", "c": [shape, said, sized, [["", [], []], rows[:1]], [[body_shape, labels, over, rows[1:]]], foot]}


class BreakdownTests(unittest.TestCase):
    """What a worker that breaks says goes to the log of the server, which must not hold the document."""

    WORDS = "표 이름: 비밀 계획"

    def broken(self, arrange: str) -> tuple[int, str]:
        program = f"import sys\nsys.path.insert(0, {str(PROGRAM.parent)!r})\nimport worker\n{arrange}\nsys.argv = ['worker.py', 'page', '1']\nworker.main()"
        ended = subprocess.run([sys.executable, "-I", "-B", "-c", program], input=self.WORDS.encode(), capture_output=True, check=False)
        return ended.returncode, ended.stderr.decode()

    def test_an_error_says_its_kind_and_its_place_but_not_the_document(self) -> None:
        code, said = self.broken("worker.handle_page = lambda _, payload: {}[payload.decode()]")
        self.assertNotIn(self.WORDS, said)
        self.assertEqual((code, said.splitlines()[0]), (1, "KeyError"))
        self.assertRegex(said, r"worker\.py.*in main")

    def test_a_tool_that_is_stopped_says_its_name_but_not_the_document(self) -> None:
        for stop, ended in (("kill -9 $$", (1, "sh exited -9\n")), ("exit 137", (137, "sh exited 137\n"))):
            with self.subTest(stop):
                arrange = f"worker.handle_page = lambda _, payload: worker.run_cmd(['sh', '-c', 'echo \"$0\" >&2; {stop}', payload.decode()])"
                self.assertEqual(self.broken(arrange), ended)


class SlideTests(unittest.TestCase):
    """Each slide is a heading and what stands under it until the next one."""

    @staticmethod
    def spoken(count: int) -> list[dict[str, object]]:
        return [part for number in range(count) for part in ({"t": "Space"}, *words(f"낱말{number}"))][1:]

    def assert_held(self, found: list[tuple[str, list[dict[str, object]]]]) -> None:
        for title, blocks in found:
            with self.subTest(title):
                self.assertTrue(slide_plan.fits([atom for block in blocks for atom in slide_plan.whole_atoms(block)], slide_reference.BODY))

    def slides(self, *blocks: dict[str, object]) -> tuple[dict[str, object], list[tuple[str, list[dict[str, object]]]]]:
        made = slide_plan.deck({"meta": {}, "blocks": list(blocks)})
        found: list[tuple[str, list[dict[str, object]]]] = []
        for block in made["blocks"]:
            if block["t"] == "Header" and block["c"][0] <= 2:
                found.append((page_blocks.one_line([block]), []))
            else:
                found[-1][1].append(block)
        return made["meta"], found

    def test_one_first_heading_is_the_cover_and_its_words_stand_under_it(self) -> None:
        meta, found = self.slides(header(1, "결산"), para("지점장께"), header(2, "매출"), para("늘었다"))
        self.assertEqual((page_blocks.page_title(meta), meta["subtitle"]["c"]), ("결산", words("지점장께")))
        self.assertEqual([(title, slide_plan.words_of(blocks)) for title, blocks in found], [("매출", "늘었다")])

    def test_several_first_headings_are_slides_and_no_cover(self) -> None:
        meta, found = self.slides(header(1, "하나"), para("첫째"), header(1, "둘"), para("둘째"))
        self.assertNotIn("title", meta)
        self.assertEqual([(title, slide_plan.words_of(blocks)) for title, blocks in found], [("하나", "첫째"), ("둘", "둘째")])

    def test_words_that_fill_a_slide_go_on_with_the_next(self) -> None:
        said = [f"{number}번째 문단은 " + "길게 이어진다 " * 20 for number in range(12)]
        _, found = self.slides(header(2, "긴 글"), *map(para, said))
        self.assertGreater(len(found), 1)
        self.assertEqual([title for title, _ in found], [f"긴 글 ({number}/{len(found)})" for number in range(1, len(found) + 1)])
        self.assertEqual([slide_plan.words_of([block]) for _, blocks in found for block in blocks], [one.strip() for one in said])
        for _, blocks in found:
            self.assertTrue(slide_plan.fits([atom for block in blocks for atom in slide_plan.atoms(block)], slide_reference.BODY))

    def test_notes_are_numbered_and_take_as_many_slides_as_they_fill(self) -> None:
        def noted(block: dict[str, object], note: str) -> dict[str, object]:
            said = block["c"] if block["t"] == "Para" else block["c"][2]
            said.append({"t": "Note", "c": [para(note)]})
            return block

        notes = [f"출처{number} " + "길게 적은 출처 " * 12 for number in range(1, 25)]
        made = slide_plan.deck({"meta": {}, "blocks": [noted(header(2, "글"), notes[0]), *(noted(para("말"), note) for note in notes[1:])]})
        headings = [(place, block["c"]) for place, block in enumerate(made["blocks"]) if block["t"] == "Header"]
        [(first, [_, [anchor, *_], _]), *others] = [(place, held) for place, held in headings if page_blocks.one_line([{"t": "Plain", "c": held[2]}]).startswith("각주")]
        self.assertGreater(len(others), 0)
        self.assertEqual([held[1][0] for _, held in others], [""] * len(others), "two slides with one address")
        listed = [block for block in made["blocks"][first:] if block["t"] == "OrderedList"]
        self.assertEqual([slide_plan.words_of(item) for block in listed for item in block["c"][1]], [note.strip() for note in notes])
        self.assertEqual([block["c"][0][0] for block in listed], [1 + sum(len(block["c"][1]) for block in listed[:place]) for place in range(len(listed))])
        for block in listed:
            self.assertTrue(slide_plan.fits([*slide_plan.whole_atoms(block)], slide_reference.BODY))

        def links(node: object) -> list[tuple[str, str]]:
            match node:
                case {"t": "Link", "c": [_, inner, [to, _]]}:
                    return [(page_blocks.one_line([{"t": "Plain", "c": inner}]), to)]
                case dict():
                    return [link for value in node.values() for link in links(value)]
                case list():
                    return [link for value in node for link in links(value)]
                case _:
                    return []

        self.assertEqual(list(dict.fromkeys(links(made["blocks"][:first]))), [(str(number), f"#{anchor}") for number in range(1, 25)])

    def test_two_lists_of_one_quotation_stay_two(self) -> None:
        def numbered(*items: str, mark: str = "Period", start: int = 1) -> dict[str, object]:
            return {"t": "OrderedList", "c": [[start, {"t": "Decimal"}, {"t": mark}], [[para(item)] for item in items]]}

        dashes = {"t": "BulletList", "c": [[para("셋")], [para("넷")]]}
        for lists in (
            [numbered("하나", "둘"), dashes],
            [dashes, numbered("하나", "둘")],
            [numbered("하나", "둘"), numbered("셋", "넷", mark="OneParen")],
            [dashes, dashes],
        ):
            with self.subTest([held["t"] for held in lists]):
                _, [(_, shown)] = self.slides(header(2, "인용"), {"t": "BlockQuote", "c": lists})
                self.assertEqual(shown, lists)

    def test_words_after_a_wide_table_do_not_move_over_it(self) -> None:
        wide = with_head(table(
            [(1, 1, f"{number}번째 열의 이름") for number in range(6)], *[[(1, 1, "값을 적은 칸")] * 6] * 3, caption="표 이름",
        ), 6)
        for before in ([], [para("앞의 글")]):
            with self.subTest(len(before)):
                _, found = self.slides(header(2, "표"), *before, wide, para("위 표의 수치는 감사 전이다"))
                told = [slide_plan.words_of([block]) for _, blocks in found for block in blocks]
                self.assertEqual(told[-1], "위 표의 수치는 감사 전이다")
                self.assertEqual(told[:len(before)], ["앞의 글"][:len(before)])

    def test_a_long_paragraph_in_one_piece_of_dress_is_shared_out_in_it(self) -> None:
        plain = {"t": "Str", "c": "앞"}
        address = ["https://example.com", ""]
        for dress, count in (
            (lambda inner: {"t": "Strong", "c": inner}, 1),
            (lambda inner: {"t": "Link", "c": [["", [], []], [{"t": "Emph", "c": inner}], address]}, 2),
        ):
            kind = dress([])["t"]
            with self.subTest(kind):
                _, found = self.slides(header(2, "긴 글"), {"t": "Para", "c": [plain, {"t": "Space"}, dress(self.spoken(900))]})
                self.assertGreater(len(found), 1)
                self.assert_held(found)
                said = [block["c"] for _, blocks in found for block in blocks]
                self.assertEqual(" ".join(slide_plan.words_of([{"t": "Plain", "c": one}]) for one in said).split(),
                                 ["앞", *(f"낱말{number}" for number in range(900))])
                # Once around all the words of a slide, and not around each of them.
                self.assertEqual([[part["t"] for part in one] for one in said], [["Str", "Space", kind], *[[kind]] * (len(said) - 1)])
                self.assertEqual({len(next(slide_plan.leaves(one)).inside) for one in said[1:]}, {count})

    def test_one_quotation_over_several_slides_opens_and_closes_once(self) -> None:
        for kind, marks in (("DoubleQuote", "“”"), ("SingleQuote", "‘’")):
            with self.subTest(kind):
                _, found = self.slides(header(2, "인용"), {"t": "Para", "c": [{"t": "Quoted", "c": [{"t": kind}, self.spoken(900)]}]})
                self.assertGreater(len(found), 2)
                self.assert_held(found)
                told = " ".join(slide_plan.words_of(blocks) for _, blocks in found)
                self.assertEqual(told, marks[0] + " ".join(f"낱말{number}" for number in range(900)) + marks[1])

    def test_headings_that_stand_over_a_wide_table_leave_no_slide_empty(self) -> None:
        wide = with_head(table([(1, 1, f"{number}번째 열의 이름") for number in range(6)], *[[(1, 1, "값을 적은 칸")] * 6] * 3), 6)
        for names in (["분기", "지역", "항목"], ["세 줄로 접히는 긴 소제목이다 " * 9]):
            with self.subTest(len(names)):
                _, found = self.slides(header(2, "가"), *(header(level, name) for level, name in enumerate(names, 3)), wide)
                self.assertEqual([name for _, blocks in found for block in blocks if block["t"] == "Header" for name in [slide_plan.words_of([block])]], [name.strip() for name in names])
                for _, blocks in found:
                    self.assertTrue(blocks, "a slide has only its heading")
                [*over, shown] = found[-1][1]
                self.assertEqual(shown["t"], "Table")
                self.assertTrue(slide_plan.fits([atom for block in over for atom in slide_plan.whole_atoms(block)], slide_reference.ABOVE))

    def test_a_heading_goes_on_with_what_it_is_over(self) -> None:
        wide = with_head(table([(1, 1, f"{number}번째 열의 이름") for number in range(6)], *[[(1, 1, "값을 적은 칸")] * 6] * 9), 6)
        long = [{"t": "Para", "c": self.spoken(900)}, {"t": "BulletList", "c": [[{"t": "Plain", "c": self.spoken(900)}]]}, wide]
        for before in ([], [para("앞의 글은 길다 " * 30)]):
            for under in long:
                with self.subTest(under["t"], before=len(before)):
                    _, found = self.slides(header(2, "장"), *before, header(3, "소제목"), under)
                    for _, blocks in found:
                        self.assertNotEqual(blocks[-1]["t"], "Header")

    def test_a_line_of_code_ends_sooner_than_a_line_of_words(self) -> None:
        box = slide_reference.BODY
        said = "가" * round((box.width - 2 * slide_reference.BOX_SIDE - slide_reference.INDENT / 2) * slide_plan.FILLED / box.letters)
        code = slide_plan.Atom({"t": "CodeBlock", "c": [["", [], []], said]}, said)
        self.assertGreater(code.height(box), slide_plan.Atom(para(said), said).height(box))

    def test_words_that_are_the_heading_again_are_kept(self) -> None:
        _, [(_, shown)] = self.slides(header(2, "완료"), para("완료"))
        self.assertEqual(shown, [para("완료")])

    def test_a_rule_ends_a_slide(self) -> None:
        rule = {"t": "HorizontalRule"}
        _, found = self.slides(header(2, "둘"), para("앞"), rule, para("뒤"), rule, picture("그림"), rule, para("끝"))
        self.assertEqual([slide_plan.words_of(blocks) for _, blocks in found], ["앞", "뒤", "", "끝"])

    def test_one_paragraph_code_or_item_longer_than_a_slide_is_shared_out(self) -> None:
        told = [f"낱말{number}" for number in range(900)]
        nested = {"t": "BulletList", "c": [[{"t": "Plain", "c": self.spoken(20)}]] * 20}
        for block, expected in (
            ({"t": "Para", "c": self.spoken(900)}, told),
            ({"t": "CodeBlock", "c": [["", [], []], "\n".join(told)]}, told),
            ({"t": "OrderedList", "c": [[4, {"t": "Decimal"}, {"t": "Period"}], [[{"t": "Plain", "c": self.spoken(900)}]]]}, told),
            ({"t": "BulletList", "c": [[para("위"), nested]]}, ["위", *told[:20] * 20]),
        ):
            with self.subTest(block["t"]):
                _, found = self.slides(header(2, "긴 것"), block)
                self.assertGreater(len(found), 1)
                # The reader writes the mark of an item too.
                said = " ".join(slide_plan.words_of(blocks) for _, blocks in found).split()
                self.assertEqual([word for word in said if word not in ("-", "4.")], expected)
                self.assert_held(found)

    def test_a_numbered_list_keeps_its_numbers_on_the_next_slide(self) -> None:
        items = [[para(f"{number} " + "할 일을 길게 적는다 " * 12)] for number in range(1, 15)]
        _, found = self.slides(header(2, "순서"), {"t": "OrderedList", "c": [[1, {"t": "Decimal"}, {"t": "Period"}], items]})
        self.assertGreater(len(found), 1)
        told = [block["c"] for _, blocks in found for block in blocks]
        # LibreOffice gives the first number of a list to each of its items, unless that is 1.
        self.assertEqual([len(held) for [start, *_], held in told if start > 1], [1] * (len(told) - 1))
        self.assertEqual(
            [start + place for [start, *_], held in told for place in range(len(held))],
            [int(slide_plan.words_of(item).split()[0]) for _, held in told for item in held],
        )

    def test_a_long_table_goes_on_under_its_head_and_keeps_joined_rows_together(self) -> None:
        rows = [[(1, 1, "지점"), (1, 1, "달"), (1, 1, "매출")]]
        for number in range(0, 60, 3):
            rows += [[(3, 1, f"지점{number}"), (1, 1, "1월"), (1, 1, str(number))], *([(1, 1, "2월"), (1, 1, str(number + more))] for more in (1, 2))]
        _, found = self.slides(header(2, "지점별"), with_head(table(*rows, caption="단위: 억"), 3), para("끝"))
        parts = [block for _, blocks in found for block in blocks if block["t"] == "Table"]
        self.assertGreater(len(parts), 1)
        numbers: list[str] = []
        for part in parts:
            grid = page_blocks.table_grid(part)
            self.assertEqual([slide_plan.words_of(cell) for cell in grid.rows[0]], ["지점", "달", "매출"])
            self.assertEqual(len(grid.rows[1:]) % 3, 0, "a cell over three rows was cut")
            numbers += [slide_plan.words_of(row[2]) for row in grid.rows[1:]]
            plan = slide_plan.laid(part, slide_reference.BODY)
            self.assertLessEqual(plan.head + sum(row.height for row in plan.body), slide_reference.BODY.height)
        self.assertEqual(numbers, [str(number) for number in range(60)])
        # The name of the table is on the first slide only, and what follows the table is not lost.
        named = [slide_plan.words_of(blocks) for _, blocks in found]
        self.assertEqual([place for place, text in enumerate(named) if "단위: 억" in text], [0])
        self.assertIn("끝", named[-1])

    def test_a_row_higher_than_a_slide_is_still_told(self) -> None:
        tall = with_head(table([(1, 1, "이름")], [(1, 1, "앞")], [(1, 1, "길다 " * 900)], [(1, 1, "뒤")]), 1)
        _, found = self.slides(header(2, "표"), tall)
        told = " ".join(slide_plan.words_of(cell) for _, blocks in found for part in blocks for row in page_blocks.table_grid(part).rows[1:] for cell in row)
        self.assertEqual(told.split(), ["앞", *["길다"] * 900, "뒤"])

    def test_a_picture_and_a_small_table_stand_beside_their_words(self) -> None:
        small = with_head(table([(1, 1, "달"), (1, 1, "수")], [(1, 1, "1월"), (1, 1, "5")]), 2)
        for shown in (picture("막대 그래프"), small):
            with self.subTest(shown["t"]):
                _, [(_, [beside])] = self.slides(header(2, "매출"), para("앞의 글"), shown, para("뒤의 글"))
                [_, kinds, _], [left, right] = beside["c"]
                self.assertEqual(kinds, ["columns"])
                self.assertEqual(slide_plan.words_of(left["c"][1]).split("\n"), ["앞의 글", "뒤의 글"])
                self.assertEqual(right["c"][1][0]["t"], shown["t"])
        # The description is kept for who cannot see the picture, and is not a line under it.
        _, [(_, [alone])] = self.slides(header(2, "매출"), picture("막대 그래프"))
        [_, alt, [_, described]] = alone["c"][0]["c"]
        self.assertEqual((alt, described), ([], "막대 그래프"))

    def test_the_slides_of_a_light_page_keep_dark_letters(self) -> None:
        empty = f'<a:tblStyleLst xmlns:a="{slide_reference.A}"/>'
        drawing = f'xmlns:a="{slide_reference.A}" xmlns:p="{slide_reference.P}" xmlns:r="{slide_reference.R}"'
        parts = {
            "ppt/slideMasters/slideMaster1.xml": f"<p:sldMaster {drawing}><p:cSld><p:spTree/></p:cSld><p:txStyles><p:titleStyle/></p:txStyles></p:sldMaster>",
            "ppt/theme/theme1.xml": f'<a:theme {drawing}><a:clrScheme name="x"></a:clrScheme><a:fontScheme name="x"></a:fontScheme></a:theme>',
            "ppt/presentation.xml": f"<p:presentation {drawing}><p:defaultTextStyle></p:defaultTextStyle></p:presentation>",
            "ppt/tableStyles.xml": empty,
            **{f"ppt/slideLayouts/slideLayout{number}.xml": f"<p:sldLayout {drawing}/>" for number in (1, 2, 3, 4, 8)},
            "ppt/slideLayouts/slideLayout5.xml": "<kept/>",
        }

        def packed(held: dict[str, str]) -> bytes:
            made = io.BytesIO()
            with zipfile.ZipFile(made, "w") as archive:
                for name, text in held.items():
                    archive.writestr(name, text)
            return made.getvalue()

        once = slide_reference.dressed(packed(parts))
        for code, filled in (("006b57", True), ("ffd200", False)):
            with self.subTest(code), zipfile.ZipFile(io.BytesIO(slide_reference.dressed(once, "A & <B>", page_color.read(code)))) as made:
                self.assertEqual(sorted(made.namelist()), sorted(parts))
                read = {name: ET.fromstring(made.read(name)) for name in made.namelist()}
                cover, main = read["ppt/slideLayouts/slideLayout1.xml"], read["ppt/slideMasters/slideMaster1.xml"]
                self.assertEqual(cover.find(f".//{{{slide_reference.P}}}bg") is not None, filled)
                letters = cover.find(f".//{{{slide_reference.A}}}defRPr/{{{slide_reference.A}}}solidFill/{{{slide_reference.A}}}schemeClr")
                self.assertEqual(letters.get("val"), "bg1" if filled else "tx1")
                self.assertIn("A & <B>", "".join(main.itertext()))
        del parts["ppt/tableStyles.xml"]
        with self.assertRaises(ValueError):
            slide_reference.dressed(packed(parts))


class HangulLookTests(unittest.TestCase):
    """What a file of the editor looks like once it is dressed."""

    HH, HC = "{http://www.hancom.co.kr/hwpml/2011/head}", "{http://www.hancom.co.kr/hwpml/2011/core}"
    NAMES = f'xmlns:hp="{HP[1:-1]}" xmlns:hh="{HH[1:-1]}" xmlns:hc="{HC[1:-1]}"'
    WIDTH = 42000

    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def paragraph(self, held: str, shape: int = 0, letters: int = 0) -> str:
        return f'<hp:p paraPrIDRef="{shape}"><hp:run charPrIDRef="{letters}">{held}</hp:run></hp:p>'

    def table(self, *rows: list[str]) -> str:
        def cell(row: int, column: int, text: str) -> str:
            return (
                f'<hp:tc header="0" borderFillIDRef="2"><hp:subList>{self.paragraph(f"<hp:t>{text}</hp:t>")}</hp:subList>'
                f'<hp:cellAddr colAddr="{column}" rowAddr="{row}"/><hp:cellSpan colSpan="1" rowSpan="1"/>'
                '<hp:cellSz width="7" height="7"/><hp:cellMargin left="510" right="510" top="141" bottom="141"/></hp:tc>'
            )

        made = "".join(
            "<hp:tr>" + "".join(cell(row, column, text) for column, text in enumerate(cells)) + "</hp:tr>" for row, cells in enumerate(rows)
        )
        return f'<hp:tbl><hp:sz width="7" height="7"/><hp:inMargin top="141" bottom="141"/>{made}</hp:tbl>'

    def file(self, *paragraphs: str) -> str:
        """As the editor makes one: plain letters 0, a title 1 and a heading 2, and every line the same."""
        letters = "".join(
            f'<hh:charPr id="{number}" height="{height}" textColor="#000000">{"<hh:bold/>" if number else ""}<hh:underline type="NONE" color="#000000"/></hh:charPr>'
            for number, height in enumerate((1000, 1800, 1200))
        )
        margin = '<hh:margin><hc:intent value="0"/><hc:left value="0"/><hc:right value="0"/><hc:prev value="0"/><hc:next value="0"/></hh:margin><hh:lineSpacing value="160"/>'
        shapes = "".join(
            f'<hh:paraPr id="{number}"><hh:align horizontal="JUSTIFY"/><hh:heading type="{kind}" level="{number}"/><hh:breakSetting keepWithNext="0"/>'
            f"<hp:switch><hp:case>{margin}</hp:case><hp:default>{margin}</hp:default></hp:switch></hh:paraPr>"
            for number, kind in enumerate(("NONE", "OUTLINE", "OUTLINE"))
        )
        path = self.root / "made.hwpx"
        with zipfile.ZipFile(path, "w") as made:
            made.writestr(INLINE["HEADER"], (
                f'<hh:head {self.NAMES}><hh:refList><hh:fontfaces><hh:fontface><hh:font id="0" face="x"/></hh:fontface></hh:fontfaces>'
                '<hh:borderFills itemCnt="2"><hh:borderFill id="1"/><hh:borderFill id="2"/></hh:borderFills>'
                f'<hh:charProperties itemCnt="3">{letters}</hh:charProperties><hh:paraProperties itemCnt="3">{shapes}</hh:paraProperties></hh:refList></hh:head>'
            ))
            made.writestr(INLINE["SECTION"], f'<hs:sec xmlns:hs="urn:section" {self.NAMES}>{"".join(paragraphs)}</hs:sec>')
        return str(path)

    def dressed(
        self, source: str, *looks: hwpx_look.Look, accent: str = "0b6b57", name: str = "결산", titled: bool = False,
    ) -> tuple[ET.Element, ET.Element]:
        made = str(self.root / "dressed.hwpx")
        placed = [(number + titled, look) for number, look in enumerate(looks)]
        hwpx_look.dress(source, made, placed, self.WIDTH, titled=titled, name=name, accent=page_color.read(accent))
        with zipfile.ZipFile(made) as document:
            header, section = (ET.fromstring(document.read(INLINE[part])) for part in ("HEADER", "SECTION"))
        # Every shape that is asked for is there once, and each table tells how many it has.
        for holder, kind, asked in (
            ("charProperties", "charPr", "charPrIDRef"), ("paraProperties", "paraPr", "paraPrIDRef"), ("borderFills", "borderFill", "borderFillIDRef"),
        ):
            table, = header.iter(self.HH + holder)
            held = [shape.get("id") for shape in table.findall(self.HH + kind)]
            self.assertEqual((len(held), str(len(held))), (len(set(held)), table.get("itemCnt")))
            self.assertLessEqual({node.get(asked) for node in section.iter() if node.get(asked)}, set(held))
        return header, section

    def shape(self, header: ET.Element, kind: str, number: str | None) -> ET.Element:
        return next(shape for shape in header.iter(self.HH + kind) if shape.get("id") == number)

    def letters(self, header: ET.Element, paragraph: ET.Element) -> tuple[str | None, int, bool]:
        shape = self.shape(header, "charPr", next(paragraph.iter(HP + "run")).get("charPrIDRef"))
        return shape.get("textColor"), int(shape.get("height")), shape.find(self.HH + "bold") is not None

    def test_headings_take_the_color_where_it_can_be_read(self) -> None:
        said = [self.paragraph(f"<hp:t>{text}</hp:t>", shape, letters) for text, shape, letters in (("제목", 0, 1), ("장", 1, 2), ("절", 2, 2), ("본문", 0, 0))]
        looks = (hwpx_look.Heading(2), hwpx_look.Heading(3), hwpx_look.Body())
        for accent, color in (("0b6b57", "#0B6B57"), ("ffd200", f"#{word_reference.INK}")):
            with self.subTest(accent):
                header, section = self.dressed(self.file(*said), *looks, accent=accent, titled=True)
                title, chapter, part, body = (self.letters(header, paragraph) for paragraph in section)
                self.assertEqual([title[0], chapter[0]], [color, color])
                self.assertGreater(title[1], chapter[1])
                self.assertGreater(chapter[1], part[1])
                self.assertGreater(part[1], body[1])
                self.assertEqual([title[2], chapter[2], part[2], body[2]], [True, True, True, False])
                for paragraph, stays, outline in zip(section, ("1", "1", "1", "0"), ("NONE", "OUTLINE", "OUTLINE", "NONE"), strict=True):
                    shape = self.shape(header, "paraPr", paragraph.get("paraPrIDRef"))
                    self.assertEqual(shape.find(self.HH + "breakSetting").get("keepWithNext"), stays)
                    self.assertEqual(shape.find(self.HH + "heading").get("type"), outline, "the heading left the outline")

    def test_lines_of_a_list_item_begin_behind_its_mark(self) -> None:
        said = [self.paragraph(f"<hp:t>{text}</hp:t>") for text in ("- 하나", "10. 열", "본문")]
        header, section = self.dressed(self.file(*said), hwpx_look.Body(2), hwpx_look.Body(4), hwpx_look.Body())
        indents = []
        for paragraph in section:
            shape = self.shape(header, "paraPr", paragraph.get("paraPrIDRef"))
            new, old = (int(margin.find(self.HC + "intent").get("value")) for margin in shape.iter(self.HH + "margin"))
            self.assertEqual(old, 2 * new)
            indents.append(new)
        self.assertEqual((indents[2], indents[0] < 0), (0, True))
        self.assertEqual(indents[1], 2 * indents[0])

    def test_a_table_has_its_widths_sides_and_joined_cells(self) -> None:
        source = self.file(self.paragraph(self.table(["지점", "매출", ""], ["서울", "12", "13"], ["", "14", "15"], ["합계", "26", "28"])))
        look = hwpx_look.Table(1, 1, ("LEFT", "RIGHT", "RIGHT"), (0.5, 0.25, 0.25), ((0, 1, 1, 2), (1, 0, 2, 1)))
        header, section = self.dressed(source, look)
        rows = [row.findall(HP + "tc") for row in section.iter(HP + "tr")]
        told = [["".join(cell.itertext()) for cell in row] for row in rows]
        self.assertEqual(told, [["지점", "매출"], ["서울", "12", "13"], ["14", "15"], ["합계", "26", "28"]])
        spans = {text: (span.get("rowSpan"), span.get("colSpan")) for row in rows for cell in row
                 for text, span in [("".join(cell.itertext()), cell.find(HP + "cellSpan"))]}
        self.assertEqual((spans["매출"], spans["서울"], spans["15"]), (("1", "2"), ("2", "1"), ("1", "1")))
        widths = [[int(cell.find(HP + "cellSz").get("width")) for cell in row] for row in rows]
        self.assertEqual((widths[0], widths[1]), ([21000, 21000], [21000, 10500, 10500]))
        self.assertEqual(next(section.iter(HP + "sz")).get("width"), str(self.WIDTH))
        sides = [[self.shape(header, "paraPr", next(cell.iter(HP + "p")).get("paraPrIDRef")).find(self.HH + "align").get("horizontal") for cell in row] for row in rows]
        self.assertEqual((sides[0], sides[1]), (["LEFT", "CENTER"], ["LEFT", "RIGHT", "RIGHT"]))
        # The head goes on with the table on the next page, and only it has the color under it.
        self.assertEqual([{cell.get("header") for cell in row} for row in rows], [{"1"}, {"0"}, {"0"}, {"0"}])
        fills = [{brush.get("faceColor") for cell in row for brush in self.shape(header, "borderFill", cell.get("borderFillIDRef")).iter(self.HC + "winBrush")} for row in rows]
        self.assertEqual(fills, [{f"#{page_color.read('0b6b57').tint(word_reference.HEAD_SHARE)}"}, set(), set(), set()])
        self.assertEqual([self.letters(header, row[0])[2] for row in rows], [True, False, False, True])

    def test_dressed_letters_and_joined_cells_still_take_what_the_page_says_of_a_word(self) -> None:
        source = self.file(self.paragraph(self.table(["가", ""], ["나", "굵게 링크"])))
        self.dressed(source, hwpx_look.Table(0, 0, ("LEFT", "LEFT"), (), ((0, 0, 1, 2),)))
        text = {"runs": [
            {"text": "굵게", "bold": True, "italic": False, "link": None}, {"text": " ", "bold": False, "italic": False, "link": None},
            {"text": "링크", "bold": False, "italic": False, "link": 0},
        ], "links": ["https://example.org"]}
        _, _, targets = INLINE["prepare"]({"blocks": [{"type": "table", "rows": [["가", ""], ["나", text]]}]})
        made = self.root / "said.hwpx"
        INLINE["write"](str(self.root / "dressed.hwpx"), str(made), (0,), targets)
        with zipfile.ZipFile(made) as document:
            header, section = (ET.fromstring(document.read(INLINE[part])) for part in ("HEADER", "SECTION"))
        runs = {"".join(text.text or "" for text in run.findall(HP + "t")).strip(): self.shape(header, "charPr", run.get("charPrIDRef")) for run in section.iter(HP + "run") if run.find(HP + "t") is not None}
        size = str(round(hwpx_look.TABLE_SIZE * hwpx_look.UNIT))
        self.assertEqual([runs[word].get("height") for word in ("나", "굵게", "링크")], [size] * 3)
        self.assertEqual([runs[word].find(self.HH + "bold") is not None for word in ("나", "굵게", "링크")], [False, True, False])
        self.assertEqual(runs["나"].get("textColor"), f"#{word_reference.INK}")
        self.assertEqual(runs["링크"].get("textColor"), f"#{word_reference.LINK}")

    def test_every_page_ends_with_the_name_and_its_number(self) -> None:
        for name, told in (("A & <B>", "A & <B> · "), ("", ""), ("가" * 80, "가" * (word_reference.LONGEST_FOOTER_TITLE - 1) + "… · ")):
            with self.subTest(name):
                _, section = self.dressed(self.file(self.paragraph("<hp:t>본문</hp:t>")), hwpx_look.Body(), name=name)
                footer, = section.iter(HP + "footer")
                number, = footer.iter(HP + "autoNum")
                self.assertEqual(("".join(footer.itertext()), number.get("numType")), (told, "PAGE"))

    def test_a_draft_says_what_each_of_its_blocks_is(self) -> None:
        blocks = [
            {"type": "heading", "level": 2, "text": "장"}, {"type": "paragraph", "text": "- 하나"}, {"type": "paragraph", "text": "- 이것은 글이다"},
            {"type": "paragraph", "text": "그림 설명"}, {"type": "table", "rows": [["가", "나"], ["1", "2"]]},
        ]
        self.assertEqual(hwpx_look.of_draft(blocks, {3}, {1: 2}), (
            hwpx_look.Heading(2), hwpx_look.Body(2), hwpx_look.Body(), hwpx_look.Shown(), hwpx_look.Table(1, 0, ("LEFT", "LEFT"), (), ()),
        ))


class WorkbookLossTests(unittest.TestCase):
    MAIN = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    OFFICE = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    REPEATED = '<definedNames><definedName name="_xlnm.Print_Titles">S!$1:$1</definedName></definedNames>'

    def workbook(self, cells: dict[str, str], names: str = "", cell: str = "<c r='{}'><v>{}</v></c>") -> bytes:
        def links(*rows: tuple[str, str]) -> str:
            made = "".join(f'<Relationship Id="{kind}" Type="{self.OFFICE}/{kind}" Target="{to}"/>' for kind, to in rows)
            return f'<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">{made}</Relationships>'

        row = "".join(cell.format(place, value) for place, value in cells.items())
        made = io.BytesIO()
        with zipfile.ZipFile(made, "w") as book:
            book.writestr("_rels/.rels", links(("officeDocument", "xl/workbook.xml")))
            book.writestr("xl/workbook.xml", f'<workbook xmlns="{self.MAIN}" xmlns:r="{self.OFFICE}"><sheets><sheet name="S" r:id="worksheet"/></sheets>{names}</workbook>')
            book.writestr("xl/_rels/workbook.xml.rels", links(("worksheet", "sheet.xml"), ("styles", "styles.xml")))
            book.writestr("xl/styles.xml", f'<styleSheet xmlns="{self.MAIN}"><fonts><font/></fonts><fills><fill/></fills><cellXfs><xf/></cellXfs></styleSheet>')
            book.writestr("xl/sheet.xml", f'<worksheet xmlns="{self.MAIN}"><sheetData><row r="1">{row}</row></sheetData></worksheet>')
        return made.getvalue()

    def told(self, **books: bytes) -> tuple[int, dict[str, object], str]:
        """How the worker ended, what it answered, and what it refused with."""
        packed = io.BytesIO()
        with tarfile.open(fileobj=packed, mode="w", format=tarfile.USTAR_FORMAT) as archive:
            for name, content in books.items():
                entry = tarfile.TarInfo(f"{name}.xlsx")
                entry.size = len(content)
                archive.addfile(entry, io.BytesIO(content))
        answer, said = io.TextIOWrapper(io.BytesIO()), io.StringIO()
        with contextlib.redirect_stdout(answer), contextlib.redirect_stderr(said):
            try:
                WORKER["handle_losses"]("xlsx", packed.getvalue())
            except SystemExit as ended:
                return int(str(ended.code)), {}, said.getvalue()
        with tarfile.open(fileobj=io.BytesIO(answer.buffer.getvalue())) as archive:
            manifest = archive.extractfile("manifest.json")
            assert manifest is not None
            return 0, json.load(manifest), said.getvalue()

    def test_a_lost_feature_is_counted_and_shown_by_its_first_places(self) -> None:
        cells = {f"{column}1": "1" for column in "ABCDEFGH"}
        _, told, _ = self.told(before=self.workbook(cells, self.REPEATED), after=self.workbook({"A1": "1"}))
        self.assertEqual(
            {
                "features": [
                    {"feature": "values", "had": 8, "lost": 7, "examples": [["S", f"{column}1", "1"] for column in "BCDEF"]},
                    {"feature": "names", "had": 1, "lost": 1, "examples": [["_xlnm.Print_Titles", "S!$1:$1"]]},
                ],
                "gone": ["definedName", "definedNames"],
            },
            told,
        )

    def test_a_file_that_keeps_everything_loses_nothing(self) -> None:
        same = self.workbook({"A1": "1"}, self.REPEATED)
        self.assertEqual((0, {"features": [], "gone": []}, ""), self.told(before=same, after=same))

    def test_what_is_no_workbook_is_refused_and_not_called_whole(self) -> None:
        good = self.workbook({"A1": "1"})
        empty = io.BytesIO()
        zipfile.ZipFile(empty, "w").close()
        for name, books in {
            "not a zip": {"before": good, "after": b"<html/>"},
            "a zip of something else": {"before": good, "after": empty.getvalue()},
            "only one file": {"before": good},
            "a cell of no style": {"before": self.workbook({"A1": "1"}, cell="<c r='{}' s='9'><v>{}</v></c>"), "after": good},
            "a cell of no text": {"before": self.workbook({"A1": "1"}, cell="<c r='{}' t='s'/>"), "after": good},
        }.items():
            with self.subTest(name):
                code, _, said = self.told(**books)
                self.assertEqual(2, code)
                self.assertTrue(said.startswith("MASC_DOC_REFUSAL:corrupt:"), said)


class PageTests(unittest.TestCase):
    """What a published page becomes once pandoc has read it."""

    def layout(self, *blocks: dict[str, object], **meta: object) -> dict[str, object]:
        document = {"meta": meta, "blocks": list(blocks)}
        return page_blocks.hwpx_spec(document, lambda url: url.startswith("https://"))

    def lines(self, *blocks: dict[str, object]) -> list[object]:
        return [block["text"] for block in self.layout(*blocks)["scaffold"]["blocks"]]

    def test_each_block_of_a_hangul_file_has_a_look(self) -> None:
        shown = {"t": "Image", "c": [["", [], []], [], ["media/a.png", ""]]}
        wide = table([(1, 2, "매출")], [(1, 1, "1"), (1, 1, "2")], caption="표 이름")
        wide["c"][2] = [[{"t": "AlignLeft"}, {"t": "ColWidth", "c": 0.7}], [{"t": "AlignRight"}, {"t": "ColWidth", "c": 0.3}]]
        spec = self.layout(
            {"t": "Header", "c": [3, ["", [], []], words("절")]},
            {"t": "BulletList", "c": [[para("바깥"), {"t": "OrderedList", "c": [[10, {}, {}], [[para("안쪽")]]]}]]},
            {"t": "Figure", "c": [["", [], []], [None, [para("그림 이름")]], [{"t": "Plain", "c": [shown]}]]},
            {"t": "Para", "c": [shown]}, wide, {"t": "HorizontalRule"}, para("끝"),
        )
        self.assertEqual(list(zip([block.get("text", "표") for block in spec["scaffold"]["blocks"]], spec["looks"], strict=True)), [
            ("절", hwpx_look.Heading(3)), ("- 바깥", hwpx_look.Body(2)), ("  10. 안쪽", hwpx_look.Body(6)),
            ("", hwpx_look.Shown(captioned=True)), ("그림 이름", hwpx_look.Caption(above=False)), ("", hwpx_look.Shown()),
            ("표 이름", hwpx_look.Caption(above=True)), ("표", hwpx_look.Table(0, 0, ("LEFT", "RIGHT"), (0.7, 0.3), ((0, 0, 1, 2),))),
            ("---", hwpx_look.Body()), ("끝", hwpx_look.Body()),
        ])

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
        self.assertEqual([sheet.name for sheet in page_blocks.tables(document)[0]], ["Sheet 1", "지점별", "요약"])

    def test_a_sheet_keeps_what_the_table_says_about_its_rows(self) -> None:
        shaped = table([(1, 1, "서울"), (1, 1, "3")])
        shaped["c"][3] = [["", [], []], table([(1, 2, "지점별 건수")])["c"][4][0][3]]
        shaped["c"][4][0][1] = 1
        shaped["c"][5] = [["", [], []], table([(1, 1, "합계"), (1, 1, "3")])["c"][4][0][3]]
        (sheet,), _ = page_blocks.tables({"meta": {}, "blocks": [shaped]})
        self.assertEqual((sheet.head, sheet.foot, sheet.labels, sheet.merged), (1, 1, 1, ((0, 0, 1, 2),)))
        self.assertEqual(sheet.rows, [["지점별 건수", ""], ["서울", "3"], ["합계", "3"]])

    def test_a_formula_stands_in_the_cell_it_was_written_on(self) -> None:
        spanned = table([(2, 2, "버스"), (1, 1, "900,000")], [(1, 1, "288,000")])
        for row, source in enumerate(("=1", "=2")):
            spanned["c"][4][0][3][row][1][-1][0] = ["", ["n"], [["note", "x"], ["masc-formula", source]]]
        (sheet,), _ = page_blocks.tables({"meta": {}, "blocks": [spanned]})
        self.assertEqual(sheet.formulas, ((0, 2, "=1"), (1, 2, "=2")))

    def test_a_line_knows_which_of_its_words_a_table_gives(self) -> None:
        def span(source: str, *inside: dict[str, object]) -> dict[str, object]:
            return {"t": "Span", "c": [["", ["n"], [["masc-formula", source]]], list(inside)]}

        space = {"t": "Space"}
        line = {"t": "Para", "c": [
            space, *words("총액"), space, {"t": "Strong", "c": [span("=B2", *words("1,500"), *words("원"))]}, *words("과"), span("=B3", *words("20"), space),
        ]}
        head = {"t": "Header", "c": [1, ["", [], []], [*words("모두"), {"t": "LineBreak"}, span("=B2", *words("1,500"))]]}
        _, lines = page_blocks.tables({"meta": {}, "blocks": [head, {"t": "BulletList", "c": [[line]]}]})
        self.assertEqual([line.text for line in lines], ["모두 1,500", "- 총액 1,500원과20"])
        self.assertEqual(
            [[(line.text[link.start:link.stop], link.source) for link in line.links] for line in lines],
            [[("1,500", "=B2")], [("1,500원", "=B2"), ("20", "=B3")]],
        )

        # Every element is told of once: two that stand side by side, and one that holds another.
        sheet = table([(1, 1, "이름"), (1, 1, "값")], [(1, 1, "가"), (1, 1, "5")], [(1, 1, "나"), (1, 1, "7")], caption="표")
        beside = {"t": "Para", "c": [span("=B2", *words("5")), span("=B2", *words("5"))]}
        around = {"t": "Para", "c": [span("=B2", *words("나 "), span("=B3", *words("7")), *words("개"))]}
        sheets, lines = page_blocks.tables({"meta": {}, "blocks": [sheet, beside, around]})
        told = workbook.told(sheets, 4, lines)
        self.assertEqual((told["kept"], told["unread"]), (3, 0))
        self.assertEqual([(one["cell"], one["formula"]) for one in told["problems"]], [("나 7개", "=B2")])

    def test_the_text_beside_the_tables_keeps_its_order_and_their_places(self) -> None:
        def header(level: int, text: str) -> dict[str, object]:
            return {"t": "Header", "c": [level, ["", [], []], words(text)]}

        def figure(caption: str, *inside: dict[str, object]) -> dict[str, object]:
            return {"t": "Figure", "c": [["", [], []], [None, [para(caption)]], list(inside)]}

        picture = {"t": "Plain", "c": [{"t": "Image", "c": [["", [], []], [], ["media/a.png", ""]]}]}
        inner = {"t": "OrderedList", "c": [[3, {}, {}], [[para("안쪽")], [table([(1, 1, "a")], caption="재고")]]]}
        document = {"meta": {}, "blocks": [
            header(1, "견적서"),
            {"t": "DefinitionList", "c": [[words("유효 기간"), [[para("1월 31일")]]], [words("담당"), [[]]]]},
            table([(1, 1, "a")], caption="납품 내역"),
            {"t": "BulletList", "c": [[para("바깥"), inner], [para("둘째")]]},
            header(2, "그림"), figure("사진 이름", picture), figure("표의 이름", table([(1, 1, "a")])),
        ]}
        sheets, lines = page_blocks.tables(document)
        self.assertEqual([sheet.name for sheet in sheets], ["납품 내역", "재고", "표의 이름"])
        self.assertEqual(lines, [
            workbook.Heading(1, "견적서"), workbook.Words("유효 기간: 1월 31일"), workbook.Words("담당"), workbook.TableHere(0),
            workbook.Words("- 바깥", 1), workbook.Words("3. 안쪽", 2), workbook.TableHere(1, "4. "), workbook.Words("- 둘째", 1),
            workbook.Heading(2, "그림"), workbook.Words("사진 이름"), workbook.TableHere(2),
        ])
        titled = {"meta": {"title": {"t": "MetaInlines", "c": words("예산")}}, "blocks": []}
        self.assertEqual(page_blocks.tables(titled), ([], [workbook.Heading(1, "예산")]))

    def charts_last(self, *blocks: dict[str, object]) -> list[object]:
        moved = page_blocks.with_chart_tables_last({"meta": {}, "blocks": list(blocks)})
        return [block.get("text", block.get("rows")) for block in self.layout(*moved["blocks"])["scaffold"]["blocks"]]

    def chart(self, number: str, caption: str = "") -> dict[str, object]:
        """A chart that the Dashboard drew, and the table that it folded."""
        behind = table([(1, 1, number)])
        behind["c"][0] = ["", [], [["masc-chart-table", ""]]]
        drawing = {"t": "Plain", "c": [{"t": "Image", "c": [["", [], []], [], ["media/drawing-0.png", ""]]}]}
        return {"t": "Figure", "c": [["", [], []], [None, [para(caption)] if caption else []], [drawing, behind]]}

    def test_the_table_of_a_chart_follows_the_document(self) -> None:
        # The picture in a cell is no chart, and neither is one that the author put beside an open table.
        pictured = table([(1, 1, "1,200")])
        pictured["c"][4][0][3][0][1][0][4][0]["c"].append({"t": "Image", "c": [["", [], []], [], ["media/a.png", ""]]})
        beside = {"t": "Figure", "c": [["", [], [["masc-chart", "bar"]]], [None, [para("그리지 못함")]], [pictured]]}
        self.assertEqual(
            self.charts_last(self.chart("12100", "지점별"), beside, para("끝 글")),
            ["", "지점별", [["1,200"]], "", "그리지 못함", "끝 글", page_blocks.CHART_TABLES, "지점별", [["12100"]]],
        )
        self.assertEqual(self.charts_last(table([(1, 1, "a")]), para("끝 글")), [[["a"]], "끝 글"])

    def test_the_moved_tables_say_whose_numbers_they_hold(self) -> None:
        def header(text: str) -> dict[str, object]:
            return {"t": "Header", "c": [2, ["", [], []], words(text)]}

        moved = self.charts_last(
            header("강남점"), self.chart("1"), self.chart("2", "월별"), header("홍대점"), self.chart("3"), self.chart("4", "월별"),
            self.chart("5", "요일별"),
        )
        self.assertEqual(moved[moved.index(page_blocks.CHART_TABLES) + 1:], [
            "강남점", [["1"]], "강남점", "월별", [["2"]], "홍대점", [["3"]], "홍대점", "월별", [["4"]], "요일별", [["5"]],
        ])

    def test_spans_that_cross_are_not_merged_twice(self) -> None:
        crossed = table([(1, 1, "a"), (2, 1, "b"), (1, 1, "c")], [(1, 3, "d")])
        (sheet,), _ = page_blocks.tables({"meta": {}, "blocks": [crossed]})
        self.assertEqual(sheet.merged, ((0, 1, 2, 1),))

    def test_a_sheet_has_the_chart_that_the_page_drew(self) -> None:
        def figure(*inside: dict[str, object], kind: str = "line") -> dict[str, object]:
            said = [None, [para("월별 건수")]]
            return {"t": "Figure", "c": [["", [], [["masc-chart", kind]]], said, list(inside)]}

        drawing = {"t": "Plain", "c": [{"t": "Image", "c": [["", [], []], [], ["media/drawing-0.png", ""]]}]}
        plain = table([(1, 1, "10월"), (1, 1, "4")])
        (drawn, refused), _ = page_blocks.tables({"meta": {}, "blocks": [figure(drawing, plain), figure(plain)]})
        self.assertEqual((drawn.name, drawn.chart), ("월별 건수", "line"))
        self.assertEqual((refused.name, refused.chart), ("월별 건수", None))
        # The table marks no head, and the chart took its first row for one.
        self.assertEqual((drawn.head, refused.head), (1, 0))
        # The Dashboard reads the kind without its case and outer spaces. A page
        # may hold its own drawing under a kind that the Dashboard does not know.
        for kind, chart in (("Bar", "bar"), (" bar ", "bar"), ("donut", None), ("", None)):
            with self.subTest(kind=kind):
                (sheet,), _ = page_blocks.tables({"meta": {}, "blocks": [figure(drawing, plain, kind=kind)]})
                self.assertEqual((sheet.chart, sheet.rows), (chart, [["10월", "4"]]))

    def test_word_gets_the_parts_of_a_figure_one_below_the_other(self) -> None:
        def picture(name: str) -> dict[str, object]:
            return {"t": "Plain", "c": [{"t": "Image", "c": [["", [], []], [], [f"media/{name}.png", ""]]}]}

        def figure(*inner: dict[str, object], caption: str = "건수") -> dict[str, object]:
            return {"t": "Figure", "c": [["", [], []], [None, [para(caption)] if caption else []], list(inner)]}

        def styled(style: str, block: dict[str, object]) -> dict[str, object]:
            return {"t": "Div", "c": [["", [], [["custom-style", style]]], [block]]}

        def captioned(shown: dict[str, object]) -> list[dict[str, object]]:
            return [styled("Captioned Figure", shown), styled("Image Caption", para("건수"))]

        def parts(block: dict[str, object]) -> list[dict[str, object]]:
            match page_blocks.figures_in_a_column({"meta": {}, "blocks": [block]}):
                case {"blocks": [{"t": "Div", "c": [_, list(inner)]}]}:
                    return inner
                case other:
                    self.fail(f"unexpected {other}")

        held = table([(1, 1, "값")])
        above = styled("Table Caption", para("건수"))
        linked = {"t": "Plain", "c": [{"t": "Link", "c": [["", [], []], picture("a")["c"], ["https://example.org", ""]]}]}
        for name, block, expected in (
            ("chart and its table", figure(picture("chart"), para("원본"), held), [*captioned(picture("chart")), para("원본"), held]),
            ("two pictures", figure(picture("a"), picture("b")), [picture("a"), *captioned(picture("b"))]),
            ("picture with an address", figure(linked), captioned(linked)),
            ("table", figure(held), [above, held]),
            ("no caption", figure(picture("a"), held, caption=""), [picture("a"), held]),
            ("in a quotation", {"t": "Div", "c": [["", [], []], [{"t": "BlockQuote", "c": [figure(held)]}]]},
             [{"t": "BlockQuote", "c": [{"t": "Div", "c": [["", [], []], [above, held]]}]}]),
        ):
            with self.subTest(name):
                self.assertEqual(parts(block), expected)

    def test_word_puts_space_between_a_table_and_the_text_after_it(self) -> None:
        def box(*inner: dict[str, object], style: str = "") -> dict[str, object]:
            return {"t": "Div", "c": [["", [], [["custom-style", style]] if style else []], list(inner)]}

        def apart(block: dict[str, object]) -> dict[str, object]:
            return box(block, style="After Table")

        def numbered(*items: list[dict[str, object]]) -> dict[str, object]:
            return {"t": "OrderedList", "c": [[3, {"t": "Decimal"}, {"t": "Period"}], list(items)]}

        held, one, two = table([(1, 1, "값")]), para("하나"), para("둘")
        short = {"t": "Plain", "c": one["c"]}
        title = {"t": "Header", "c": [2, ["", [], []], words("제목")]}
        for name, before, after in (
            ("only the first text", [one, held, one, two], [one, held, apart(one), two]),
            ("a heading has its own", [held, title, one], [held, title, one]),
            ("two tables", [held, held, one], [held, held, apart(one)]),
            ("the table ends a box", [box(one, box(held)), box(two, one)], [box(one, box(held)), box(apart(two), one)]),
            ("an empty box between", [held, box(), one], [held, box(), apart(one)]),
            ("a caption has its own", [held, box(one, style="Table Caption"), held, two],
             [held, box(one, style="Table Caption"), held, apart(two)]),
            ("a list after the table", [held, numbered([one], [two])], [held, numbered([apart(one)], [two])]),
            ("a table in a list", [{"t": "BulletList", "c": [[one, held], [two]]}, one],
             [{"t": "BulletList", "c": [[one, held], [apart(two)]]}, one]),
            ("text without a paragraph", [held, box(short), short], [held, box(apart(one)), short]),
            ("a list of short lines", [held, numbered([short], [short])],
             [held, numbered([box(one, style="Compact After Table")], [short])]),
        ):
            with self.subTest(name):
                self.assertEqual(page_blocks.word_document({"meta": {}, "blocks": before}), {"meta": {}, "blocks": after})

        # pandoc makes up a plain style for a name that its reference lacks.
        styles = ET.fromstring(f'<w:styles xmlns:w="{word_reference.W}">{word_reference.styles()}</w:styles>')
        spaces = {
            style.find(f"{WORD}name").get(f"{WORD}val"): style.find(f"{WORD}pPr/{WORD}spacing")
            for style in styles.iter(f"{WORD}style")
        }
        for name in ("After Table", "Compact After Table"):
            self.assertGreater(int(spaces[name].get(f"{WORD}before")), 0)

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
