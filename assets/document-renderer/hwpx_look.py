"""Give a Hangul file the headings, tables and footer that a Word file has.

The editor writes plain paragraphs and tables of one size, with no name of a
style to dress. What each of them is comes from the page, by its place in the
document. As hwpx_inline, this changes only a file that the editor has just made.
"""

from collections.abc import Callable, Collection, Mapping, Sequence
from dataclasses import dataclass
from itertools import count
from typing import Literal
from xml.dom import minidom as xml
import zipfile

from hwpx_inline import HEADER, SECTION, child, children, clone, only, replace_parts
from page_color import Color
from word_reference import ACCENT, HEAD_LINE, HEAD_SHARE, INK, LINE, LONGEST_FOOTER_TITLE, MUTED

Side = Literal["LEFT", "CENTER", "RIGHT"]

FONT = "함초롬돋움"  # which comes with every Hangul, on Windows and on a Mac
UNIT = 100  # in a point
# Older editors read another part of each shape, with every length twice as long.
OLD_UNIT = 2 * UNIT
BODY_SIZE, TABLE_SIZE, NOTE_SIZE = 10.5, 9.5, 9.0
LINE_HEIGHT, TABLE_LINE_HEIGHT = 160, 140  # of the letters, in percent
CELL_MARGIN = 2.2
LIST_INDENT = 10  # in front of the mark of each item
HALF_LETTER = 0.5  # of the size of the letters, for each letter of a list mark


@dataclass(frozen=True, slots=True)
class Heading:
    level: int


@dataclass(frozen=True, slots=True)
class Body:
    mark: int = 0  # how many letters stand in front of the words of a list item


@dataclass(frozen=True, slots=True)
class Caption:
    above: bool  # of a table, and not under a picture


@dataclass(frozen=True, slots=True)
class Shown:
    """A picture, with the words of a draft that stand in its paragraph."""

    captioned: bool = False  # by the next paragraph


@dataclass(frozen=True, slots=True)
class Table:
    head: int
    foot: int
    sides: tuple[Side, ...]
    shares: tuple[float, ...]  # of the width of the text, or nothing where the page gives no widths
    merged: tuple[tuple[int, int, int, int], ...]  # row, column, rows down and columns across


Look = Heading | Body | Caption | Shown | Table


@dataclass(frozen=True, slots=True)
class Letters:
    size: float
    color: str = INK
    bold: bool = False


@dataclass(frozen=True, slots=True)
class Paragraph:
    """Lengths are points."""

    before: float = 0
    after: float = 0
    side: Side = "LEFT"
    keep: bool = False  # on the page of the next one
    hang: float = 0  # how much further in the lines after the first begin
    line: int = LINE_HEIGHT


def made(document: xml.Document, name: str, **attributes: str) -> xml.Element:
    element = document.createElement(name)
    for key, value in attributes.items():
        element.setAttribute(key, value)
    return element


class Shapes:
    """One table of the style dictionary, with new entries made from those it has."""

    def __init__(self, header: xml.Document, table: str, entry: str) -> None:
        self.table = only(list(header.getElementsByTagName(table)), table)
        entries = children(self.table, entry)
        self.held = {element.getAttribute("id"): element for element in entries}
        self.ids = count(1 + max((int(key) for key in self.held), default=0))
        self.known: dict[tuple[str, object], str] = {}

    def add(self, element: xml.Element) -> str:
        number = str(next(self.ids))
        element.setAttribute("id", number)
        self.table.appendChild(element)
        self.held[number] = element
        self.table.setAttribute("itemCnt", str(len(self.held)))
        return number

    def derived(self, base: str, look: object, dress: Callable[[xml.Element], None]) -> str:
        if (base, look) not in self.known:
            element = clone(self.held[base], deep=True)
            dress(element)
            self.known[base, look] = self.add(element)
        return self.known[base, look]


class Dresser:
    def __init__(self, header: xml.Document, section: xml.Document, accent: Color) -> None:
        self.header, self.section, self.accent = header, section, accent
        self.words = accent.code if accent.readable_on_paper() else INK
        self.letters = Shapes(header, "hh:charProperties", "hh:charPr")
        self.paragraphs = Shapes(header, "hh:paraProperties", "hh:paraPr")
        self.borders = Shapes(header, "hh:borderFills", "hh:borderFill")
        for font in header.getElementsByTagName("hh:font"):
            font.setAttribute("face", FONT)
        thin, strong = ("SOLID", "0.12 mm", LINE), ("SOLID", "0.25 mm", HEAD_LINE)
        self.cell = self.border(thin, thin, thin, thin)
        self.head = self.border(strong, thin, strong, thin, accent.tint(HEAD_SHARE))
        self.foot = self.border(strong, thin, strong, thin)

    def border(self, *sides: tuple[str, str, str] | str) -> str:
        """Top, right, bottom and left, then the color that fills it."""
        *lines, fill = sides if isinstance(sides[-1], str) else (*sides, "")
        element = made(self.header, "hh:borderFill", threeD="0", shadow="0", centerLine="NONE", breakCellSeparateLine="0")
        for name in ("hh:slash", "hh:backSlash"):
            element.appendChild(made(self.header, name, type="NONE", Crooked="0", isCounter="0"))
        top, right, bottom, left = lines
        for name, (kind, width, color) in (("left", left), ("right", right), ("top", top), ("bottom", bottom)):
            element.appendChild(made(self.header, f"hh:{name}Border", type=kind, width=width, color=f"#{color}"))
        if fill:
            brush = made(self.header, "hc:fillBrush")
            brush.appendChild(made(self.header, "hc:winBrush", faceColor=f"#{fill}", hatchColor="#000000", alpha="0"))
            element.appendChild(brush)
        return self.borders.add(element)

    def letters_of(self, base: str, look: Letters) -> str:
        def dress(shape: xml.Element) -> None:
            shape.setAttribute("height", str(round(look.size * UNIT)))
            shape.setAttribute("textColor", f"#{look.color}")
            bold = children(shape, "hh:bold")
            if look.bold and not bold:
                shape.insertBefore(self.header.createElement("hh:bold"), child(shape, "hh:underline"))
            for element in () if look.bold else bold:
                shape.removeChild(element)

        return self.letters.derived(base, look, dress)

    def paragraph_of(self, base: str, look: Paragraph) -> str:
        def dress(shape: xml.Element) -> None:
            child(shape, "hh:align").setAttribute("horizontal", look.side)
            child(shape, "hh:breakSetting").setAttribute("keepWithNext", str(int(look.keep)))
            for margin in shape.getElementsByTagName("hh:margin"):
                unit = OLD_UNIT if margin.parentNode.nodeName == "hp:default" else UNIT
                for name, points in (
                    ("intent", -look.hang), ("left", LIST_INDENT if look.hang else 0), ("prev", look.before), ("next", look.after),
                ):
                    child(margin, f"hc:{name}").setAttribute("value", str(round(points * unit)))
            for spacing in shape.getElementsByTagName("hh:lineSpacing"):
                spacing.setAttribute("value", str(look.line))

        return self.paragraphs.derived(base, look, dress)

    def dress(self, paragraph: xml.Element, shape: Paragraph, letters: Letters) -> None:
        paragraph.setAttribute("paraPrIDRef", self.paragraph_of(paragraph.getAttribute("paraPrIDRef"), shape))
        for run in children(paragraph, "hp:run"):
            run.setAttribute("charPrIDRef", self.letters_of(run.getAttribute("charPrIDRef"), letters))

    def heading(self, paragraph: xml.Element, level: int) -> None:
        match level:
            case 1:
                shape, letters = Paragraph(0, 8, keep=True, line=130), Letters(20, self.words, True)
            case 2:
                shape, letters = Paragraph(16, 5, keep=True, line=140), Letters(14, self.words, True)
            case 3:
                shape, letters = Paragraph(12, 4, keep=True, line=140), Letters(12, INK, True)
            case 4:
                shape, letters = Paragraph(10, 3, keep=True, line=140), Letters(11, INK, True)
            case _:
                shape, letters = Paragraph(8, 3, keep=True, line=140), Letters(10.5, MUTED, True)
        self.dress(paragraph, shape, letters)

    def table(self, holder: xml.Element, look: Table, text_width: int) -> None:
        self.dress(holder, Paragraph(line=100), Letters(BODY_SIZE))
        table = only(list(holder.getElementsByTagName("hp:tbl")), "table")
        rows = children(table, "hp:tr")
        columns = len(children(rows[0], "hp:tc"))
        shares = look.shares or (1 / columns,) * columns
        whole = min(text_width, sum(round(text_width * share) for share in shares))
        widths = [int(whole * share / sum(shares)) for share in shares]
        height = round((TABLE_SIZE * TABLE_LINE_HEIGHT / 100 + 2 * CELL_MARGIN) * UNIT)
        size = child(table, "hp:sz")
        size.setAttribute("width", str(sum(widths)))
        size.setAttribute("height", str(height * len(rows)))
        spans = {(row, column): (down, across) for row, column, down, across in look.merged}
        covered = {
            (row + below, column + beside)
            for (row, column), (down, across) in spans.items() for below in range(down) for beside in range(across)
        } - set(spans)
        edge = str(round(CELL_MARGIN * UNIT))
        for margin in (child(table, "hp:inMargin"), *table.getElementsByTagName("hp:cellMargin")):
            margin.setAttribute("top", edge)
            margin.setAttribute("bottom", edge)
        for row, line in enumerate(rows):
            head, foot = row < look.head, row >= len(rows) - look.foot
            for column, cell in enumerate(children(line, "hp:tc")):
                if (row, column) in covered:
                    line.removeChild(cell)
                    continue
                down, across = spans.get((row, column), (1, 1))
                span, room = child(cell, "hp:cellSpan"), child(cell, "hp:cellSz")
                span.setAttribute("rowSpan", str(down))
                span.setAttribute("colSpan", str(across))
                room.setAttribute("width", str(sum(widths[column:column + across])))
                room.setAttribute("height", str(height * down))
                # A head goes on with the table on the next page.
                cell.setAttribute("header", str(int(head)))
                cell.setAttribute("borderFillIDRef", self.head if head else self.foot if foot else self.cell)
                side = look.sides[column] if across == 1 else "CENTER"
                for paragraph in child(cell, "hp:subList").getElementsByTagName("hp:p"):
                    self.dress(paragraph, Paragraph(side=side, line=TABLE_LINE_HEIGHT), Letters(TABLE_SIZE, INK, head or foot))

    def footer(self, name: str) -> None:
        """The name of the document and the number of the page, as the editor writes them."""
        first = children(self.section.documentElement, "hp:p")[0]
        run = children(first, "hp:run")[0]
        named = name if len(name) <= LONGEST_FOOTER_TITLE else name[: LONGEST_FOOTER_TITLE - 1].rstrip() + "…"
        paragraph = made(self.section, "hp:p", id="0", paraPrIDRef="0", styleIDRef="0", pageBreak="0", columnBreak="0", merged="0")
        letters = made(self.section, "hp:run", charPrIDRef="0")
        if named:
            text = self.section.createElement("hp:t")
            text.appendChild(self.section.createTextNode(f"{named} · "))
            letters.appendChild(text)
        number = made(self.section, "hp:autoNum", num="1", numType="PAGE")
        number.appendChild(made(self.section, "hp:autoNumFormat", type="DIGIT", userChar="", prefixChar="", suffixChar="", supscript="0"))
        for holder, held in ((control := self.section.createElement("hp:ctrl"), number), (letters, control), (paragraph, letters)):
            holder.appendChild(held)
        self.dress(paragraph, Paragraph(before=12, side="CENTER"), Letters(NOTE_SIZE, MUTED))
        place = made(
            self.section, "hp:subList", id="", textDirection="HORIZONTAL", lineWrap="BREAK", vertAlign="TOP", linkListIDRef="0",
            linkListNextIDRef="0", textWidth="0", textHeight="0", hasTextRef="0", hasNumRef="0",
        )
        foot = made(self.section, "hp:footer", id="0", applyPageType="BOTH")
        outside = self.section.createElement("hp:ctrl")
        for holder, held in ((place, paragraph), (foot, place), (outside, foot), (run, outside)):
            holder.appendChild(held)


def of_draft(blocks: Sequence[object], pictured: Collection[int], marks: Mapping[int, int]) -> tuple[Look, ...]:
    """What each block of hwpx.json is. [marks] tells how long the mark of each list item is."""
    looks: list[Look] = []
    for index, block in enumerate(blocks):
        match block:
            case {"type": "heading", "level": int(level)}:
                looks.append(Heading(level))
            case {"type": "table", "rows": [list(head), *_]}:
                looks.append(Table(1, 0, ("LEFT",) * len(head), (), ()))
            case {"type": "paragraph"}:
                looks.append(Shown() if index in pictured else Body(marks.get(index, 0)))
            case _:
                raise ValueError("invalid HWPX draft block")
    return tuple(looks)


def dress(
    source: str, destination: str, looks: Sequence[tuple[int, Look]], text_width: int, *, titled: bool, name: str, accent: Color | None
) -> None:
    """[looks] has the paragraph of each block. [titled] says that the title of the page stands in front of them."""
    with zipfile.ZipFile(source) as archive, xml.parseString(archive.read(HEADER)) as header, \
            xml.parseString(archive.read(SECTION)) as section:
        dresser = Dresser(header, section, ACCENT if accent is None else accent)
        paragraphs = children(section.documentElement, "hp:p")
        if titled:
            dresser.heading(paragraphs[0], 1)
        for place, look in looks:
            paragraph = paragraphs[place]
            match look:
                case Heading(level):
                    dresser.heading(paragraph, level)
                case Body(mark):
                    shape = Paragraph(after=2 if mark else 5, hang=mark * HALF_LETTER * BODY_SIZE)
                    dresser.dress(paragraph, shape, Letters(BODY_SIZE))
                case Caption(above):
                    shape = Paragraph(6, 3, keep=True) if above else Paragraph(2, 8)
                    dresser.dress(paragraph, shape, Letters(NOTE_SIZE, MUTED, above))
                case Shown(captioned):
                    dresser.dress(paragraph, Paragraph(4, 2 if captioned else 8, keep=captioned, line=100), Letters(NOTE_SIZE, MUTED))
                case Table():
                    dresser.table(paragraph, look, text_width)
        dresser.footer(name)
        changed = {HEADER: header.toxml(encoding="utf-8"), SECTION: section.toxml(encoding="utf-8")}
    replace_parts(source, destination, changed)
