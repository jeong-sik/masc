"""Write tables as an Excel workbook, one sheet for each.

Each table starts at A1, where the formulas of its page count from. What the
page says beside its tables goes on a sheet of its own in front of them.

A cell becomes a number or a date only when Excel shows it again exactly as it
was written. Everything else stays text, and text is never read as a formula.
A formula comes from what the page says of a cell, beside the text it shows.
"""

from collections.abc import Iterator, Sequence
from dataclasses import dataclass
from datetime import date
from decimal import Decimal
from itertools import accumulate
import math
import re
from typing import Literal
import unicodedata

import page_color
import sheet_formula
from sheet_formula import EXACT_DIGITS

FONT = "맑은 고딕"
INK = "#1F2937"
MUTED = "#64748B"
LINE = "#D5DCE5"
HEAD_LINE = "#94A3B8"
HEAD_FILL, LABEL_FILL = "#E8EDF4", "#F6F8FB"
# How much of the color of the page is in each of them.
HEAD_SHARE, LABEL_SHARE = 0.10, 0.04
INPUT_FILL = "#FFF6CC"
LINK = "#1D5FBF"
HEAT_LOW, HEAT_HIGH = "#F4F8FE", "#86AEEA"
SERIES_COLORS = ("#2A78D6", "#EB6834", "#1BAF7A", "#EDA100", "#E87BA4", "#008300", "#4A3AA7", "#E34948")

LONGEST_CELL = 32767  # characters, a limit of Excel
# Excel takes 255 and counts an emoji as two.
LONGEST_WORDS_IN_FORMULA = 127
LONGEST_LINK = 2079  # more of its text, and XlsxWriter writes no link at all
LONGEST_SHEET_NAME = 31
FIRST_YEAR = 1901  # Excel counts a February 29 in 1900.
# Widths are counted in digits of the workbook's font.
NARROWEST_COLUMN, WIDEST_COLUMN, CELL_PADDING, FILTER_BUTTON = 8, 56, 4, 3
WIDEST_PORTRAIT_SHEET = 95
A4 = 9
WHOLE_WIDTH_ON_ONE_PAGE = (1, 0)
LINE_HEIGHT = 17  # points, for the workbook's font at its usual size
CHART_SIZE = {"width": 640, "height": 360}
TEXT_SHEET = "안내"
TITLE_SIZE, SECTION_SIZE, PART_SIZE = 18, 13, 11
INPUTS_SAID = "노란 칸의 숫자를 고치면 수식이 든 칸이 따라 바뀝니다."
TEXT_STAYS_SAID = "표의 숫자를 고쳐도 이 시트의 글은 바뀌지 않습니다."
TEXT_FOLLOWS_SAID = "표의 숫자를 고치면 이 시트에서는 표에 이은 숫자만 따라 바뀝니다. 나머지 글은 그대로입니다."
# The answer to the author of a page holds this many, and says how many there are.
MOST_PROBLEMS_TOLD = 20
NOTE_LOOK = {"author": "masc", "font_name": FONT, "font_size": 9, "width": 320, "height": 120}

NUMBER = re.compile(r"(?P<sign>[-+]?)(?P<whole>0|[1-9]\d{0,2}(?:,\d{3})+|[1-9]\d*)(?:\.(?P<part>\d+))?(?P<percent>%?)")
DAY = re.compile(r"\d{4}-\d{2}-\d{2}")
DAY_SHAPE = "yyyy-mm-dd"
# Every digit a number has. XlsxWriter would tie a bare General to the first cell's shape.
PLAIN_SHAPE = "General;-General"
# A postal code or a phone number: its zero is part of the name.
CODE = re.compile(r"0\d+")

Merge = tuple[int, int, int, int]  # first row, first column, rows, columns
ChartKind = Literal["column", "stacked", "bar", "line", "area", "pie", "heatmap"]


def chart_kind(said: str) -> ChartKind | None:
    """The chart that a data-masc-chart asks for, read as the Dashboard reads it.

    None for a name it does not draw: that figure's table goes out on its own."""
    match said.strip().lower():
        case "column" | "stacked" | "bar" | "line" | "area" | "pie" | "heatmap" as kind:
            return kind
        case _:
            return None


@dataclass(frozen=True, slots=True)
class Sheet:
    name: str
    rows: list[list[str]]
    head: int = 0  # rows that name the columns
    foot: int = 0  # rows that sum the others up
    labels: int = 0  # columns that name the rows
    merged: tuple[Merge, ...] = ()
    formulas: tuple[tuple[int, int, str], ...] = ()  # row, column and what the page wrote there
    chart: ChartKind | None = None  # the data-masc-chart that the page drew from this table
    colors: Sequence[page_color.Color] = ()  # what that chart has for each series in turn

    @property
    def width(self) -> int:
        return max((len(row) for row in self.rows), default=0)

    @property
    def body(self) -> range:
        return range(self.head, len(self.rows) - self.foot)


@dataclass(frozen=True, slots=True)
class Link:
    """An element of a line whose number the page takes from a cell of a table."""

    start: int
    stop: int
    source: str  # what the page wrote: ='표 이름'!B2


@dataclass(frozen=True, slots=True)
class Heading:
    level: int
    text: str
    links: tuple[Link, ...] = ()


@dataclass(frozen=True, slots=True)
class Words:
    text: str
    depth: int = 0  # how many lists hold it
    links: tuple[Link, ...] = ()


@dataclass(frozen=True, slots=True)
class TableHere:
    """Where a table stood among the text. Its sheet is [number] places into the list of sheets."""

    number: int
    lead: str = ""  # the mark or the term that the page put in front of it


Line = Heading | Words | TableHere


@dataclass(frozen=True, slots=True)
class Number:
    value: Decimal
    shape: str


Value = str | date | Number


def read(text: str) -> Value:
    if DAY.fullmatch(text):
        try:
            day = date.fromisoformat(text)
        except ValueError:
            return text
        return day if day.year >= FIRST_YEAR else text
    match = NUMBER.fullmatch(text)
    if match is None:
        return text
    digits = Decimal(text.rstrip("%").replace(",", ""))
    if len(digits.as_tuple().digits) > EXACT_DIGITS or (digits == 0 and text.startswith("-")):
        return text
    shape = "#,##0" if "," in match["whole"] else "0"
    if match["part"]:
        shape += "." + "0" * len(match["part"])
    shape += match["percent"]
    if match["sign"] == "+":
        shape = f"+{shape};-{shape}"
    # scaleb keeps the last zero of 20.0%, which says how exactly the page shows it.
    return Number(digits.scaleb(-2) if match["percent"] else digits, shape)


def read_cells(sheet: Sheet) -> list[list[Value]]:
    """Every row at full width. The names of the columns stay words, and so does a column of codes."""
    rows = [row + [""] * (sheet.width - len(row)) for row in sheet.rows]
    codes = {column for column in range(sheet.width) if any(CODE.fullmatch(rows[row][column]) for row in sheet.body)}
    return [
        [text if number < sheet.head or column in codes else read(text) for column, text in enumerate(row)]
        for number, row in enumerate(rows)
    ]


def sheet_name(raw: str, index: int, used: set[str]) -> str:
    # XlsxWriter would read SORT( as a function, even in the quoted name of a sheet.
    cleaned = re.sub(r"(?<=[A-Z])\(", " (", re.sub(r"[\\/?*\[\]:]", " ", raw)).strip(" '")[:LONGEST_SHEET_NAME].rstrip(" '")
    base = cleaned or f"Sheet {index}"
    name = base
    suffix = 2
    while name.lower() in used:
        tag = f" ({suffix})"
        name = base[: LONGEST_SHEET_NAME - len(tag)] + tag
        suffix += 1
    used.add(name.lower())
    return name


def shown_width(text: str) -> int:
    """How many digits wide the longest line is. A Korean letter takes two."""
    return max(
        (sum(2 if unicodedata.east_asian_width(letter) in "WF" else 1 for letter in line) for line in text.split("\n")),
        default=0,
    )


def column_widths(sheet: Sheet, filtered: bool) -> list[int]:
    covered = {
        (row + down, column + across)
        for row, column, rows, columns in sheet.merged if columns > 1
        for down in range(rows) for across in range(columns)
    }
    widths = [NARROWEST_COLUMN] * sheet.width
    for number, row in enumerate(sheet.rows):
        button = FILTER_BUTTON if filtered and number < sheet.head else 0
        for column, text in enumerate(row):
            if (number, column) not in covered:
                widths[column] = max(widths[column], shown_width(text) + CELL_PADDING + button)
    return [min(width, WIDEST_COLUMN) for width in widths]


def number_columns(sheet: Sheet, values: list[list[Value]]) -> set[int]:
    """The columns whose body holds numbers and nothing else."""
    found = set()
    for column in range(sheet.width):
        cells = [values[row][column] for row in sheet.body if values[row][column] != ""]
        if cells and all(isinstance(cell, Number) for cell in cells):
            found.add(column)
    return found


def total(sheet: Sheet, values: list[list[Value]], column: int) -> Decimal | None:
    cells = [values[row][column] for row in sheet.body]
    numbers = [cell.value for cell in cells if isinstance(cell, Number)]
    return sum(numbers, Decimal(0)) if numbers and all(isinstance(c, Number) or c == "" for c in cells) else None


def total_formulas(sheet: Sheet, values: list[list[Value]]) -> dict[sheet_formula.Place, sheet_formula.Term]:
    """A sum for each number of the first total row that is the sum of its column."""
    row = sheet.body.stop
    if sheet.foot == 0 or len(sheet.body) == 0:
        return {}
    return {
        (row, column): sheet_formula.Over("SUM", (sheet_formula.Area(
            sheet_formula.Cell(sheet.body[0], column), sheet_formula.Cell(sheet.body[-1], column)
        ),))
        for column, value in enumerate(values[row])
        if isinstance(value, Number) and value.value == total(sheet, values, column)
    }


def held(value: Value) -> sheet_formula.Content:
    match value:
        case Number(amount, _):
            return amount
        case date():
            return sheet_formula.Held.DAY
        case "":
            return sheet_formula.Held.NOTHING
        case str():
            return sheet_formula.Held.WORDS


def read_formulas(sheet: Sheet, values: list[list[Value]]) -> dict[sheet_formula.Place, sheet_formula.Kept | sheet_formula.Refused]:
    """What becomes of each formula of the page, and the totals that are formulas of their own."""
    found: dict[sheet_formula.Place, sheet_formula.Kept | sheet_formula.Refused] = {}
    terms: dict[sheet_formula.Place, sheet_formula.Term] = {}
    for row, column, source in sheet.formulas:
        try:
            terms[row, column] = sheet_formula.read(source)
        except sheet_formula.Unworkable as problem:
            found[row, column] = sheet_formula.Refused(str(problem))
    named = {(row, column) for row, column, _ in sheet.formulas}
    totals = {place: term for place, term in total_formulas(sheet, values).items() if place not in named}
    cells = {(row, column): held(value) for row, line in enumerate(values) for column, value in enumerate(line)}
    settled = sheet_formula.settle({**terms, **totals}, cells)
    # Nobody wrote the sum of a total row, so nobody is told when it does not hold.
    return found | {
        place: result for place, result in settled.items()
        if place in named or isinstance(result, sheet_formula.Kept)
    }


def inputs(
    sheet: Sheet, values: list[list[Value]], formulas: dict[sheet_formula.Place, sheet_formula.Kept | sheet_formula.Refused]
) -> set[sheet_formula.Place]:
    """The numbers to change in a table that its page wrote formulas for: what the formulas read and do not work out.

    The colors of a heat map already say something of each number, so it marks none.
    """
    if sheet.chart == "heatmap":
        return set()
    kept = {place: formula.term for place, formula in formulas.items() if isinstance(formula, sheet_formula.Kept)}
    if not any((row, column) in kept for row, column, _ in sheet.formulas):
        return set()
    read = {place for term in kept.values() for area in sheet_formula.references(term) for place in sheet_formula.places(area)}
    return {
        (row, column) for row, line in enumerate(values) for column, value in enumerate(line)
        if isinstance(value, Number) and (row, column) in read and (row, column) not in formulas
    }


@dataclass(frozen=True, slots=True)
class Problem:
    """A cell that does not follow the others in the exported workbook."""

    sheet: str
    cell: str
    why: str
    source: str | None = None
    gives: Decimal | None = None


def fixed_totals(
    sheet: Sheet, values: list[list[Value]], formulas: dict[sheet_formula.Place, sheet_formula.Kept | sheet_formula.Refused]
) -> list[sheet_formula.Place]:
    """The numbers of the total rows that stay as they are under a formula, a tax under a sum among them."""
    return [
        (row, column) for row in range(sheet.body.stop, len(values)) for column, value in enumerate(values[row])
        if isinstance(value, Number) and (row, column) not in formulas
        and any(isinstance(formulas.get((above, column)), sheet_formula.Kept) for above in range(sheet.head, row))
    ]


@dataclass(frozen=True, slots=True)
class Filled:
    """A table as its sheet will hold it."""

    sheet: Sheet
    name: str
    values: list[list[Value]]
    formulas: dict[sheet_formula.Place, sheet_formula.Kept | sheet_formula.Refused]


def fill(sheets: list[Sheet], names: list[str]) -> list[Filled]:
    return [
        Filled(sheet, name, values := read_cells(sheet), read_formulas(sheet, values))
        for sheet, name in zip(sheets, names, strict=True)
    ]


@dataclass(frozen=True, slots=True)
class Follows:
    """A number of a line, from [start] to [stop], that the workbook reads from a cell."""

    start: int
    stop: int
    place: str
    shape: str


NO_TABLE = (-1, 0)  # where the number of a line stands: in no table


def follow(text: str, link: Link, tables: list[Filled]) -> Follows | sheet_formula.Refused:
    try:
        named, cell = sheet_formula.read_one_cell(link.source)
    except sheet_formula.Unworkable as problem:
        return sheet_formula.Refused(str(problem))
    if named is None:
        found = tables
    else:
        # The author knows the caption, and the sheet can have another name: cut, or with a number behind it.
        found = [table for table in tables if table.sheet.name == named] or [table for table in tables if table.name == named]
    if len(found) != 1:
        return sheet_formula.Refused(
            "표가 하나가 아니면 표 이름도 적어야 합니다: ='표 이름'!B2" if named is None
            else "이름이 같은 표가 여럿입니다. 캡션을 서로 다르게 적어야 합니다" if found
            else "그런 이름의 표가 없습니다"
        )
    table = found[0]
    numbers = list(NUMBER.finditer(text, link.start, link.stop))
    shown = read(numbers[0][0]) if len(numbers) == 1 else ""
    if not isinstance(shown, Number):
        return sheet_formula.Refused("수식이 붙은 글에는 숫자가 하나만 있어야 합니다")
    place = (cell.row, cell.column)
    held_there: dict[sheet_formula.Place, sheet_formula.Content] = {NO_TABLE: shown.value}
    if cell.row < len(table.values) and cell.column < table.sheet.width:
        formula = table.formulas.get(place)
        held_there[place] = (
            formula.value if isinstance(formula, sheet_formula.Kept) else held(table.values[cell.row][cell.column])
        )
    match sheet_formula.settle({NO_TABLE: cell}, held_there)[NO_TABLE]:
        case sheet_formula.Kept():
            return Follows(*numbers[0].span(), sheet_formula.in_sheet(table.name, cell), shown.shape)
        case sheet_formula.Refused() as refused:
            return refused


def in_words(text: str) -> Iterator[str]:
    """The words as the pieces of a formula, which takes only short ones."""
    for number, line in enumerate(text.split("\n")):
        if number:
            yield "CHAR(10)"
        # XlsxWriter would read SORT( as a function, even in quoted words.
        for words in re.split(r"(?=\()", line):
            for start in range(0, len(words), LONGEST_WORDS_IN_FORMULA):
                yield '"' + words[start:start + LONGEST_WORDS_IN_FORMULA].replace('"', '""') + '"'


def line_formula(line: Heading | Words, tables: list[Filled]) -> tuple[str | None, list[Follows | sheet_formula.Refused]]:
    """The formula that says the line with the numbers of the tables, and what became of each of its links."""
    results = [
        sheet_formula.Refused("안에 수식이 붙은 글이 또 있습니다. 숫자마다 따로 감싸야 합니다")
        if any(other is not link and link.start <= other.start and other.stop <= link.stop for other in line.links)
        else follow(line.text, link, tables)
        for link in line.links
    ]
    pieces: list[str] = []
    at = 0
    for result in results:
        if isinstance(result, Follows):
            pieces += [*in_words(line.text[at:result.start]), f'TEXT({result.place},"{result.shape}")']
            at = result.stop
    if not pieces:
        return None, results
    formula = "=" + "&".join([*pieces, *in_words(line.text[at:])])
    if len(formula) > sheet_formula.LONGEST_FORMULA:
        long = sheet_formula.Refused("줄이 길어서 수식으로 쓸 수 없습니다")
        return None, [long if isinstance(result, Follows) else result for result in results]
    return formula, results


def check_formulas(sheets: list[Sheet], lines: Sequence[Line] = ()) -> tuple[int, list[Problem]]:
    """How many formulas the workbook of these tables holds, and every number that is left without one."""
    used: set[str] = set()
    tables = fill(sheets, [sheet_name(sheet.name, index, used) for index, sheet in enumerate(sheets, start=1)])
    kept = 0
    problems: list[Problem] = []
    for table in tables:
        sheet, name, values, formulas = table.sheet, table.name, table.values, table.formulas
        kept += sum(isinstance(formula, sheet_formula.Kept) for formula in formulas.values())
        for row, column, source in sheet.formulas:
            match formulas[row, column]:
                case sheet_formula.Refused(why, gives):
                    cell = sheet_formula.address(sheet_formula.Cell(row, column))
                    problems.append(Problem(name, cell, why, sheet_formula.quoted(source), gives))
                case sheet_formula.Kept():
                    pass
        problems += [
            Problem(name, sheet_formula.address(sheet_formula.Cell(*place)), "위의 수식이 바뀌어도 이 숫자는 그대로입니다")
            for place in fixed_totals(sheet, values, formulas)
        ]
    for line in lines:
        if not isinstance(line, (Heading, Words)):
            continue
        for link, result in zip(line.links, line_formula(line, tables)[1], strict=True):
            match result:
                case sheet_formula.Refused(why, gives):
                    said = sheet_formula.quoted(line.text[link.start:link.stop])
                    problems.append(Problem(TEXT_SHEET, said, why, sheet_formula.quoted(link.source), gives))
                case Follows():
                    kept += 1
    return kept, problems


def told(sheets: list[Sheet], written: int, lines: Sequence[Line] = ()) -> dict[str, object]:
    """The answer for an author who wrote so many formulas on the page."""
    kept, problems = check_formulas(sheets, lines)

    def one(problem: Problem) -> dict[str, str]:
        said = {"table": problem.sheet, "cell": problem.cell, "why": problem.why}
        if problem.source is not None:
            said["formula"] = problem.source
        if problem.gives is not None:
            said["gives"] = f"{problem.gives:,f}"
        return said

    return {
        "kept": kept, "problem_count": len(problems),
        "problems": [one(problem) for problem in problems[:MOST_PROBLEMS_TOLD]],
        "unread": written - sum(len(sheet.formulas) for sheet in sheets)
        - sum(len(line.links) for line in lines if isinstance(line, (Heading, Words))),
    }


def note(source: str, refused: sheet_formula.Refused) -> str:
    lines = [
        "이 칸에는 페이지에 보이는 값을 그대로 넣었습니다. 다른 칸을 고쳐도 바뀌지 않습니다.",
        f"적힌 수식: {sheet_formula.quoted(source)}",
    ]
    if refused.gives is not None:
        lines.append(f"계산한 값: {refused.gives:,f}")
    return "\n".join([*lines, f"넣지 않은 이유: {refused.why}"])


def plottable(sheet: Sheet, values: list[list[Value]]) -> bool:
    return (
        sheet.head == 1 and sheet.width > 1 and len(sheet.body) > 0 and not sheet.merged
        and all(isinstance(values[row][column], Number) or values[row][column] == ""
                for row in sheet.body for column in range(1, sheet.width))
    )


def slice_places(amounts: Sequence[Value]) -> list[int]:
    """Which slice each row is. The page has none for an empty cell, and passes no color over for it."""
    return [count - 1 for count in accumulate(int(isinstance(amount, Number)) for amount in amounts)]


def axis_shapes(sheet: Sheet, values: list[list[Value]]) -> tuple[str, str]:
    """How a chart writes the names and the amounts of its table on the axes."""
    names = {shape_of(values[row][0]) for row in sheet.body}
    amounts = [cell for row in sheet.body for cell in values[row][1:] if isinstance(cell, Number)]
    return names.pop() if len(names) == 1 else "General", amount_shape(amounts)


def shape_of(value: Value) -> str:
    match value:
        case Number(_, shape):
            return shape
        case date():
            return DAY_SHAPE
        case str():
            return "General"


def amount_shape(amounts: list[Number]) -> str:
    """One shape for the marks of an axis, which stand between the amounts of the table."""
    shares = ["%" in amount.shape for amount in amounts]
    commas = any("," in amount.shape for amount in amounts)
    if any(shares) != all(shares) or not (any(shares) or commas):
        return PLAIN_SHAPE
    values = [amount.value * 100 if any(shares) else amount.value for amount in amounts]
    spread = max(values) - min(values) or max(values)
    # About ten marks cover the spread, so they need one digit below its first.
    decimals = max(0, 1 - spread.adjusted())
    return ("#,##0" if commas else "0") + ("." + "0" * decimals if decimals else "") + ("%" if any(shares) else "")


class Writer:
    def __init__(self, book: object, accent: page_color.Color | None) -> None:
        self.book = book
        self.head_fill = HEAD_FILL if accent is None else "#" + accent.tint(HEAD_SHARE)
        self.label_fill = LABEL_FILL if accent is None else "#" + accent.tint(LABEL_SHARE)
        self.formats: dict[tuple[tuple[str, object], ...], object] = {}

    def format(self, **looks: object) -> object:
        key = tuple(sorted(looks.items()))
        if key not in self.formats:
            self.formats[key] = self.book.add_format({
                "font_name": FONT, "font_size": 10, "font_color": INK, "text_wrap": True, "valign": "top",
                "align": "left", "indent": 1,
                "bottom": 1, "bottom_color": LINE, **looks,
            })
        return self.formats[key]

    def looks(self, sheet: Sheet, row: int, column: int, numbers: set[int]) -> dict[str, object]:
        side: dict[str, object] = {"align": "right"} if column in numbers else {}
        if row < sheet.head:
            return {**side, "bold": True, "bg_color": self.head_fill, "bottom_color": HEAD_LINE, "valign": "vcenter"}
        if row not in sheet.body:
            return {**side, "bold": True, "top": 1, "top_color": HEAD_LINE, "bg_color": self.label_fill}
        if column < sheet.labels:
            return {"bold": True, "bg_color": self.label_fill}
        return side

    def cell(
        self, page: object, row: int, column: int, value: Value, looks: dict[str, object], formula: sheet_formula.Kept | None
    ) -> None:
        match value:
            case Number(amount, shape):
                look = self.format(**{**looks, "align": "right"}, num_format=shape)
                if formula is None:
                    page.write_number(row, column, float(amount), look)
                else:
                    page.write_formula(row, column, "=" + sheet_formula.written(formula.term), look, float(formula.value))
            case date():
                page.write_datetime(row, column, value, self.format(**looks, num_format=DAY_SHAPE))
            case "":
                page.write_blank(row, column, None, self.format(**looks))
            case str():
                page.write_string(row, column, value, self.format(**looks))

    def text(self, lines: Sequence[Line], tables: list[Filled], name: str) -> None:
        """What the page says beside its tables, one line under the other, with a link where each table stood."""
        page = self.book.add_worksheet(name)
        row = 0
        follows = False

        def write(text: str, formula: str | None = None, **looks: object) -> None:
            nonlocal row, follows
            look = self.format(**{"bottom": 0, **looks})
            if formula is not None:
                page.write_formula(row, 0, formula, look, text)
                row += 1
                follows = True
                return
            for start in range(0, len(text), LONGEST_CELL):
                page.write_string(row, 0, text[start:start + LONGEST_CELL], look)
                row += 1

        for line in lines:
            match line:
                case Heading(level, text, _):
                    if row:
                        row += 1
                    size = TITLE_SIZE if level == 1 else SECTION_SIZE if level == 2 else PART_SIZE
                    write(text, line_formula(line, tables)[0], bold=True, font_size=size)
                case Words(text, depth, _):
                    write(text, line_formula(line, tables)[0], indent=depth + 1)
                case TableHere(number, lead):
                    place = "internal:" + sheet_formula.in_sheet(tables[number].name, sheet_formula.Cell(0, 0))
                    look = self.format(bottom=0, font_color=LINK, underline=1)
                    page.write_url(row, 0, place, look, (lead + tables[number].sheet.name)[:LONGEST_LINK])
                    row += 1
        if follows or any(inputs(table.sheet, table.values, table.formulas) for table in tables):
            row += 1
            write(TEXT_FOLLOWS_SAID if follows else TEXT_STAYS_SAID, font_color=MUTED)
        page.set_column(0, 0, WIDEST_PORTRAIT_SHEET)
        self.paper(page)

    def under(self, page: object, row: int, widths: list[int], text: str) -> None:
        """A line under a table and no wider than it, so that a chart beside the table does not cover it."""
        look = self.format(bottom=0, font_color=MUTED)
        if len(widths) > 1:
            page.merge_range(row, 0, row, len(widths) - 1, text, look)
        else:
            page.write_string(row, 0, text, look)
        # No reader of a workbook makes room for the lines of a merged cell.
        lines = math.ceil((shown_width(text) + CELL_PADDING) / sum(widths))
        page.set_row(row, lines * LINE_HEIGHT)

    def paper(self, page: object) -> None:
        page.hide_gridlines(2)
        page.set_paper(A4)
        page.fit_to_pages(*WHOLE_WIDTH_ON_ONE_PAGE)
        page.set_footer("&C&P / &N")

    def sheet(self, table: Filled) -> None:
        sheet, name, values, formulas = table.sheet, table.name, table.values, table.formulas
        for row in sheet.rows:
            for text in row:
                if len(text) > LONGEST_CELL:
                    raise ValueError(f"a cell of {name} is longer than the {LONGEST_CELL} characters Excel holds")
        page = self.book.add_worksheet(name)
        numbers = number_columns(sheet, values)
        for row, column, down, across in sheet.merged:
            look = self.format(**self.looks(sheet, row, column, numbers))
            page.merge_range(row, column, row + down - 1, column + across - 1, "", look)
        covered = {
            (row + y, column + x)
            for row, column, down, across in sheet.merged for y in range(down) for x in range(across) if (y, x) != (0, 0)
        }
        kept = {place: formula for place, formula in formulas.items() if isinstance(formula, sheet_formula.Kept)}
        changed = inputs(sheet, values, formulas)
        for row, cells in enumerate(values):
            for column, value in enumerate(cells):
                if (row, column) in covered:
                    continue
                looks = self.looks(sheet, row, column, numbers)
                if (row, column) in changed:
                    looks = {**looks, "bg_color": INPUT_FILL}
                self.cell(page, row, column, value, looks, kept.get((row, column)))
        for row, column, source in sheet.formulas:
            match formulas[row, column]:
                case sheet_formula.Refused() as refused:
                    page.write_comment(row, column, note(source, refused), NOTE_LOOK)
                case sheet_formula.Kept():
                    pass
        # A filter also sorts, and that would leave some formulas with the cells of another row.
        filtered = sheet.head == 1 and not sheet.merged and len(sheet.body) > 1 and all(
            sheet_formula.survives_sorting(formula.term, row, sheet.body) for (row, _), formula in kept.items()
        )
        widths = column_widths(sheet, filtered)
        for column, width in enumerate(widths):
            page.set_column(column, column, width)
        if changed:
            self.under(page, len(values) + 1, widths, INPUTS_SAID)
        if filtered:
            page.autofilter(0, 0, sheet.body[-1], sheet.width - 1)
        if sheet.head and len(sheet.body) > 0:
            page.freeze_panes(sheet.head, sheet.labels if sheet.labels < sheet.width else 0)
            page.repeat_rows(0, sheet.head - 1)
        self.paper(page)
        if sum(widths) > WIDEST_PORTRAIT_SHEET:
            page.set_landscape()
        if sheet.chart is not None and plottable(sheet, values):
            self.chart(page, sheet, name, sheet.chart, values)

    def chart(self, page: object, sheet: Sheet, name: str, kind: ChartKind, values: list[list[Value]]) -> None:
        first, last = sheet.body[0], sheet.body[-1]
        match kind:
            case "heatmap":
                page.conditional_format(first, 1, last, sheet.width - 1, {
                    "type": "2_color_scale", "min_color": HEAT_LOW, "max_color": HEAT_HIGH,
                })
                return
            case "stacked":
                chart = self.book.add_chart({"type": "column", "subtype": "stacked"})
            case "column" | "bar" | "line" | "area" | "pie":
                chart = self.book.add_chart({"type": kind})
            case _:
                raise ValueError(f"unknown chart {kind}")
        words = {"name": FONT, "size": 9, "color": MUTED}
        colors = tuple("#" + color.code for color in sheet.colors) or SERIES_COLORS
        for number, column in enumerate(range(1, sheet.width)):
            color = colors[number % len(colors)]
            series: dict[str, object] = {
                "name": [name, 0, column],
                "categories": [name, first, 0, last, 0],
                "values": [name, first, column, last, column],
            }
            match kind:
                case "line":
                    series |= {"line": {"color": color, "width": 2.25},
                               "marker": {"type": "circle", "size": 6, "fill": {"color": color}, "border": {"color": "#FFFFFF"}}}
                case "pie":
                    series |= {
                        "points": [
                            {"fill": {"color": colors[place % len(colors)]}, "border": {"color": "#FFFFFF"}}
                            for place in slice_places([values[row][column] for row in sheet.body])
                        ],
                        "data_labels": {"percentage": True, "leader_lines": True, "position": "outside_end", "font": words},
                    }
                case _:
                    series |= {"fill": {"color": color}, "gap": 60}
            chart.add_series(series)
        chart.set_title({"name": "", "overlay": False,
                         "name_font": {"name": FONT, "size": 12, "bold": True, "color": INK}})
        # set_title would read a name such as "출시!Q4 실적" as the address of a cell.
        chart.title_name = sheet.name
        if kind == "pie" or sheet.width > 2:
            chart.set_legend({"position": "bottom", "font": words})
        else:
            chart.set_legend({"none": True})
        if kind != "pie":
            # A reader that does not look the cells up again would show a date as a number.
            name_shape, amount_shape = axis_shapes(sheet, values)
            amounts = {"num_font": words, "num_format": amount_shape,
                       "line": {"none": True}, "major_gridlines": {"visible": True, "line": {"color": LINE}}}
            # Without text_axis Excel spreads dates out by the days between them.
            names = {"num_font": words, "num_format": name_shape, "text_axis": True,
                     "line": {"color": HEAD_LINE}, "major_gridlines": {"visible": False}}
            if kind == "bar":
                # Its names stand on the Y axis: the first row on top, as in the
                # table, and the amounts still under the last one.
                chart.set_y_axis({**names, "reverse": True, "crossing": "max"})
                chart.set_x_axis(amounts)
            else:
                chart.set_x_axis(names)
                chart.set_y_axis(amounts)
        chart.show_blanks_as("gap")
        chart.set_chartarea({"border": {"color": LINE}})
        chart.set_size(CHART_SIZE)
        page.insert_chart(0, sheet.width + 1, chart)


def draft_sheets(tables: object) -> list[Sheet]:
    """The tables of a shared draft, whose editor gives each one header row."""
    match tables:
        case list():
            pass
        case _:
            raise ValueError("tables.json does not hold a list")
    sheets = []
    for table in tables:
        match table:
            case {"name": str(name), "rows": list(rows)}:
                sheets.append(Sheet(name, [[str(cell) for cell in row] for row in rows], head=1))
            case _:
                raise ValueError("a table of tables.json has no name or rows")
    return sheets


def says_more(sheets: list[Sheet], lines: Sequence[Line]) -> bool:
    """Whether the page says anything that the names of its sheets do not."""
    names = {sheet.name for sheet in sheets}
    return any(isinstance(line, Words) or isinstance(line, Heading) and line.text not in names for line in lines)


def write(sheets: list[Sheet], path: str, lines: Sequence[Line] = (), accent: page_color.Color | None = None) -> None:
    import xlsxwriter

    used: set[str] = set()
    tables = fill(sheets, [sheet_name(sheet.name, index, used) for index, sheet in enumerate(sheets, start=1)])
    with xlsxwriter.Workbook(path, {"in_memory": True}) as book:
        writer = Writer(book, accent)
        if says_more(sheets, lines):
            writer.text(lines, tables, sheet_name(TEXT_SHEET, 0, used))
        for table in tables:
            writer.sheet(table)
