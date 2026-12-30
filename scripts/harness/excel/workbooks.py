"""Write the Excel files that an editor is measured with: one for each feature.

    uv run --with xlsxwriter scripts/harness/excel/workbooks.py <folder>
"""

from collections.abc import Callable
from datetime import datetime
from pathlib import Path
import struct
import sys
import zlib

import xlsxwriter
from xlsxwriter.workbook import Workbook
from xlsxwriter.worksheet import Worksheet

MONTHS = 12
SIDE = 8  # pixels


def _png() -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + b"\x20\x80\xd0" * SIDE for _ in range(SIDE))
    header = struct.pack(">IIBBBBB", SIDE, SIDE, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def _budget(book: Workbook) -> Worksheet:
    """A year of money: what every feature below is put on."""
    sheet = book.add_worksheet("예산")
    sheet.write_row(0, 0, ["월", "수입", "지출"])
    for month in range(1, MONTHS + 1):
        sheet.write_row(month, 0, [f"{month}월", 100000 + month * 5000, 80000 + month * 3000])
    return sheet


def formulas(book: Workbook, sheet: Worksheet) -> None:
    for row in range(1, MONTHS + 1):
        sheet.write_formula(row, 3, f"=B{row + 1}-C{row + 1}", None, 20000 + row * 2000)
    sheet.write_formula("D15", "=SUM(D2:D13)", None, 396000)
    sheet.write_formula("D16", '=SUMIFS(D2:D13,B2:B13,">120000")', None, 296000)
    sheet.write_formula("D17", '=IFERROR(VLOOKUP("3월",A2:D13,4,FALSE),0)', None, 26000)


def new_functions(book: Workbook, sheet: Worksheet) -> None:
    sheet.write_formula("E15", '=XLOOKUP("3월",A2:A13,B2:B13)', None, 115000)
    sheet.write_formula("E16", "=_xlfn.LET(_xlpm.x,B2,_xlpm.x*2)", None, 210000)
    sheet.write_dynamic_array_formula("G2:G4", "=SORT(UNIQUE(C2:C4))", None, 83000)
    sheet.write_column("G3", [86000, 89000])  # the library writes 0 in all but the first cell


def cell_formats(book: Workbook, sheet: Worksheet) -> None:
    sheet.write("E2", 1234567, book.add_format({"num_format": '#,##0"원"', "bold": True, "bg_color": "#E8EDF4", "border": 1}))
    sheet.write("E3", 0.125, book.add_format({"num_format": "0.0%", "font_color": "#C00000", "align": "center"}))
    sheet.write_datetime("E4", datetime(2026, 12, 30), book.add_format({"num_format": "yyyy-mm-dd"}))
    sheet.write_rich_string("E5", book.add_format({"bold": True}), "굵게", " 보통")


def layout(book: Workbook, sheet: Worksheet) -> None:
    sheet.merge_range("E2:F3", "합친 칸", book.add_format({"align": "center"}))
    sheet.freeze_panes(1, 1)
    sheet.set_column(0, 0, 24)
    sheet.set_row(5, None, None, {"level": 1, "hidden": True})
    sheet.set_tab_color("#2A78D6")


def filters_and_rules(book: Workbook, sheet: Worksheet) -> None:
    sheet.autofilter("A1:C13")
    sheet.data_validation("E2:E9", {"validate": "list", "source": ["예", "아니요"]})
    sheet.conditional_format("B2:B13", {"type": "data_bar"})
    sheet.conditional_format("C2:C13", {"type": "3_color_scale"})
    sheet.conditional_format("A2:A13", {"type": "text", "criteria": "containing", "value": "1", "format": book.add_format({"bold": True})})


def notes_and_links(book: Workbook, sheet: Worksheet) -> None:
    sheet.write_comment("B2", "메모예요")
    sheet.write_url("E2", "https://example.org/", string="출처")


def charts(book: Workbook, sheet: Worksheet) -> None:
    for place, kind in (("E2", "column"), ("E18", "line"), ("E34", "pie")):
        chart = book.add_chart({"type": kind})
        assert chart is not None
        chart.add_series({"name": "=예산!$B$1", "categories": "=예산!$A$2:$A$13", "values": "=예산!$B$2:$B$13"})
        chart.set_title({"name": "달마다 수입"})
        sheet.insert_chart(place, chart)


def pictures(book: Workbook, sheet: Worksheet) -> None:
    from io import BytesIO

    sheet.insert_image("E2", "dot.png", {"image_data": BytesIO(_png())})


def sparklines(book: Workbook, sheet: Worksheet) -> None:
    sheet.add_sparkline("E2", {"range": "예산!B2:B13"})


def tables(book: Workbook, sheet: Worksheet) -> None:
    sheet.add_table("E1:F4", {"name": "점수", "data": [["가", 1], ["나", 2], ["다", 3]], "columns": [{"header": "이름"}, {"header": "값"}]})
    book.define_name("수입", "=예산!$B$2:$B$13")


def printing(book: Workbook, sheet: Worksheet) -> None:
    sheet.set_landscape()
    sheet.print_area("A1:C13")
    sheet.repeat_rows(0)
    sheet.set_header("&C예산")


def protection(book: Workbook, sheet: Worksheet) -> None:
    sheet.write_blank("Z1", None, book.add_format({"locked": False}))  # the cell that onlyoffice.sh changes
    sheet.protect("", {"select_locked_cells": True})


FEATURES: tuple[Callable[[Workbook, Worksheet], None], ...] = (
    formulas, new_functions, cell_formats, layout, filters_and_rules, notes_and_links,
    charts, pictures, sparklines, tables, printing, protection,
)


def write_all(folder: Path) -> tuple[Path, ...]:
    folder.mkdir(parents=True, exist_ok=True)
    written = []
    for feature in FEATURES:
        path = folder / f"{feature.__name__}.xlsx"
        with xlsxwriter.Workbook(path) as book:
            feature(book, _budget(book))
        written.append(path)
    return tuple(written)


if __name__ == "__main__":
    for workbook in write_all(Path(sys.argv[1])):
        print(workbook.name)
