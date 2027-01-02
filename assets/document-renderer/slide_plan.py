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
DRESSES = ("Strong", "Emph", "Underline", "Strikeout", "Superscript", "Subscript", "SmallCaps")
NOTES, NOTES_PLACE = "각주", "masc-notes"


def width(text: str) -> float:
    """How wide the text is, in the size of its letters."""
    return sum(1.0 if unicodedata.east_asian_width(letter) in "WF" else NARROW for letter in text)


def lines(text: str, room: float) -> int:
    """How many lines the text takes where [room] letters go in one."""
    return sum(max(1, math.ceil(width(line) / (room * FILLED))) for line in text.split("\n"))


def words_of(blocks: list[Block]) -> str:
    return page_blocks.plain(page_blocks.Reader(lambda _: False).blocks(blocks))


@dataclass(frozen=True, slots=True, eq=False)
class Items:
    """Which list an item is from. Two lists that look the same are still two."""


@dataclass(frozen=True, slots=True)
class Atom:
    """Words that stay on one slide. The items of a list come back together in one."""

    block: Block
    text: str
    level: int = 0
    item_of: Items | None = None

    def height(self, box: Box) -> float:
        # Code stands as far in as the words of a list.
        level = self.level + 1 if self.block.get("t") == "CodeBlock" else self.level
        room = (box.width - 2 * BOX_SIDE - INDENT * level) / box.letters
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


@dataclass(frozen=True, slots=True)
class Leaf:
    part: Block
    inside: tuple[Block, ...]  # what it stands in, from the outside in


def leaves(said: list[Block], inside: tuple[Block, ...] = ()) -> Iterator[Leaf]:
    for part in said:
        match part:
            case {"t": str(kind), "c": [_, *_] as inner} if kind in DRESSES:
                yield from leaves(inner, (*inside, part))
            case {"t": "Quoted", "c": [{"t": str(kind)}, list(inner)]}:
                # Words that go on over several slides are still one quotation.
                opening, closing = page_blocks.quotation_marks(kind)
                yield Leaf({"t": "Str", "c": opening}, inside)
                yield from leaves(inner, inside)
                yield Leaf({"t": "Str", "c": closing}, inside)
            case {"t": "Span" | "Cite" | "Link", "c": [_, [_, *_] as inner, *_]}:
                yield from leaves(inner, (*inside, part))
            case _:
                yield Leaf(part, inside)


def rebuilt(found: Sequence[Leaf], depth: int = 0) -> list[Block]:
    """The leaves back in what they stood in, once for all of them that stand together."""
    made: list[Block] = []
    for holder, group in groupby(found, key=lambda leaf: id(leaf.inside[depth]) if depth < len(leaf.inside) else None):
        held = list(group)
        if holder is None:
            made += [leaf.part for leaf in held]
            continue
        around = held[0].inside[depth]
        inner = rebuilt(held, depth + 1)
        if around["t"] not in DRESSES:
            shape, _, *rest = around["c"]
            inner = [shape, inner, *rest]
        made.append({**around, "c": inner})
    return made


def at_spaces(said: list[Block]) -> list[list[Leaf]]:
    """The words with the space in front of each, where a line can end."""
    found: list[list[Leaf]] = [[]]
    for leaf in leaves(said):
        if leaf.part.get("t") in BREAKS:
            found.append([leaf])
        else:
            found[-1].append(leaf)
    return found


def paragraph(kind: str, taken: list[list[Leaf]]) -> Block:
    """The words as one paragraph, without the space in front of the first."""
    first, *others = taken
    return {"t": kind, "c": rebuilt([
        *(leaf for leaf in first if leaf.part.get("t") not in BREAKS), *(leaf for word in others for leaf in word),
    ])}


def filled[Unit](units: Sequence[Unit], level: int, made: Callable[[list[Unit]], Block], under: Sequence[Atom]) -> Iterator[Atom]:
    """What is made of the units, as many at a time as a slide holds, the first of them [under] these headings."""
    taken: list[Unit] = []
    for unit in units:
        block = made([*taken, unit])
        if taken and not fits([*under, Atom(block, words_of([block]), level)], BODY):
            full = made(taken)
            yield Atom(full, words_of([full]), level)
            taken, under = [], ()
        taken.append(unit)
    last = made(taken)
    yield Atom(last, words_of([last]), level)


def parts(atom: Atom, under: Sequence[Atom]) -> Iterator[Atom]:
    """The atom, or the parts of one that is too much for the slide that has [under] over it."""
    if fits([*under, atom], BODY):
        yield atom
        return
    match atom.block:
        case {"t": "Para" | "Plain" as kind, "c": list(said)}:
            yield from filled(at_spaces(said), atom.level, lambda taken: paragraph(kind, taken), under)
        case {"t": "CodeBlock", "c": [shape, str(code)]}:
            yield from filled(code.split("\n"), atom.level, lambda taken: {"t": "CodeBlock", "c": [shape, "\n".join(taken)]}, under)
        case {"t": "DefinitionList", "c": list(entries)}:
            yield from filled(entries, atom.level, lambda taken: {"t": "DefinitionList", "c": taken}, under)
        case {"t": "BulletList", "c": [[first, *rest]]} | {"t": "OrderedList", "c": [_, [[first, *rest]]]}:
            # The mark stands at the first part.
            [opening, *more] = parts(Atom(first, words_of([first]), atom.level), under)
            held = [[opening.block]]
            bullets = atom.block["t"] == "BulletList"
            marked = {**atom.block, "c": held if bullets else [atom.block["c"][0], held]}
            yield Atom(marked, opening.text, atom.level, atom.item_of)
            yield from more
            for block in rest:
                for inner in atoms(block):
                    # pandoc puts only what stands behind something a level further in.
                    nested = {"t": "BulletList", "c": [[{"t": "Div", "c": [["", [], []], []]}, inner.block]]}
                    yield Atom(nested, inner.text, inner.level + 1) if inner.level else inner
        case _:
            yield atom


def atoms(block: Block, under: Sequence[Atom] = ()) -> Iterator[Atom]:
    """What the block says, in parts that a slide holds, the first of them [under] these headings."""
    for atom in whole_atoms(block):
        yield from parts(atom, under)
        under = ()


def whole_atoms(block: Block) -> Iterator[Atom]:
    match block:
        case {"t": "BlockQuote", "c": list(inner)}:
            # pandoc writes a quotation larger than the text around it.
            for held in inner:
                yield from whole_atoms(held)
        case {"t": "BulletList", "c": list(items)}:
            together = Items()
            for item in items:
                yield Atom({"t": "BulletList", "c": [with_its_lines(item)]}, words_of(item), 1, together)
        case {"t": "OrderedList", "c": [[int(start), *style], list(items)]}:
            together = Items()
            for place, item in enumerate(items, start):
                yield Atom({"t": "OrderedList", "c": [[place, *style], [with_its_lines(item)]]}, words_of(item), 1, together)
        case {"t": "HorizontalRule"}:
            pass
        case _:
            yield Atom(block, words_of([block]))


def joined(found: Sequence[Atom]) -> Iterator[Block]:
    """The items back in their lists. Of a list that goes on from another slide each keeps its own number:
    pandoc writes the first number of a list at every item, and LibreOffice then counts none of them on."""
    for together, group in groupby(found, key=lambda atom: atom.item_of):
        held = [atom.block for atom in group]
        match held[0]:
            case {"t": "BulletList"} if together is not None:
                yield {"t": "BulletList", "c": [item for block in held for item in block["c"]]}
            case {"t": "OrderedList", "c": [[1, *_] as style, _]} if together is not None:
                yield {"t": "OrderedList", "c": [style, [item for block in held for item in block["c"][1]]]}
            case _:
                yield from held


def last_headings(page: Sequence[Atom]) -> tuple[Atom, ...]:
    """The headings at the end of the page, which go on with what they are over."""
    return tuple(takewhile(lambda atom: atom.block.get("t") == "Header", reversed(page)))[::-1]


def pages(found: Sequence[Atom], box: Box) -> list[tuple[Atom, ...]]:
    """The words in order, as many on each slide as it holds."""
    made: list[tuple[Atom, ...]] = []
    page: tuple[Atom, ...] = ()
    for atom in found:
        if page and not fits((*page, atom), box):
            over = last_headings(page[1:])
            made.append(page[:len(page) - len(over)])
            page = over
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


def planned(blocks: list[Block]) -> list[Slide]:
    """The slides of one heading, or of what stands between two rules."""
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
        over = last_headings(last)
        while not fits(over, box):
            over = over[1:]
        made.append(Slide(last[:len(last) - len(over)]))
        return over

    for block in blocks:
        if page_blocks.is_picture(block):
            made.append(Slide(said(waiting, BESIDE), quiet(block), BESIDE))
            waiting = ()
        elif block.get("t") == "Table":
            waiting = (*waiting, *(atom for part in block["c"][1][1] for atom in atoms(part)))
            narrow = laid(block, SHOWN)
            if narrow.fits(SHOWN):
                made.append(Slide(said(waiting, BESIDE), narrow.part(narrow.body, True), BESIDE))
            else:
                above = said(waiting, ABOVE)
                first, *more = table_parts(block, bool(above))
                made += [Slide(above, first, ABOVE), *(Slide((), part, ABOVE) for part in more)]
            waiting = ()
        else:
            waiting = (*waiting, *atoms(block, last_headings(waiting)))
    # What comes after a table that has its words over it may speak of the table above.
    if waiting and made and made[-1].room == BESIDE and fits((*made[-1].words, *waiting), BESIDE):
        made[-1] = replace(made[-1], words=(*made[-1].words, *waiting))
    else:
        made.extend(Slide(page) for page in pages(waiting, BODY))
    return made


@dataclass(frozen=True, slots=True)
class Section:
    level: int
    title: list[object]
    blocks: list[Block]
    place: str = ""  # where a link in the document goes

    def slides(self) -> Iterator[Slide]:
        for rule, between in groupby(self.blocks, key=lambda block: block.get("t") == "HorizontalRule"):
            if not rule:
                yield from planned(list(between))


def sections(blocks: list[Block]) -> tuple[list[Block], list[Section]]:
    """What stands before the first heading of a slide, and what each of them has under it."""
    before: list[Block] = []
    found: list[Section] = []
    for block in blocks:
        match block:
            case {"t": "Header", "c": [int(level), [str(place), *_], list(title)]} if level <= 2:
                found.append(Section(level, title, [], place))
            case _:
                (found[-1].blocks if found else before).append(block)
    return before, found


def header(level: int, title: list[object], place: str, more: str = "") -> Block:
    return {"t": "Header", "c": [level, [place, [], []], [*title, *([{"t": "Space"}, {"t": "Str", "c": more}] if more else [])]]}


def with_numbers(node: object, notes: list[list[Block]]) -> object:
    """The same content with its number for each note. The notes go to [notes]."""
    match node:
        case {"t": "Note", "c": list(said)}:
            notes.append(said)
            number = {"t": "Str", "c": str(len(notes))}
            return {"t": "Superscript", "c": [{"t": "Link", "c": [["", [], []], [number], [f"#{NOTES_PLACE}", ""]]}]}
        case dict(fields):
            return {name: with_numbers(value, notes) for name, value in fields.items()}
        case list(items):
            return [with_numbers(item, notes) for item in items]
        case _:
            return node


def with_notes_last(document: object) -> object:
    """The same document with its notes as a list at its end. pandoc puts all of them on one slide, however many."""
    notes: list[list[Block]] = []
    match with_numbers(document, notes):
        case {"blocks": list(blocks)} as numbered if notes:
            listed = {"t": "OrderedList", "c": [[1, {"t": "Decimal"}, {"t": "Period"}], notes]}
            return {**numbered, "blocks": [*blocks, header(2, [{"t": "Str", "c": NOTES}], NOTES_PLACE), listed]}
        case _:
            return document


def cover_words(paragraphs: list[Block]) -> list[object]:
    """The paragraphs as the lines under a title, or nothing if they are more than it has room for."""
    if not fits([atom for block in paragraphs for atom in atoms(block)], COVER_WORDS):
        return []
    said: list[object] = []
    for block in paragraphs:
        said += [*([{"t": "LineBreak"}] if said else []), *block["c"]]
    return said


def deck(document: dict[str, object]) -> dict[str, object]:
    """The same document with a heading for every slide, and no more under it than the slide holds."""
    match page_blocks.slides(with_notes_last(page_blocks.without(document, page_blocks.TAGS))):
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
        made = list(section.slides())
        if not made:
            shown.append(header(section.level, section.title, section.place))
        for number, slide in enumerate(made, 1):
            more = f"({number}/{len(made)})" if len(made) > 1 and section.title else ""
            shown += [header(2, section.title, section.place if number == 1 else "", more), *slide.blocks()]
    return {**document, "meta": meta, "blocks": shown}
