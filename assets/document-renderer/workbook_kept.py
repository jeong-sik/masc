"""Say what an Excel file still has after an editor saved it.

    python3 -I assets/document-renderer/workbook_kept.py [--nothing-lost] <before.xlsx> <after.xlsx> [Z1=1]

A cell and its value after the files must be in the saved one. With
--nothing-lost a lost fact is a failure too, and not only told.

Each feature is read as a set of facts ("this cell has this comment"), so a
feature that moved, changed or lost one of two is seen, not only one that went.
The parts of the file may be named and ordered differently: only facts count.
"""

import argparse
from collections.abc import Callable, Iterator
from dataclasses import dataclass
import hashlib
from pathlib import Path, PurePosixPath
import re
import sys
import xml.etree.ElementTree as ET
from zipfile import ZipFile

Fact = tuple[str, ...]
RELATION = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
# Excel writes these before functions that came after 2007.
FUNCTION_MARKS = ("_xlfn.", "_xlws.", "_xlpm.")
SIGNIFICANT = ".12g"
LETTERS = 26
# Text and quoted sheet names are matched first, so that nothing in them is read as a cell.
CELL_IN_FORMULA = re.compile(r"""(?P<quoted>"[^"]*"|'[^']*')|(?<![\w.$])(?P<column>\$?[A-Z]{1,3})(?P<row>\$?[1-9]\d*)(?![\w.(])""")


def local(tag: str) -> str:
    return tag.rpartition("}")[2]


def under(node: ET.Element, *names: str) -> Iterator[ET.Element]:
    return (found for found in node.iter() if local(found.tag) in names)


def said(node: ET.Element) -> str:
    return "".join(part.text or "" for part in under(node, "t"))


def plain(formula: str) -> str:
    for mark in FUNCTION_MARKS:
        formula = formula.replace(mark, "")
    return formula.replace(" ", "").removeprefix("=")


def column_number(name: str) -> int:
    count = 0
    for letter in name:
        count = count * LETTERS + ord(letter) - ord("A") + 1
    return count


def column_name(count: int) -> str:
    name = ""
    while count > 0:
        count, letter = divmod(count - 1, LETTERS)
        name = chr(ord("A") + letter) + name
    return name


def place(cell: str) -> tuple[int, int]:
    letters = cell.rstrip("0123456789")
    return column_number(letters), int(cell[len(letters):])


def moved(formula: str, start: str, to: str) -> str:
    """The formula of `start` as Excel reads it in `to`: references without a $ move along."""
    columns, rows = (there - here for here, there in zip(place(start), place(to), strict=True))

    def move(found: re.Match[str]) -> str:
        if found["quoted"] is not None:
            return found["quoted"]
        column, row = found["column"], found["row"]
        column = column if column.startswith("$") else column_name(column_number(column) + columns)
        return column + (row if row.startswith("$") else str(int(row) + rows))

    return CELL_IN_FORMULA.sub(move, formula)


def number(text: str) -> str:
    try:
        return format(float(text), SIGNIFICANT)
    except ValueError:
        return text


@dataclass(frozen=True, slots=True)
class Part:
    """One XML file of the workbook, and the files it points to by id."""

    path: str
    root: ET.Element
    links: dict[str, tuple[str, str]]  # id -> kind, path or address


@dataclass(frozen=True, slots=True)
class Sheet:
    name: str
    part: Part


@dataclass(frozen=True, slots=True)
class Book:
    files: dict[str, bytes]
    part: Part
    sheets: tuple[Sheet, ...]
    strings: tuple[ET.Element, ...]
    styles: ET.Element


def open_part(files: dict[str, bytes], path: str) -> Part:
    place = PurePosixPath(path)
    links = {}
    relations = files.get(str(place.parent / "_rels" / f"{place.name}.rels"))
    if relations is not None:
        for link in under(ET.fromstring(relations), "Relationship"):
            target = link.attrib["Target"]
            if link.get("TargetMode") != "External":
                target = resolve(place.parent, target)
            links[link.attrib["Id"]] = (link.attrib["Type"].rpartition("/")[2], target)
    return Part(path, ET.fromstring(files[path]), links)


def resolve(folder: PurePosixPath, target: str) -> str:
    if target.startswith("/"):
        return target.removeprefix("/")
    steps: list[str] = list(folder.parts)
    for step in PurePosixPath(target).parts:
        if step == "..":
            steps.pop()
        else:
            steps.append(step)
    return "/".join(steps)


def linked(book: Book, part: Part, kind: str) -> Iterator[Part]:
    return (open_part(book.files, path) for of, path in part.links.values() if of == kind)


def read(path: Path) -> Book:
    with ZipFile(path) as archive:
        files = {name: archive.read(name) for name in archive.namelist() if not name.endswith("/")}
    start = next(target for kind, target in open_part_links(files) if kind == "officeDocument")
    part = open_part(files, start)
    sheets = tuple(Sheet(s.attrib["name"], open_part(files, part.links[s.attrib[RELATION + "id"]][1])) for s in under(part.root, "sheet"))
    only = {kind: target for kind, target in part.links.values() if kind in ("sharedStrings", "styles")}
    strings = tuple(under(ET.fromstring(files[only["sharedStrings"]]), "si")) if "sharedStrings" in only else ()
    return Book(files, part, sheets, strings, ET.fromstring(files[only["styles"]]))


def open_part_links(files: dict[str, bytes]) -> Iterator[tuple[str, str]]:
    for link in under(ET.fromstring(files["_rels/.rels"]), "Relationship"):
        yield link.attrib["Type"].rpartition("/")[2], resolve(PurePosixPath(""), link.attrib["Target"])


def area(rule: ET.Element) -> str:
    """The cells a rule is for. Rules added after 2007 say it in an element."""
    return rule.get("sqref") or " ".join(where.text or "" for where in under(rule, "sqref"))


def content(book: Book, cell: ET.Element) -> ET.Element | None:
    """Where a cell's words are, when it has words."""
    match cell.get("t"):
        case "s":
            return book.strings[int(next(under(cell, "v")).text or "")]
        case "inlineStr":
            return next(under(cell, "is"))
        case _:
            return None


def values(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for cell in under(sheet.part.root, "c"):
        words, value = content(book, cell), next(under(cell, "v"), None)
        if words is not None:
            yield cell.attrib["r"], said(words)
        elif value is not None and value.text is not None:
            yield cell.attrib["r"], number(value.text)


def formulas(book: Book, sheet: Sheet) -> Iterator[Fact]:
    shared: dict[str, tuple[str, str]] = {}  # number of the formula -> the cell that writes it out, and how
    for cell in under(sheet.part.root, "c"):
        at = cell.attrib["r"]
        for formula in under(cell, "f"):
            match formula.get("t"), formula.text:
                case "shared", None:
                    start, written = shared[formula.attrib["si"]]
                    yield at, plain(moved(written, start, at))
                case "shared", str(written):
                    shared[formula.attrib["si"]] = at, written
                    yield at, plain(written)
                case _, written:
                    yield at, plain(written or "")


# Number formats and colors that a file may name by number (ECMA-376 part 1, 18.8.30 and 18.8.27).
BUILT_IN_SHAPES = {
    "0": "General", "1": "0", "2": "0.00", "3": "#,##0", "4": "#,##0.00", "9": "0%", "10": "0.00%", "11": "0.00E+00",
    "12": "# ?/?", "13": "# ??/??", "14": "mm-dd-yy", "15": "d-mmm-yy", "16": "d-mmm", "17": "mmm-yy", "18": "h:mm AM/PM",
    "19": "h:mm:ss AM/PM", "20": "h:mm", "21": "h:mm:ss", "22": "m/d/yy h:mm", "45": "mm:ss", "46": "[h]:mm:ss", "47": "mmss.0",
    "48": "##0.0E+0", "49": "@",
}
NUMBERED_COLORS = """
    000000 FFFFFF FF0000 00FF00 0000FF FFFF00 FF00FF 00FFFF 000000 FFFFFF FF0000 00FF00 0000FF FFFF00 FF00FF 00FFFF
    800000 008000 000080 808000 800080 008080 C0C0C0 808080 9999FF 993366 FFFFCC CCFFFF 660066 FF8080 0066CC CCCCFF
    000080 FF00FF FFFF00 00FFFF 800080 800000 008080 0000FF 00CCFF CCFFFF CCFFCC FFFF99 99CCFF FF99CC CC99FF FFCC99
    3366FF 33CCCC 99CC00 FFCC00 FF9900 FF6600 666699 969696 003366 339966 003300 333300 993300 993366 333399 333333
""".split()


def color(book: Book, said_as: ET.Element) -> str | None:
    """None for a color this tool cannot name, such as the system's own."""
    match said_as.attrib:
        case {"rgb": code}:
            return code[-6:]
        case {"indexed": at}:
            own = [c.attrib["rgb"][-6:] for c in under(book.styles, "rgbColor")]
            return dict(enumerate(own or NUMBERED_COLORS)).get(int(at))
        case {"theme": theme}:
            return f"theme {theme} {float(said_as.get('tint', '0')):.3f}"
        case _:
            return None


def cell_formats(book: Book, sheet: Sheet) -> Iterator[Fact]:
    shapes = BUILT_IN_SHAPES | {s.attrib["numFmtId"]: s.attrib["formatCode"] for s in under(book.styles, "numFmt") if "formatCode" in s.attrib}
    lists = {name: list(next(under(book.styles, name), ET.Element(name))) for name in ("fonts", "fills", "borders", "cellXfs")}
    lists["borders"] = lists["borders"] or [ET.Element("border")]
    for cell in under(sheet.part.root, "c"):
        style = lists["cellXfs"][int(cell.get("s", "0"))]
        font, fill = lists["fonts"][int(style.get("fontId", "0"))], lists["fills"][int(style.get("fillId", "0"))]
        shape = shapes.get(style.get("numFmtId", "0"), style.get("numFmtId", "0")).replace("\\", "").replace('"', "")
        found = [("shape", shape)] if shape != "General" else []
        found += [("bold", "")] if any(b.get("val", "1") in ("1", "true") for b in under(font, "b")) else []
        found += [("ink", ink) for c in under(font, "color") if (ink := color(book, c)) not in (None, "000000", "theme 1 0.000")]
        found += [("fill", inside) for c in under(fill, "fgColor") if (inside := color(book, c)) is not None]
        found += [("pattern", p.attrib["patternType"], *(color(book, c) or "" for c in under(p, "bgColor"))) for p in under(fill, "patternFill") if p.get("patternType", "none") not in ("none", "solid")]
        border = lists["borders"][int(style.get("borderId", "0"))]
        found += [("border", local(side.tag), side.attrib["style"]) for side in border if side.get("style", "none") != "none"]
        found += [("align", a.attrib["horizontal"]) for a in under(style, "alignment") if a.get("horizontal", "general") != "general"]
        yield from ((cell.attrib["r"], *what) for what in found)


def mixed_text(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for cell in under(sheet.part.root, "c"):
        words = content(book, cell)
        for run in under(words, "r") if words is not None else ():
            if any(True for _ in under(run, "b")):
                yield cell.attrib["r"], said(run)


def layout(book: Book, sheet: Sheet) -> Iterator[Fact]:
    root = sheet.part.root
    yield from (("merged", m.attrib["ref"]) for m in under(root, "mergeCell"))
    yield from (("frozen", number(p.get("xSplit", "0")), number(p.get("ySplit", "0"))) for p in under(root, "pane"))
    yield from (("tab", next(iter(c.attrib.values()), "")[-6:]) for c in under(root, "tabColor"))
    yield from (("hidden row", r.attrib["r"]) for r in under(root, "row") if r.get("hidden") in ("1", "true"))
    yield from (("grouped row", r.attrib["r"], r.attrib["outlineLevel"]) for r in under(root, "row") if r.get("outlineLevel", "0") != "0")
    yield from (("width", c.attrib["min"], str(round(float(c.attrib["width"])))) for c in under(root, "col") if c.get("customWidth") in ("1", "true"))


def filters(book: Book, sheet: Sheet) -> Iterator[Fact]:
    """The filters of the sheet and of its tables, and what each lets through."""
    for part in (sheet.part, *linked(book, sheet.part, "table")):
        for kept_rows in (f for f in part.root if local(f.tag) == "autoFilter"):
            where = kept_rows.attrib["ref"]
            yield (where,)
            for column in under(kept_rows, "filterColumn"):
                conditions = (node for node in column.iter() if node is not column)
                yield from ((where, column.attrib["colId"], local(n.tag), *(f"{k}={v}" for k, v in sorted(n.attrib.items()))) for n in conditions)


def input_rules(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for rule in under(sheet.part.root, "dataValidation"):
        said_as = (part for part in rule if local(part.tag) in ("formula1", "formula2"))
        yield area(rule), rule.get("type", "none"), *("".join(part.itertext()).strip() for part in said_as)


TURNED_OFF = frozenset({"0", "false", "none"})


def painted(book: Book, rule: ET.Element) -> Iterator[str]:
    """How a rule paints a cell: written inside the rule, or by number in the styles."""
    formats = [part for part in rule if local(part.tag) == "dxf"]
    if not formats and "dxfId" in rule.attrib:
        formats = [list(next(under(book.styles, "dxfs")))[int(rule.attrib["dxfId"])]]
    for part in (part for paint in formats for part in paint):
        match local(part.tag):
            case "font":
                yield from (f"font {local(n.tag)}" for n in part if local(n.tag) in ("b", "i", "u", "strike") and n.get("val", "1") not in TURNED_OFF)
                yield from (f"font {ink}" for n in part if local(n.tag) == "color" and (ink := color(book, n)))
            case "fill":
                grounds = {local(n.tag): n for n in under(part, "fgColor", "bgColor")}
                ground = grounds.get("bgColor", grounds.get("fgColor"))
                yield from (f"fill {ink}" for n in [ground] if n is not None and (ink := color(book, n)))
            case "border":
                yield from (f"border {local(side.tag)} {side.attrib['style']}" for side in part if side.get("style", "none") != "none")
            case "numFmt":
                yield f"number {part.get('formatCode', '')}"
            case _:
                pass


def conditional_formats(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for rules in under(sheet.part.root, "conditionalFormatting"):
        for rule in under(rules, "cfRule"):
            tests = ["".join(part.itertext()).strip() for part in rule if local(part.tag) in ("formula", "f")]
            inks = [ink for part in under(rule, "colorScale", "dataBar") for c in under(part, "color", "fillColor") if (ink := color(book, c))]
            icons = [icon.get("iconSet", "3TrafficLights1") for icon in under(rule, "iconSet")]
            yield area(rules), rule.get("type", ""), rule.get("operator", ""), *tests, *inks, *icons, *sorted(painted(book, rule))


def comments(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for part in linked(book, sheet.part, "comments"):
        yield from ((c.attrib["ref"], said(c).strip()) for c in under(part.root, "comment"))


def web_links(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for link in under(sheet.part.root, "hyperlink"):
        address = sheet.part.links.get(link.get(RELATION + "id", ""), ("", link.get("location", "")))[1]
        yield link.attrib["ref"], address


def drawn(book: Book, sheet: Sheet, kind: str) -> Iterator[tuple[str, str]]:
    """The files of this kind that the sheet shows, each with the cell it starts at."""
    for drawing in linked(book, sheet.part, "drawing"):
        for anchor in under(drawing.root, "twoCellAnchor", "oneCellAnchor", "absoluteAnchor"):
            start = next(under(anchor, "from"), None)
            at = "the sheet" if start is None else f"{column_name(int(next(under(start, 'col')).text or '0') + 1)}{int(next(under(start, 'row')).text or '0') + 1}"
            used = {value for node in anchor.iter() for name, value in node.attrib.items() if name.startswith(RELATION)}
            yield from ((at, path) for link in sorted(used) for of, path in [drawing.links.get(link, ("", ""))] if of == kind)


SHAPE_EFFECTS = frozenset({"bevelT", "bevelB", "outerShdw", "innerShdw", "glow", "reflection", "softEdge"})


def shapes(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for drawing in linked(book, sheet.part, "drawing"):
        for shape in under(drawing.root, "sp", "pic", "cxnSp"):
            name = next(under(shape, "cNvPr")).get("name", "")
            yield name, said(shape).strip()
            yield from ((name, effect) for effect in sorted({local(node.tag) for node in shape.iter()} & SHAPE_EFFECTS))


def charts(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for at, path in drawn(book, sheet, "chart"):
        for chart in (open_part(book.files, path),):
            kinds = sorted({local(n.tag) for n in chart.root.iter() if local(n.tag).endswith("Chart")})
            ranges = [(f.text or "").replace("'", "") for f in under(chart.root, "f")]
            title = "".join(t.text or "" for heading in list(under(chart.root, "title"))[:1] for t in under(heading, "t"))
            yield at, "+".join(kinds), title, *ranges


def pictures(book: Book, sheet: Sheet) -> Iterator[Fact]:
    return ((at, hashlib.sha256(book.files[path]).hexdigest()) for at, path in drawn(book, sheet, "image"))


def sparklines(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for line in under(sheet.part.root, "sparkline"):
        yield tuple((n.text or "").replace("'", "").replace("$", "") for n in under(line, "f", "sqref"))


def tables(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for part in linked(book, sheet.part, "table"):
        name = part.root.get("displayName", "")
        yield name, part.root.get("ref", ""), *(c.attrib["name"] for c in under(part.root, "tableColumn"))
        yield from ((name, "format of new cells", key) for key in ("headerRowDxfId", "dataDxfId", "totalsRowDxfId", "tableBorderDxfId") if key in part.root.attrib)
        for at, column in enumerate(under(part.root, "tableColumn"), start=1):
            fills = (f for f in under(column, "calculatedColumnFormula", "totalsRowFormula"))
            yield from ((name, f"column {at}", local(f.tag), plain(f.text or "")) for f in fills)
            yield from ((name, f"column {at}", "format of new cells", key) for key in ("dataDxfId", "totalsRowDxfId") if key in column.attrib)


def pivots(book: Book, sheet: Sheet) -> Iterator[Fact]:
    """Where a pivot table is, what it reads, and what it puts where."""
    for part in linked(book, sheet.part, "pivotTable"):
        (cache,) = linked(book, part, "pivotCacheDefinition")
        names = [field.get("name", "") for field in under(cache.root, "cacheField")]
        source = next(under(cache.root, "worksheetSource"), ET.Element("none"))
        yield "reads", source.get("sheet", ""), source.get("ref", source.get("name", ""))
        yield from (("is at", place.attrib["ref"]) for place in under(part.root, "location"))
        for group, inside in (("rowFields", "field"), ("colFields", "field"), ("pageFields", "pageField")):
            for fields in under(part.root, group):
                # -2 stands for the list of values, which is not a field of the source.
                used = [int(f.get("x", f.get("fld", "0"))) for f in under(fields, inside)]
                yield group, *(names[at] for at in used if at >= 0)
        yield from (("dataField", names[int(f.attrib["fld"])], f.get("subtotal", "sum")) for f in under(part.root, "dataField"))


def inserted_files(book: Book, sheet: Sheet) -> Iterator[Fact]:
    for kind, path in sheet.part.links.values():
        if kind in ("oleObject", "package"):
            yield (hashlib.sha256(book.files[path]).hexdigest(),)


def printing(book: Book, sheet: Sheet) -> Iterator[Fact]:
    root = sheet.part.root
    yield from (("orientation", p.attrib["orientation"]) for p in under(root, "pageSetup") if p.get("orientation", "default") not in ("default", "portrait"))
    yield from (("header", h.text or "") for h in under(root, "oddHeader") if h.text)


def protection(book: Book, sheet: Sheet) -> Iterator[Fact]:
    return ((p.attrib["sheet"].replace("true", "1"),) for p in under(sheet.part.root, "sheetProtection") if "sheet" in p.attrib)


OF_A_SHEET: dict[str, Callable[[Book, Sheet], Iterator[Fact]]] = {
    "values": values, "formulas": formulas, "cell formats": cell_formats, "bold inside a cell": mixed_text,
    "layout": layout, "filters": filters, "input rules": input_rules, "conditional formats": conditional_formats,
    "comments": comments, "links": web_links, "charts": charts, "pictures": pictures, "shapes": shapes, "sparklines": sparklines,
    "tables": tables, "pivot tables": pivots, "inserted files": inserted_files, "printing": printing, "protection": protection,
}


def facts(book: Book) -> dict[str, frozenset[Fact]]:
    found = {name: frozenset((sheet.name, *fact) for sheet in book.sheets for fact in look(book, sheet)) for name, look in OF_A_SHEET.items()}
    found["sheets"] = frozenset((sheet.name, local(sheet.part.root.tag)) for sheet in book.sheets)
    found["macros"] = frozenset((hashlib.sha256(book.files[path]).hexdigest(),) for kind, path in book.part.links.values() if kind == "vbaProject")
    outside = (target for part in linked(book, book.part, "externalLink") for kind, target in part.links.values() if kind == "externalLinkPath")
    found["other files"] = frozenset((target,) for target in outside)
    said_of_it = ET.fromstring(book.files.get("docProps/core.xml", b"<none/>"))
    found["properties"] = frozenset((local(p.tag), p.text) for p in said_of_it if p.text and local(p.tag) in ("title", "subject", "creator", "keywords", "description", "category"))
    names = under(book.part.root, "definedName")
    found["names"] = frozenset((n.attrib["name"], (n.text or "").replace("'", "")) for n in names if not n.get("hidden"))
    return found


@dataclass(frozen=True, slots=True)
class Outcome:
    feature: str
    had: int
    lost: tuple[Fact, ...]


def compare(before: Path, after: Path) -> tuple[Outcome, ...]:
    """Only the features the first file has."""
    had, has = facts(read(before)), facts(read(after))
    return tuple(Outcome(name, len(old), tuple(sorted(old - has[name]))) for name, old in had.items() if old)


# Elements whose absence needs no person to look. The first lines say nothing to
# a reader of the workbook: caches, counters, versions and hints that another
# element repeats. The last line is compared above by what it says.
NEEDS_NO_LOOK = frozenset({
    "calcChain", "dimension", "fileVersion", "revisionPtr", "absPath", "AlternateContent", "Choice", "Fallback", "phoneticPr",
    "family", "charset", "sst", "numFmts", "colors", "mruColors", "extLst", "ext", "fillRect", "effectLst",
    "bgColor", "formula", "calculatedColumnFormula", "totalsRowFormula", "iconFilter", "chartsheet", *SHAPE_EFFECTS,
})


def gone(before: Path, after: Path) -> tuple[str, ...]:
    """Kinds of element that the first file has and the second has none of.

    It tells of a feature that nothing above looks at. An element that is only
    written under another name is here too, so a person has to look.
    """
    first, second = ({local(node.tag) for name, body in read(path).files.items() if name.startswith("xl/") and name.endswith(".xml") and "/theme/" not in name for node in ET.fromstring(body).iter()} for path in (before, after))
    return tuple(sorted(first - second - NEEDS_NO_LOOK))


def says(path: Path, cell: str, value: str) -> bool:
    book = read(path)
    return any((cell, value) in values(book, sheet) for sheet in book.sheets)


if __name__ == "__main__":
    arguments = argparse.ArgumentParser(description="Say what an Excel file still has after an editor saved it.")
    arguments.add_argument("--nothing-lost", action="store_true")
    arguments.add_argument("before", type=Path)
    arguments.add_argument("after", type=Path)
    arguments.add_argument("edit", nargs="?")
    asked = arguments.parse_args()
    outcomes = compare(asked.before, asked.after)
    for outcome in outcomes:
        print(f"{outcome.feature}: kept {outcome.had - len(outcome.lost)} of {outcome.had}")
        for fact in outcome.lost:
            print("   lost", " | ".join(fact)[:200])
    if missing := gone(asked.before, asked.after):
        print("no longer in the file:", ", ".join(missing))
    if asked.edit is not None:
        cell, _, value = asked.edit.partition("=")
        if not says(asked.after, cell, value):
            sys.exit(f"the edit {cell}={value} is not in the saved file")
    if asked.nothing_lost and any(outcome.lost for outcome in outcomes):
        sys.exit("the saved file lost something")
