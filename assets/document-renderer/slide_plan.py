"""Share the content of a document out over slides.

pandoc starts a slide at a heading and at whatever stands behind a picture or a
table, and lets a slide run over its edge. Here each slide is planned with the
places that slide_reference.py has for it, so pandoc finds nothing to split.
"""

from collections.abc import Callable, Iterator, Sequence
from dataclasses import dataclass, replace
from itertools import groupby, takewhile
import math
import unicodedata

import page_blocks
from slide_reference import ABOVE, BESIDE, BODY, BOX_SIDE, BOX_TOP, CODE_FONT, COVER_WORDS, INDENT, SHOWN, TABLE_LETTERS, UNDER, Box

Block = dict[str, object]

LINE_HEIGHT = 1.35  # of the font, for letters of size 1
NARROW = 0.56  # the width of a letter that is not as wide as it is high
# A line breaks at a word, so it is not filled to its end.
FILLED = 0.94
LEAST_SHARE = 0.06  # of a table, for its narrowest column
BREAKS = ("Space", "SoftBreak", "LineBreak")


def width(text: str) -> float:
    """How wide the text is, in the size of its letters."""
    return sum(1.0 if unicodedata.east_asian_width(letter) in "WF" else NARROW for letter in text)


def lines(text: str, room: float) -> int:
    """How many lines the text takes where [room] letters go in one."""
    return sum(max(1, math.ceil(width(line) / (room * FILLED))) for line in text.split("\n"))


def words_of(blocks: list[Block]) -> str:
    return page_blocks.plain(page_blocks.Reader(lambda _: False).blocks(blocks))


@dataclass(frozen=True, slots=True)
class Atom:
    """Words that stay on one slide. The items of a list come back together in one."""

    block: Block
    text: str
    level: int = 0
    item_of: int | None = None  # which list it is from

    def height(self, box: Box) -> float:
        room = (box.width - 2 * BOX_SIDE - INDENT * self.level) / box.letters
        paragraphs = 1 if self.block.get("t") in ("Para", "Plain", "CodeBlock") else self.text.count("\n") + 1
        return lines(self.text, room) * box.letters * LINE_HEIGHT + box.gap * paragraphs


def height(atoms: Sequence[Atom], box: Box) -> float:
    return sum(atom.height(box) for atom in atoms)


def fits(atoms: Sequence[Atom], box: Box) -> bool:
    return height(atoms, box) <= box.height - 2 * BOX_TOP


def with_its_lines(item: list[Block]) -> list[Block]:
    """The paragraphs that open an item as the lines of one, since pandoc gives the mark and its indent to the first alone."""
    opening = list(takewhile(lambda block: block.get("t") in ("Plain", "Para"), item))
    if len(opening) < 2:
        return item
    said = [part for block in opening for part in ({"t": "LineBreak"}, *block["c"])]
    return [{"t": "Plain", "c": said[1:]}, *item[len(opening):]]


def at_spaces(said: list[Block]) -> list[list[Block]]:
    """The words with the space in front of each, where a line can end."""
    found: list[list[Block]] = [[]]
    for part in said:
        if part.get("t") in BREAKS:
            found.append([part])
        else:
            found[-1].append(part)
    return found


def paragraph(kind: str, taken: list[list[Block]]) -> Block:
    """The words as one paragraph, without the space in front of the first."""
    first, *others = taken
    return {"t": kind, "c": [*(part for part in first if part.get("t") not in BREAKS), *(part for word in others for part in word)]}


def filled[Unit](units: Sequence[Unit], level: int, made: Callable[[list[Unit]], Block]) -> Iterator[Atom]:
    """What is made of the units, as many at a time as a slide holds."""
    taken: list[Unit] = []
    for unit in units:
        block = made([*taken, unit])
        if taken and not fits([Atom(block, words_of([block]), level)], BODY):
            full = made(taken)
            yield Atom(full, words_of([full]), level)
            taken = []
        taken.append(unit)
    last = made(taken)
    yield Atom(last, words_of([last]), level)


def parts(atom: Atom, number: int) -> Iterator[Atom]:
    """The atom, or the parts of one that is too much for a slide."""
    if fits([atom], BODY):
        yield atom
        return
    match atom.block:
        case {"t": "Para" | "Plain" as kind, "c": list(said)}:
            yield from filled(at_spaces(said), atom.level, lambda taken: paragraph(kind, taken))
        case {"t": "CodeBlock", "c": [shape, str(code)]}:
            yield from filled(code.split("\n"), atom.level, lambda taken: {"t": "CodeBlock", "c": [shape, "\n".join(taken)]})
        case {"t": "DefinitionList", "c": list(entries)}:
            yield from filled(entries, atom.level, lambda taken: {"t": "DefinitionList", "c": taken})
        case {"t": "BulletList", "c": [[first, *rest]]} | {"t": "OrderedList", "c": [_, [[first, *rest]]]}:
            # The mark stands at the first part.
            [opening, *more] = parts(Atom(first, words_of([first]), atom.level), number)
            held = [[opening.block]]
            bullets = atom.block["t"] == "BulletList"
            marked = {**atom.block, "c": held if bullets else [atom.block["c"][0], held]}
            yield Atom(marked, opening.text, atom.level, atom.item_of)
            yield from more
            for block in rest:
                for inner in atoms(block, number):
                    # pandoc puts only what stands behind something a level further in.
                    nested = {"t": "BulletList", "c": [[{"t": "Div", "c": [["", [], []], []]}, inner.block]]}
                    yield Atom(nested, inner.text, inner.level + 1) if inner.level else inner
        case _:
            yield atom


def atoms(block: Block, number: int) -> Iterator[Atom]:
    """What the block says, in parts that a slide holds. [number] tells the lists of one slide apart."""
    for atom in whole_atoms(block, number):
        yield from parts(atom, number)


def whole_atoms(block: Block, number: int) -> Iterator[Atom]:
    match block:
        case {"t": "BlockQuote", "c": list(inner)}:
            # pandoc writes a quotation larger than the text around it.
            for held in inner:
                yield from whole_atoms(held, number)
        case {"t": "BulletList", "c": list(items)}:
            for item in items:
                yield Atom({"t": "BulletList", "c": [with_its_lines(item)]}, words_of(item), 1, number)
        case {"t": "OrderedList", "c": [[int(start), *style], list(items)]}:
            for place, item in enumerate(items, start):
                yield Atom({"t": "OrderedList", "c": [[place, *style], [with_its_lines(item)]]}, words_of(item), 1, number)
        case {"t": "HorizontalRule"}:
            pass
        case _:
            yield Atom(block, words_of([block]))


def joined(found: Sequence[Atom]) -> Iterator[Block]:
    for number, group in groupby(found, key=lambda atom: atom.item_of):
        held = [atom.block for atom in group]
        match held[0]:
            case {"t": "BulletList"} if number is not None:
                yield {"t": "BulletList", "c": [item for block in held for item in block["c"]]}
            case {"t": "OrderedList", "c": [style, _]} if number is not None:
                yield {"t": "OrderedList", "c": [style, [item for block in held for item in block["c"][1]]]}
            case _:
                yield from held


def pages(found: Sequence[Atom], box: Box) -> list[tuple[Atom, ...]]:
    """The words in order, as many on each slide as it holds."""
    made: list[tuple[Atom, ...]] = []
    page: tuple[Atom, ...] = ()
    for atom in found:
        if page and not fits((*page, atom), box):
            # A heading goes on with what it is over.
            ended = len(page)
            while ended > 1 and page[ended - 1].block.get("t") == "Header":
                ended -= 1
            made.append(page[:ended])
            page = page[ended:]
        page = (*page, atom)
    return [*made, page] if page else made


@dataclass(frozen=True, slots=True)
class Slide:
    words: tuple[Atom, ...] = ()
    shown: Block | None = None  # the picture or the table
    room: Box = BODY  # for the words

    def blocks(self) -> list[Block]:
        said = list(joined(self.words))
        if self.shown is None or not said:
            return [*said, *([self.shown] if self.shown else [])]
        if self.room == BESIDE:
            return [div("columns", [div("column", said), div("column", [self.shown])])]
        return [*said, self.shown]


def div(name: str, blocks: list[Block]) -> Block:
    return {"t": "Div", "c": [["", [name], []], blocks]}


def quiet(picture: Block) -> Block:
    """The picture with its description for a reader who cannot see it, and not as words under it."""
    match picture:
        case {"t": "Image", "c": [shape, list(alt), [path, _]]}:
            return {"t": "Image", "c": [shape, [], [path, page_blocks.one_line([{"t": "Plain", "c": alt}])]]}
        case {"t": "Link", "c": [shape, [inner], address]}:
            return {"t": "Link", "c": [shape, [quiet(inner)], address]}
        case {"t": "Para", "c": [inner]}:
            return {"t": "Para", "c": [quiet(inner)]}
        case _:
            raise ValueError("expected a picture")


@dataclass(frozen=True, slots=True)
class Row:
    cells: object
    height: float
    held: bool  # a cell of a row above reaches into it


@dataclass(frozen=True, slots=True)
class Laid:
    """A table with the width of each column and the height of each row, in a place of this width."""

    table: Block
    head: float
    body: tuple[Row, ...]
    foot: float
    squeezed: bool  # a column has less than its longest line

    def fits(self, box: Box) -> bool:
        return not self.squeezed and self.head + sum(row.height for row in self.body) + self.foot <= box.height

    def part(self, rows: Sequence[Row], last: bool) -> Block:
        shape, _, columns, head, bodies, [foot_shape, foot] = self.table["c"]
        body_shape, labels, _, _ = bodies[0] if bodies else (["", [], []], 0, [], [])
        return {"t": "Table", "c": [
            shape, [None, []], columns, head, [[body_shape, labels, [], [row.cells for row in rows]]], [foot_shape, foot if last else []],
        ]}


def laid(table: Block, place: Box) -> Laid:
    shape, caption, columns, head, bodies, foot = table["c"]
    grid = page_blocks.table_grid(table)
    texts = [[words_of(cell) for cell in row] for row in grid.rows]
    spanned = {(row, column) for row, column, _, across in grid.merged if across > 1}
    # Each column asks for its longest line, and needs its longest word.
    asked, needed = [], []
    for column in range(len(columns)):
        said = [line for row, cells in enumerate(texts) if (row, column) not in spanned for line in cells[column].split("\n")]
        asked.append(max(map(width, said), default=0))
        needed.append(max((width(word) for line in said for word in line.split()), default=0))
    # A word of Korean breaks anywhere, so a long one needs less than all of itself.
    room = place.width / TABLE_LETTERS
    edges = 2 * BOX_SIDE / TABLE_LETTERS
    needed = [min(need, room / 4) + edges for need in needed]
    asked = [max(ask + edges, need) for ask, need in zip(asked, needed, strict=True)]
    squeezed = sum(asked) > room
    if squeezed and room > sum(needed):
        spare = (room - sum(needed)) / (sum(asked) - sum(needed))
        asked = [need + (ask - need) * spare for ask, need in zip(asked, needed, strict=True)]
    shares = [max(ask / sum(asked), LEAST_SHARE) for ask in asked]
    shares = [share / sum(shares) for share in shares]
    across = {(row, column): columns_over for row, column, _, columns_over in grid.merged}

    def tall(row: int) -> float:
        most = max((
            lines(text, max(sum(shares[column:column + across.get((row, column), 1)]) * room - edges, 1))
            for column, text in enumerate(texts[row])
        ), default=1)
        return most * TABLE_LETTERS * LINE_HEIGHT + 2 * BOX_TOP

    heights = [tall(row) for row in range(len(texts))]
    reached = {
        row for first, _, down, _ in grid.merged for row in range(first + 1, first + down)
    }
    cells = [row for _, _, over, rows in bodies for row in (*over, *rows)]
    first, end = grid.head, len(texts) - grid.foot
    return Laid(
        {"t": "Table", "c": [
            shape, caption, [[align, {"t": "ColWidth", "c": share}] for (align, _), share in zip(columns, shares, strict=True)],
            head, bodies, foot,
        ]},
        sum(heights[:first]),
        tuple(Row(row, heights[first + place], first + place in reached) for place, row in enumerate(cells)),
        sum(heights[end:]),
        squeezed,
    )


def table_parts(table: Block, above: bool) -> Iterator[Block]:
    """The table on as many slides as its rows take, under its heads each time. [above] says that the first has words over it."""
    plan = laid(table, BODY)
    rows = plan.body
    start = 0
    while True:
        room = (UNDER if above and start == 0 else BODY).height - plan.head
        used, end, cut = 0.0, start, start
        while end < len(rows) and used + rows[end].height <= room:
            used += rows[end].height
            end += 1
            if end == len(rows) or not rows[end].held:
                cut = end
        if end == len(rows) and used + plan.foot <= room:
            yield plan.part(rows[start:], True)
            return
        # Its last row goes along with a foot that has no room, and a row too high for any slide stands on its own.
        if cut == len(rows) and cut - start > 1:
            cut -= 1
            while cut > start + 1 and rows[cut].held:
                cut -= 1
        if cut == start:
            cut = next((place for place in range(start + 1, len(rows)) if not rows[place].held), len(rows))
        yield plan.part(rows[start:cut], cut == len(rows))
        if cut == len(rows):
            return
        start = cut


def planned(blocks: list[Block], title: str) -> list[Slide]:
    """The slides of one heading."""
    made: list[Slide] = []
    waiting: tuple[Atom, ...] = ()

    def said(words: tuple[Atom, ...], box: Box) -> tuple[Atom, ...]:
        """Put the words on slides of their own, but for the last that [box] holds."""
        if fits(words, box):
            return words
        *full, last = pages(words, BODY)
        made.extend(Slide(page) for page in full)
        if fits(last, box):
            return last
        made.append(Slide(last))
        return ()

    for number, block in enumerate(blocks):
        if page_blocks.is_picture(block):
            made.append(Slide(said(waiting, BESIDE), quiet(block), BESIDE))
            waiting = ()
        elif block.get("t") == "Table":
            caption = block["c"][1][1]
            if caption and page_blocks.one_line(caption) != title:
                waiting = (*waiting, *(atom for part in caption for atom in atoms(part, number)))
            narrow = laid(block, SHOWN)
            if narrow.fits(SHOWN):
                made.append(Slide(said(waiting, BESIDE), narrow.part(narrow.body, True), BESIDE))
            else:
                above = said(waiting, ABOVE)
                first, *more = table_parts(block, bool(above))
                made += [Slide(above, first, ABOVE), *(Slide((), part, ABOVE) for part in more)]
            waiting = ()
        elif block.get("t") == "HorizontalRule":
            made.extend(Slide(page) for page in pages(waiting, BODY))
            waiting = ()
        elif page_blocks.one_line([block]) != title:
            waiting = (*waiting, *atoms(block, number))
    # A table without words over it may have taken their room.
    if waiting and made and (made[-1].words or made[-1].room != ABOVE) and fits((*made[-1].words, *waiting), made[-1].room):
        made[-1] = replace(made[-1], words=(*made[-1].words, *waiting))
    else:
        made.extend(Slide(page) for page in pages(waiting, BODY))
    return made


@dataclass(frozen=True, slots=True)
class Section:
    level: int
    title: list[object]
    blocks: list[Block]


def sections(blocks: list[Block]) -> tuple[list[Block], list[Section]]:
    """What stands before the first heading of a slide, and what each of them has under it."""
    before: list[Block] = []
    found: list[Section] = []
    for block in blocks:
        match block:
            case {"t": "Header", "c": [int(level), _, list(title)]} if level <= 2:
                found.append(Section(level, title, []))
            case _:
                (found[-1].blocks if found else before).append(block)
    return before, found


def header(level: int, title: list[object], place: str = "") -> Block:
    more = [{"t": "Space"}, {"t": "Str", "c": place}] if place else []
    return {"t": "Header", "c": [level, ["", [], []], [*title, *more]]}


def cover_words(paragraphs: list[Block]) -> list[object]:
    """The paragraphs as the lines under a title, or nothing if they are more than it has room for."""
    if not fits([atom for number, block in enumerate(paragraphs) for atom in atoms(block, number)], COVER_WORDS):
        return []
    said: list[object] = []
    for block in paragraphs:
        said += [*([{"t": "LineBreak"}] if said else []), *block["c"]]
    return said


def deck(document: dict[str, object]) -> dict[str, object]:
    """The same document with a heading for every slide, and no more under it than the slide holds."""
    match page_blocks.slides(page_blocks.without(document, page_blocks.TAGS)):
        case {"meta": dict(meta), "blocks": list(blocks)}:
            pass
        case _:
            raise ValueError("expected a pandoc document")
    before, found = sections(blocks)
    shown: list[Block] = []
    meta = {"monofont": {"t": "MetaString", "c": CODE_FONT}, **meta}
    titled = bool(page_blocks.page_title(meta))
    # Of several first headings each is a slide, and none of them names the rest.
    if not titled and found and [section.level for section in found].count(1) == 1 == found[0].level:
        opening, *found = found
        meta["title"] = {"t": "MetaInlines", "c": opening.title}
        before = [*before, *opening.blocks]
        titled = True
    if titled:
        name = meta["title"]["c"]
        opening_words = list(takewhile(lambda block: block.get("t") in ("Para", "Plain") and not page_blocks.is_picture(block), before))
        if "subtitle" not in meta and (words := cover_words(opening_words)):
            meta["subtitle"] = {"t": "MetaInlines", "c": words}
            before = before[len(opening_words):]
        if before:
            found = [Section(2, name, before), *found]
    elif before:
        found = [Section(2, [], before), *found]
    for section in found:
        made = planned(section.blocks, page_blocks.one_line([header(2, section.title)]))
        if not made:
            shown.append(header(section.level, section.title))
        for number, slide in enumerate(made, 1):
            place = f"({number}/{len(made)})" if len(made) > 1 and section.title else ""
            # A note to the heading is told once.
            title = section.title if number == 1 else page_blocks.without(section.title, ("Note",))
            shown += [header(2, title, place), *slide.blocks()]
    return {**document, "meta": meta, "blocks": shown}
