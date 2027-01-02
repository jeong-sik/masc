"""Turn pandoc's reading of a page into HWPX blocks and spreadsheet rows.

pandoc has already parsed the HTML; this walks its document tree (JSON AST).
An element this does not know is an error, never a silent gap in the document.
"""

from collections import Counter
from collections.abc import Callable, Iterator
from dataclasses import dataclass, replace
from itertools import takewhile
import re

import hwpx_look
import page_color
import workbook

UNPRINTABLE = re.compile(r"[\x00-\x08\x0b-\x1f\ud800-\udfff\ufffe\uffff]")
NESTED_LIST_INDENT = "  "
CHART_TABLES = "차트의 숫자"  # the heading over them at the end of a document


@dataclass(frozen=True, slots=True, eq=False)
class Formula:
    """What one element says of the number in it. Two elements that say the same are still two."""

    source: str


@dataclass(frozen=True, slots=True)
class Face:
    bold: bool = False
    italic: bool = False
    link: int | None = None
    formula: Formula | None = None


@dataclass(frozen=True, slots=True)
class Text:
    text: str
    face: Face


@dataclass(frozen=True, slots=True)
class Picture:
    path: str
    width: int | None  # CSS pixels, as the page showed it


Piece = Text | Picture


def quotation_marks(kind: str) -> tuple[str, str]:
    return ("‘", "’") if kind == "SingleQuote" else ("“", "”")


class Reader:
    """Read inline content, keeping the addresses that HWPX can follow."""

    def __init__(self, can_follow: Callable[[str], bool]) -> None:
        self.can_follow = can_follow
        self.links: list[str] = []

    def inlines(self, items: list[dict[str, object]], face: Face = Face()) -> Iterator[Piece]:
        for item in items:
            match item:
                case {"t": "Str", "c": str(text)}:
                    if clean := UNPRINTABLE.sub("", text):
                        yield Text(clean, face)
                case {"t": "Space" | "SoftBreak"}:
                    yield Text(" ", face)
                case {"t": "LineBreak"}:
                    yield Text("\n", face)
                case {"t": "Strong", "c": list(inner)}:
                    yield from self.inlines(inner, replace(face, bold=True))
                case {"t": "Emph", "c": list(inner)}:
                    yield from self.inlines(inner, replace(face, italic=True))
                case {"t": "Underline" | "Strikeout" | "Superscript" | "Subscript" | "SmallCaps", "c": list(inner)}:
                    yield from self.inlines(inner, face)
                case {"t": "Quoted", "c": [{"t": str(kind)}, list(inner)]}:
                    opening, closing = quotation_marks(kind)
                    yield Text(opening, face)
                    yield from self.inlines(inner, face)
                    yield Text(closing, face)
                case {"t": "Span", "c": [[_, _, list(attributes)], list(inner)]}:
                    source = dict(attributes).get("masc-formula")
                    yield from self.inlines(inner, face if source is None else replace(face, formula=Formula(source)))
                case {"t": "Cite", "c": [_, list(inner)]}:
                    yield from self.inlines(inner, face)
                case {"t": "Code" | "Math", "c": [_, str(text)]}:
                    if clean := UNPRINTABLE.sub("", text):
                        yield Text(clean, face)
                case {"t": "Link", "c": [_, list(inner), [str(url), _]]}:
                    if face.link is None and self.can_follow(url):
                        self.links.append(url)
                        yield from self.inlines(inner, replace(face, link=len(self.links) - 1))
                    else:
                        yield from self.inlines(inner, face)
                case {"t": "Image", "c": [[_, _, list(attributes)], _, [str(path), _]]}:
                    width = dict(attributes).get("width", "")
                    yield Picture(path, int(width) if width.isdecimal() and int(width) > 0 else None)
                case {"t": "Note", "c": list(blocks)}:
                    yield Text(" (", face)
                    yield from self.blocks(blocks, face)
                    yield Text(")", face)
                case _:
                    raise ValueError(f"unknown inline element {item.get('t')}")

    def blocks(self, blocks: list[dict[str, object]], face: Face = Face()) -> Iterator[Piece]:
        """Everything in [blocks] as one run of lines, for a place that holds only text."""
        for index, block in enumerate(blocks):
            if index:
                yield Text("\n", face)
            match block:
                case {"t": "Plain" | "Para", "c": list(inner)}:
                    yield from self.inlines(inner, face)
                case {"t": "Header", "c": [_, _, list(inner)]}:
                    yield from self.inlines(inner, replace(face, bold=True))
                case {"t": "LineBlock", "c": list(lines)}:
                    for number, line in enumerate(lines):
                        if number:
                            yield Text("\n", face)
                        yield from self.inlines(line, face)
                case {"t": "CodeBlock", "c": [_, str(text)]}:
                    if clean := UNPRINTABLE.sub("", text.rstrip("\n")):
                        yield Text(clean, face)
                case {"t": "BlockQuote", "c": list(inner)} | {"t": "Div", "c": [_, list(inner)]}:
                    yield from self.blocks(inner, face)
                case {"t": "BulletList" | "OrderedList" | "DefinitionList"}:
                    for number, (marker, inner) in enumerate(list_items(block)):
                        if number:
                            yield Text("\n", face)
                        yield Text(marker, face)
                        yield from self.blocks(inner, face)
                case {"t": "Figure", "c": [_, [_, list(caption)], list(inner)]}:
                    yield from self.blocks([*inner, *caption], face)
                case {"t": "Table", "c": [_, [_, list(caption)], *_]}:
                    if caption:
                        yield from self.blocks(caption, face)
                        yield Text("\n", face)
                    for number, row in enumerate(table_rows(block)):
                        if number:
                            yield Text("\n", face)
                        for column, cell in enumerate(row):
                            if column:
                                yield Text("\t", face)
                            yield from self.blocks(cell, face)
                case {"t": "HorizontalRule"}:
                    pass
                case _:
                    raise ValueError(f"unknown block element {block.get('t')}")


def list_items(block: dict[str, object]) -> Iterator[tuple[str, list[dict[str, object]]]]:
    match block:
        case {"t": "BulletList", "c": list(items)}:
            for item in items:
                yield "- ", item
        case {"t": "OrderedList", "c": [[int(start), *_], list(items)]}:
            for number, item in enumerate(items, start=start):
                yield f"{number}. ", item
        case {"t": "DefinitionList", "c": list(items)}:
            for term, definitions in items:
                yield "", [{"t": "Plain", "c": [{"t": "Strong", "c": term}]}]
                for definition in definitions:
                    yield NESTED_LIST_INDENT, definition
        case _:
            raise ValueError("expected a list")


@dataclass(frozen=True, slots=True)
class Grid:
    """The cells of a table as a full grid. A merged cell fills its first place."""

    rows: list[list[list[dict[str, object]]]]
    head: int
    foot: int
    labels: int
    merged: tuple[workbook.Merge, ...]
    formulas: tuple[tuple[int, int, str], ...]


def table_grid(table: dict[str, object]) -> Grid:
    match table:
        case {"t": "Table", "c": [_, _, _, [_, list(head)], list(bodies), [_, list(foot)]]}:
            sections = [head]
            for _, _, body_head, body in bodies:
                sections.append([*body_head, *body])
            sections.append(foot)
        case _:
            raise ValueError("expected a table")
    grid: list[dict[int, list[dict[str, object]]]] = []
    merged: list[workbook.Merge] = []
    formulas: list[tuple[int, int, str]] = []
    for section in sections:
        first = len(grid)
        grid += [{} for _ in section]
        for offset, (_, cells) in enumerate(section):
            column = 0
            for (_, _, attributes), _, row_span, column_span, content in cells:
                while column in grid[first + offset]:
                    column += 1
                last = min(offset + row_span, len(section))
                places = [(row, place) for row in range(offset, last) for place in range(column, column + column_span)]
                # Two spans that cross each other cannot both be one cell.
                if len(places) > 1 and not any(place in grid[first + row] for row, place in places):
                    merged.append((first + offset, column, last - offset, column_span))
                for row, place in places:
                    grid[first + row][place] = []
                grid[first + offset][column] = content
                formulas += [(first + offset, column, said) for name, said in attributes if name == "masc-formula"]
                column += column_span
    width = max((max(row) + 1 for row in grid if row), default=0)
    return Grid(
        rows=[[row.get(column, []) for column in range(width)] for row in grid] if width else [],
        head=len(head),
        foot=len(foot),
        labels=min((columns for _, columns, _, _ in bodies), default=0),
        merged=tuple(merged),
        formulas=tuple(formulas),
    )


def table_rows(table: dict[str, object]) -> list[list[list[dict[str, object]]]]:
    return table_grid(table).rows


def table_columns(table: dict[str, object], width: int) -> tuple[tuple[hwpx_look.Side, ...], tuple[float, ...]]:
    """The side that the words of each column keep to, and its share of the page, or no shares where the page gives none."""
    sides: list[hwpx_look.Side] = []
    shares: list[float] = []
    for align, share in table["c"][2]:
        match align:
            case {"t": "AlignRight"}:
                sides.append("RIGHT")
            case {"t": "AlignCenter"}:
                sides.append("CENTER")
            case _:
                sides.append("LEFT")
        match share:
            case {"t": "ColWidth", "c": float() | int() as part} if part > 0:
                shares.append(part)
    return tuple(sides), tuple(shares) if len(shares) == width else ()


def plain(pieces: Iterator[Piece]) -> str:
    return "".join(piece.text for piece in pieces if isinstance(piece, Text)).strip()


class Hwpx:
    """Collect the scaffold blocks and pictures that worker.py lays out."""

    def __init__(self, can_follow: Callable[[str], bool]) -> None:
        self.can_follow = can_follow
        self.scaffold: list[dict[str, object]] = []
        self.looks: list[hwpx_look.Look] = []  # of each block of the scaffold
        self.pictures: list[dict[str, object]] = []

    def encode(self, pieces: list[Text], links: list[str]) -> object:
        """Plain text when nothing is formatted, else the runs hwpx_inline reads."""
        runs: list[Text] = []
        for piece in pieces:
            if runs and runs[-1].face == piece.face:
                runs[-1] = Text(runs[-1].text + piece.text, piece.face)
            else:
                runs.append(piece)
        if all(run.face == Face() for run in runs):
            return "".join(run.text for run in runs)
        return {
            "runs": [
                {"text": r.text, "bold": r.face.bold, "italic": r.face.italic, "link": r.face.link}
                for r in runs
            ],
            "links": links,
        }

    def picture(self, picture: Picture) -> None:
        self.pictures.append({
            "block_index": len(self.scaffold), "path": picture.path, "width": picture.width,
        })
        self.scaffold.append({"type": "paragraph", "text": ""})
        self.looks.append(hwpx_look.Shown())

    def text(
        self, shape: dict[str, object], look: hwpx_look.Look, reader: Reader, pieces: Iterator[Piece], prefix: str = ""
    ) -> None:
        """One block of text. A picture inside it follows in its own paragraph."""
        words: list[Text] = []
        pictures: list[Picture] = []
        for piece in pieces:
            if isinstance(piece, Picture):
                pictures.append(piece)
            else:
                words.append(piece)
        while words and not words[0].text.strip():
            words.pop(0)
        while words and not words[-1].text.strip():
            words.pop()
        if words:
            lead = [Text(prefix, Face())] if prefix else []
            self.scaffold.append({**shape, "text": self.encode([*lead, *words], reader.links)})
            self.looks.append(look)
        for picture in pictures:
            self.picture(picture)

    def add(
        self, blocks: list[dict[str, object]], indent: str = "", marker: str = "", caption_of: hwpx_look.Caption | None = None
    ) -> None:
        for block in blocks:
            reader = Reader(self.can_follow)
            paragraph: dict[str, object] = {"type": "paragraph"}
            match block:
                case {"t": "Plain" | "Para" | "LineBlock" | "CodeBlock"}:
                    look = caption_of or hwpx_look.Body(len(indent + marker))
                    self.text(paragraph, look, reader, reader.blocks([block]), indent + marker)
                case {"t": "Header", "c": [int(level), _, list(inner)]}:
                    one_line = (
                        Text(piece.text.replace("\n", " "), replace(piece.face, bold=False))
                        if isinstance(piece, Text) else piece
                        for piece in reader.inlines(inner)
                    )
                    self.text({"type": "heading", "level": level}, hwpx_look.Heading(level), reader, one_line, marker)
                case {"t": "BlockQuote", "c": list(inner)}:
                    self.add(inner, indent + marker + "> ")
                case {"t": "Div", "c": [_, list(inner)]}:
                    self.add(inner, indent, marker)
                case {"t": "BulletList" | "OrderedList" | "DefinitionList"}:
                    if marker:
                        indent += NESTED_LIST_INDENT
                    for item_marker, inner in list_items(block):
                        self.add_item(inner, indent, item_marker)
                case {"t": "Figure", "c": [_, [_, list(caption)], list(inner)]}:
                    self.add(inner, indent)
                    if caption and self.looks and isinstance(self.looks[-1], hwpx_look.Shown):
                        self.looks[-1] = hwpx_look.Shown(captioned=True)
                    self.add(caption, indent, caption_of=hwpx_look.Caption(above=False))
                case {"t": "Table", "c": [_, [_, list(caption)], *_]}:
                    self.add(caption, indent, caption_of=hwpx_look.Caption(above=True))
                    self.table(block)
                case {"t": "HorizontalRule"}:
                    self.scaffold.append({**paragraph, "text": "---"})
                    self.looks.append(hwpx_look.Body())
                case _:
                    raise ValueError(f"unknown block element {block.get('t')}")
            # Only the first block of a list item carries its marker.
            if marker:
                indent, marker = indent + NESTED_LIST_INDENT, ""

    def add_item(self, blocks: list[dict[str, object]], indent: str, marker: str) -> None:
        match blocks:
            case [{"t": "Plain" | "Para"}, *_]:
                self.add(blocks, indent, marker)
            case _:
                self.add(blocks, indent + marker)

    def table(self, block: dict[str, object]) -> None:
        pictures: list[Picture] = []
        rows: list[list[object]] = []
        grid = table_grid(block)
        for row in grid.rows:
            cells: list[object] = []
            for content in row:
                reader = Reader(self.can_follow)
                pieces = list(reader.blocks(content))
                pictures += [piece for piece in pieces if isinstance(piece, Picture)]
                words = [piece for piece in pieces if isinstance(piece, Text)]
                cells.append(self.encode(words, reader.links))
            rows.append(cells)
        if rows:
            self.scaffold.append({"type": "table", "rows": rows})
            sides, shares = table_columns(block, len(rows[0]))
            self.looks.append(hwpx_look.Table(grid.head, grid.foot, sides, shares, grid.merged))
        for picture in pictures:
            self.picture(picture)


def page_title(meta: dict[str, object]) -> str:
    match meta.get("title"):
        case {"t": "MetaInlines", "c": list(inner)}:
            return " ".join(plain(Reader(lambda _: False).inlines(inner)).split())
        case _:
            return ""


def hwpx_spec(document: dict[str, object], can_follow: Callable[[str], bool]) -> dict[str, object] | None:
    """What handle_export reads from hwpx.json for a shared draft, or None for a page that says nothing."""
    match document:
        case {"meta": dict(meta), "blocks": list(blocks)}:
            pass
        case _:
            raise ValueError("expected a pandoc document")
    layout = Hwpx(can_follow)
    layout.add(blocks)
    if not layout.scaffold:
        return None
    return {
        "scaffold": {"version": "1", "title": page_title(meta), "blocks": layout.scaffold},
        "pictures": layout.pictures,
        "looks": tuple(layout.looks),
    }


def one_line(blocks: list[dict[str, object]]) -> str:
    return " ".join(plain(Reader(lambda _: False).blocks(blocks)).split())


def with_links(blocks: list[dict[str, object]], lead: str) -> tuple[str, tuple[workbook.Link, ...]]:
    """The words of [blocks] behind [lead], and which of them the page takes from a table."""
    text = ""
    found: dict[Formula, tuple[int, int]] = {}
    for piece in Reader(lambda _: False).blocks(blocks):
        if isinstance(piece, Picture):
            continue
        start, text = len(text), text + piece.text
        if piece.face.formula is not None:
            # An element goes on behind another one that stands in it.
            first, _ = found.get(piece.face.formula, (start, start))
            found[piece.face.formula] = (first, len(text))
    margin = len(text) - len(text.lstrip())
    text = lead + text.strip()
    moved = len(lead) - margin
    return text, tuple(
        workbook.Link(max(len(lead), start + moved), min(len(text), stop + moved), formula.source)
        for formula, (start, stop) in found.items()
    )


def tables(document: dict[str, object]) -> tuple[list[workbook.Sheet], list[workbook.Line]]:
    """Each table, named by its caption or else by the heading above it, and the text that stood around them."""
    found: list[workbook.Sheet] = []
    lines: list[workbook.Line] = []
    heading = ""

    def text(blocks: list[dict[str, object]]) -> str:
        return plain(Reader(lambda _: False).blocks(blocks))

    def visit(
        blocks: list[dict[str, object]], figure: str = "", chart: workbook.ChartKind | None = None, depth: int = 0, lead: str = ""
    ) -> None:
        """[lead] is the mark of a list item, which goes in front of the first line."""
        nonlocal heading
        for block in blocks:
            before = len(lines)
            match block:
                case {"t": "Header", "c": [int(level), _, _]}:
                    heading = one_line([block])
                    if heading:
                        words, links = with_links([block], lead)
                        lines.append(workbook.Heading(level, re.sub(r"\s", " ", words), links))
                case {"t": "Table", "c": [[_, _, list(attributes)], [_, list(caption)], *_]}:
                    grid = table_grid(block)
                    if grid.rows:
                        lines.append(workbook.TableHere(len(found), lead))
                        found.append(workbook.Sheet(
                            name=one_line(caption) or figure or heading or f"Sheet {len(found) + 1}",
                            rows=[[text(cell) for cell in row] for row in grid.rows],
                            # The first row of a chart names its columns, whatever tag it was written with.
                            head=grid.head if chart is None else max(grid.head, 1),
                            foot=grid.foot, labels=grid.labels, merged=grid.merged, formulas=grid.formulas, chart=chart,
                            colors=page_color.read_all(dict(attributes).get("masc-chart-colors", "")),
                        ))
                case {"t": "BlockQuote", "c": list(inner)} | {"t": "Div", "c": [_, list(inner)]}:
                    visit(inner, figure, chart, depth, lead)
                case {"t": "Figure", "c": [[_, _, list(attributes)], [_, list(caption)], list(inner)]}:
                    # The Dashboard leaves a table it cannot plot without a drawing.
                    drawn = any(pictures_and_words(inner))
                    said = one_line(caption)
                    tables_before = len(found)
                    visit(inner, said, workbook.chart_kind(dict(attributes).get("masc-chart", "")) if drawn else None, depth, lead)
                    if said and all(sheet.name != said for sheet in found[tables_before:]):
                        lines.append(workbook.Words(said, depth))
                case {"t": "BulletList" | "OrderedList"}:
                    for marker, inner in list_items(block):
                        visit(inner, figure, chart, depth + 1, lead + marker)
                        lead = ""
                case {"t": "DefinitionList", "c": list(items)}:
                    for term, definitions in items:
                        name = one_line([{"t": "Plain", "c": term}])
                        if not any(definitions):
                            lines.append(workbook.Words(lead + name, depth))
                        for definition in definitions:
                            visit(definition, figure, chart, depth, f"{lead}{name}: ")
                        lead = ""
                case {"t": "Plain" | "Para" | "LineBlock" | "CodeBlock"}:
                    words, links = with_links([block], lead)
                    if words != lead:
                        lines.append(workbook.Words(words, depth, links))
                case {"t": "HorizontalRule"}:
                    pass
                case _:
                    raise ValueError(f"unknown block element {block.get('t')}")
            if len(lines) > before:
                lead = ""

    match document:
        case {"meta": dict(meta), "blocks": list(blocks)}:
            # The page gives its title only when no heading says it.
            if title := page_title(meta):
                lines.append(workbook.Heading(1, title))
            visit(blocks)
        case _:
            raise ValueError("expected a pandoc document")
    return found, lines


def pictures_and_words(node: object) -> Iterator[bool]:
    """In reading order, true for a picture and false for a word."""
    match node:
        case {"t": "Image"}:
            yield True
        case {"t": "Str" | "Code" | "CodeBlock" | "Math"}:
            yield False
        case dict():
            for value in node.values():
                yield from pictures_and_words(value)
        case list():
            for value in node:
                yield from pictures_and_words(value)


def has_words(node: object) -> bool:
    return not all(pictures_and_words(node))


def without_media(node: object, held: list[dict[str, object]]) -> object:
    """[node] without the tables and pictures inside it. They go to [held] in their order."""
    match node:
        case dict():
            return {key: without_media(value, held) for key, value in node.items()}
        case list():
            kept: list[object] = []
            for item in node:
                match item:
                    case {"t": "Image"}:
                        held.append({"t": "Para", "c": [item]})
                    case {"t": "Table" | "Figure"}:
                        held.append(item)
                    case {"t": "Link", "c": [shape, list(inner), target]}:
                        # Pictures and words of one link all keep its address.
                        inside: list[dict[str, object]] = []
                        words = without_media(inner, inside)
                        for part in inside:
                            match part:
                                case {"t": "Para", "c": list(picture)}:
                                    held.append({"t": "Para", "c": [{"t": "Link", "c": [shape, picture, target]}]})
                                case _:
                                    held.append(part)
                        if has_words(words) or not inside:
                            kept.append({"t": "Link", "c": [shape, words, target]})
                    case _:
                        kept.append(without_media(item, held))
            return kept
        case _:
            return node


@dataclass(frozen=True, slots=True)
class ChartTable:
    heading: str  # the one over its chart
    name: list[dict[str, object]]  # what the chart and the table say of themselves
    table: dict[str, object]


def with_chart_tables_last(document: dict[str, object]) -> dict[str, object]:
    """The same document with the table behind each drawn chart after everything else, under the name of its chart.

    A chart shortens some of its numbers, and the table has them all.
    """
    held: list[ChartTable] = []
    heading = ""

    def without(node: object, caption: list[dict[str, object]]) -> object:
        nonlocal heading
        match node:
            case {"t": "Header"}:
                heading = one_line([node])
                return node
            case {"t": "Figure", "c": [shape, [short, list(said)], list(inner)]}:
                return {"t": "Figure", "c": [shape, [short, said], without(inner, said)]}
            case dict():
                return {key: without(value, caption) for key, value in node.items()}
            case list():
                kept = []
                for item in node:
                    match item:
                        case {"t": "Table", "c": [[_, _, list(attributes)], [_, list(said)], *_]} if (
                            "masc-chart-table" in dict(attributes)
                        ):
                            held.append(ChartTable(heading, [*caption, *said], item))
                        case _:
                            kept.append(without(item, caption))
                return kept
            case _:
                return node

    match document:
        case {"blocks": list(blocks)}:
            kept = without(blocks, [])
        case _:
            raise ValueError("expected a pandoc document")
    names = Counter(one_line(chart.name) for chart in held)
    last: list[dict[str, object]] = []
    for chart in held:
        name = one_line(chart.name)
        # Two charts of one name are told apart by the headings over them.
        over = [{"t": "Plain", "c": [{"t": "Str", "c": chart.heading}]}] if chart.heading and (not name or names[name] > 1) else []
        shape, [short, _], *cells = chart.table["c"]
        last.append({"t": "Table", "c": [shape, [short, [*over, *chart.name]], *cells]})
    if last:
        last.insert(0, {"t": "Header", "c": [2, ["", [], []], [{"t": "Str", "c": CHART_TABLES}]]})
    return {**document, "blocks": [*kept, *last]}


def slide_blocks(blocks: list[dict[str, object]]) -> Iterator[dict[str, object]]:
    def text(found: list[dict[str, object]]) -> str:
        return " ".join(plain(Reader(lambda _: False).blocks(found)).split())

    for block in blocks:
        held: list[dict[str, object]] = []
        match block:
            case {"t": "Div", "c": [_, list(inner)]}:
                yield from slide_blocks(inner)
            case {"t": "Figure", "c": [_, [_, list(caption)], list(inner)]}:
                yield from slide_blocks(caption)
                said = text(caption)
                for part in slide_blocks(inner):
                    match part:
                        # A slide shows the alternative text under its picture.
                        case {"t": "Para", "c": [{"t": "Image", "c": [shape, list(alt), target]}]} if (
                            text([{"t": "Plain", "c": alt}]) == said
                        ):
                            yield {"t": "Para", "c": [{"t": "Image", "c": [shape, [], target]}]}
                        case _:
                            yield part
            case {"t": "Para" | "Plain", "c": [
                {"t": "Image"} | {"t": "Link", "c": [_, [{"t": "Image"}], _]} as picture
            ]}:
                yield {"t": "Para", "c": [picture]}
            case {"t": "Para" | "Plain" as kind, "c": list(inlines)}:
                # A picture that opens a paragraph stays in front of its text.
                opening = len(list(takewhile(bool, pictures_and_words(inlines))))
                rest = without_media(inlines, held)
                yield from slide_blocks(held[:opening])
                if has_words(rest):
                    yield {"t": kind, "c": rest}
                yield from slide_blocks(held[opening:])
            case {"t": "BulletList" | "OrderedList" as kind, "c": content}:
                items = content if kind == "BulletList" else content[1]
                shown: list[object] = []
                for number, item in enumerate(items):
                    inside: list[dict[str, object]] = []
                    rest = without_media(item, inside)
                    # An item that was only a picture leaves no empty mark behind.
                    if not inside or has_words(rest):
                        shown.append(rest)
                        after_shown = number + 1
                    # What an item holds comes before the next item.
                    if shown and (inside or number == len(items) - 1):
                        if kind == "BulletList":
                            yield {"t": kind, "c": shown}
                        else:
                            start, *style = content[0]
                            yield {"t": kind, "c": [[start + after_shown - len(shown), *style], shown]}
                        shown = []
                    yield from slide_blocks(inside)
            case _:
                rest = without_media(block, held)
                # A heading starts a slide even when a picture was all it had.
                if not held or block.get("t") == "Header" or has_words(rest):
                    yield rest
                yield from slide_blocks(held)


def slides(document: dict[str, object]) -> dict[str, object]:
    """The same document with each table and picture as a block of its own.

    pandoc leaves one out of its slides, without a word, when a list, a
    quotation, a figure or a line of text holds it. Here it follows its holder.
    """
    match document:
        case {"blocks": list(blocks)}:
            return {**document, "blocks": list(slide_blocks(blocks))}
        case _:
            raise ValueError("expected a pandoc document")


def is_picture(block: object) -> bool:
    match block:
        case {"t": "Para" | "Plain", "c": [{"t": "Image"} | {"t": "Link", "c": [_, [{"t": "Image"}], _]}]}:
            return True
        case _:
            return False


def styled(style: str, blocks: list[object]) -> dict[str, object]:
    """[blocks] in the paragraph style of that name in word_reference.py."""
    return {"t": "Div", "c": [["", [], [["custom-style", style]]], blocks]}


def figures_in_a_column(node: object) -> object:
    """The same document with the parts of each figure one below the other.

    pandoc writes them side by side into a Word table, where a cell cuts off
    what is wider than itself.
    """
    match node:
        case {"t": "Figure", "c": [_, [_, list(caption)], list(inner)]}:
            parts = [figures_in_a_column(part) for part in inner]
            pictures = [place for place, part in enumerate(parts) if is_picture(part)]
            if caption and pictures:
                last = pictures[-1]
                parts[last:last + 1] = [styled("Captioned Figure", [parts[last]]), styled("Image Caption", caption)]
            elif caption:
                parts.insert(0, styled("Table Caption", caption))
            return {"t": "Div", "c": [["", [], []], parts]}
        case dict():
            return {key: figures_in_a_column(value) for key, value in node.items()}
        case list():
            return [figures_in_a_column(value) for value in node]
        case _:
            return node


def apart_from_tables(
    blocks: list[object], after_table: bool = False, plain_style: str = "After Table"
) -> tuple[list[object], bool]:
    """[blocks] with space above each text that comes right after a table.

    Also whether they end with a table: what holds a table can end with it, and
    the text that follows is then outside. Headings, code, quotations and
    captions have space above them already. pandoc sets a Plain in a list as
    Compact, whatever style is asked for it, so the text goes on as a Para.
    """
    spaced: list[object] = []
    for block in blocks:
        match block:
            case {"t": "Div", "c": [[_, _, list(attributes)] as shape, list(inner)]} if (
                "custom-style" not in dict(attributes)
            ):
                inner, after_table = apart_from_tables(inner, after_table, plain_style)
                spaced.append({"t": "Div", "c": [shape, inner]})
            case {"t": "BulletList" | "OrderedList" as kind, "c": content}:
                items = []
                for item in content if kind == "BulletList" else content[1]:
                    item, after_table = apart_from_tables(item, after_table, "Compact After Table")
                    items.append(item)
                spaced.append({"t": kind, "c": items if kind == "BulletList" else [content[0], items]})
            case {"t": "Para" | "Plain" as kind, "c": inlines} if after_table:
                spaced.append(styled(plain_style if kind == "Plain" else "After Table", [{"t": "Para", "c": inlines}]))
                after_table = False
            case _:
                spaced.append(block)
                after_table = isinstance(block, dict) and block.get("t") == "Table"
    return spaced, after_table


# The HTML tags that a Markdown draft has in it. pandoc leaves them out of Word and slides.
TAGS = ("RawInline", "RawBlock")


def without(node: object, kinds: tuple[str, ...]) -> object:
    """The same content without the elements of these kinds."""
    match node:
        case list(items):
            return [without(item, kinds) for item in items if not (isinstance(item, dict) and item.get("t") in kinds)]
        case dict(fields):
            return {name: without(value, kinds) for name, value in fields.items()}
        case _:
            return node


def document_name(document: dict[str, object], said: str = "") -> str:
    """What the page [said] it is called, the title of the document, or else its first heading."""
    match without(document, (*TAGS, "Note")):
        case {"meta": dict(meta), "blocks": list(blocks)}:
            headings = (one_line([block]) for block in blocks if isinstance(block, dict) and block.get("t") == "Header")
            return " ".join(UNPRINTABLE.sub("", said).split()) or page_title(meta) or next(filter(None, headings), "")
        case _:
            raise ValueError("expected a pandoc document")


def word_document(document: dict[str, object]) -> dict[str, object]:
    """The same document in the shapes that pandoc writes well into Word."""
    match figures_in_a_column(document):
        case {"blocks": list(blocks)} as prepared:
            return {**prepared, "blocks": apart_from_tables(blocks)[0]}
        case _:
            raise ValueError("expected a pandoc document")


def with_embedded_pictures(node: object, pictures: dict[str, str]) -> object:
    """The same document with the data URI of each picture in place of its path."""
    match node:
        case {"t": "Image", "c": [_, alt, [str(path), title]]} if path in pictures:
            # Without a size: gfm would write the picture as an HTML tag.
            return {"t": "Image", "c": [["", [], []], alt, [pictures[path], title]]}
        case dict():
            return {key: with_embedded_pictures(value, pictures) for key, value in node.items()}
        case list():
            return [with_embedded_pictures(value, pictures) for value in node]
        case _:
            return node
