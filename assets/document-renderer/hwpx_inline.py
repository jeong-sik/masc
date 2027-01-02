"""Project draft runs onto files just produced by the pinned HWPX editor.

Read only its first section and its style dictionary. Never apply this edit to
an uploaded HWPX. Positions belong to the scaffold, not to matching words.
"""

from dataclasses import dataclass
from itertools import count
import re
from typing import Iterator
import unicodedata
from xml.dom import minidom as xml
import zipfile

from word_reference import LINK


@dataclass(frozen=True, slots=True)
class Link:
    command: str


@dataclass(frozen=True, slots=True)
class Run:
    text: str
    bold: bool
    italic: bool
    link: Link | None


@dataclass(frozen=True, slots=True)
class Target:
    block: int
    cell: tuple[int, int] | None
    runs: tuple[Run, ...]


def parse_run(value: object, links: tuple[Link, ...]) -> Run:
    match value:
        case {"text": str(text), "bold": bool(bold), "italic": bool(italic), "link": link} if text:
            if link is None:
                return Run(text, bold, italic, None)
            if type(link) is int and 0 <= link < len(links):
                return Run(text, bold, italic, links[link])
    raise ValueError("invalid HWPX text run")


def prepare(scaffold: dict[str, object]) -> tuple[dict[str, object], tuple[str, ...], tuple[Target, ...]]:
    """Give rhwp plain text derived from the runs, with no second text source."""
    targets: list[Target] = []

    def text(value: object, index: int, cell: tuple[int, int] | None = None) -> str:
        if isinstance(value, str):
            return value
        match value:
            case {"runs": list(items), "links": list(urls)} if items:
                links = tuple(Link(web_command(url)) for url in urls)
                runs = tuple(parse_run(run, links) for run in items)
            case _:
                raise ValueError("expected HWPX text or a nonempty list of runs")
        targets.append(Target(index, cell, runs))
        return "".join(run.text for run in runs)

    title = scaffold.get("title", "")
    # XML 1.0 Char. Reject invalid controls before trimming: Python treats
    # some of them as whitespace while the editor leaves them in the title.
    if not isinstance(title, str) or re.search(r"[\x00-\x08\x0b\x0c\x0e-\x1f\ud800-\udfff\ufffe\uffff]", title):
        raise ValueError("invalid HWPX title")
    raw = scaffold.get("blocks")
    if not isinstance(raw, list) or not raw:
        raise ValueError("missing HWPX blocks")
    blocks: list[dict[str, object]] = []
    kinds: list[str] = []
    for index, block in enumerate(raw):
        match block:
            case {"type": "table", "rows": list(rows)}:
                kinds.append("table")
                cells: list[list[str]] = []
                for r, row in enumerate(rows):
                    if not isinstance(row, list):
                        raise ValueError("invalid HWPX table row")
                    cells.append([text(item, index, (r, c)) for c, item in enumerate(row)])
                blocks.append({**block, "rows": cells})
            case {"type": ("heading" | "paragraph") as kind, "text": value}:
                kinds.append(kind)
                blocks.append({**block, "text": text(value, index)})
            case _:
                raise ValueError("invalid HWPX draft block")
    return {**scaffold, "title": title.strip(), "blocks": blocks}, tuple(kinds), tuple(targets)


def children(parent: xml.Element, name: str) -> list[xml.Element]:
    return [n for n in parent.childNodes if isinstance(n, xml.Element) and n.tagName == name]


def only(elements: list[xml.Element], name: str) -> xml.Element:
    if len(elements) != 1:
        raise ValueError(f"expected one HWPX {name}")
    return elements[0]


def child(parent: xml.Element, name: str) -> xml.Element:
    return only(children(parent, name), name)


def clone(node: xml.Element, *, deep: bool) -> xml.Element:
    copied = node.cloneNode(deep)
    if not isinstance(copied, xml.Element):
        raise ValueError("expected an HWPX element")
    return copied


class Faces:
    """Share a derived character shape without changing the original."""

    def __init__(self, header: xml.Document) -> None:
        self.header = header
        self.table = only(list(header.getElementsByTagName("hh:charProperties")), "character table")
        entries = children(self.table, "hh:charPr")
        self.base = {entry.getAttribute("id"): entry for entry in entries}
        if not entries or len(entries) != len(self.base):
            raise ValueError("missing or duplicate HWPX character styles")
        self.ids = count(1 + max(int(key) for key in self.base))
        self.variants: dict[tuple[str, bool, bool, bool], str] = {}

    def reference(self, original: str, run: Run) -> str:
        base = self.base.get(original)
        if base is None:
            raise ValueError("missing HWPX base character style")
        bold = run.bold and not children(base, "hh:bold")
        italic = run.italic and not children(base, "hh:italic")
        link = run.link is not None
        if not (bold or italic or link):
            return original
        key = original, bold, italic, link
        if key not in self.variants:
            shape = clone(base, deep=True)
            style_id = str(next(self.ids))
            shape.setAttribute("id", style_id)
            underline = child(shape, "hh:underline")
            if bold:
                shape.insertBefore(self.header.createElement("hh:bold"), underline)
            if italic:
                before = children(shape, "hh:bold") or [underline]
                shape.insertBefore(self.header.createElement("hh:italic"), before[0])
            if link:
                underline.setAttribute("type", "BOTTOM")
                for colored, name in ((shape, "textColor"), (underline, "color")):
                    colored.setAttribute(name, f"#{LINK}")
            self.table.appendChild(shape)
            self.variants[key] = style_id
            self.table.setAttribute("itemCnt", str(len(self.base) + len(self.variants)))
        return self.variants[key]


def web_command(url: object) -> str:
    # Match rhwp's web_command grammar. The XML writer separately escapes
    # the text node. Never feed an arbitrary string to a HWP command field.
    if not isinstance(url, str):
        raise ValueError("expected HWPX web address")
    scheme, _, tail = url.partition("://")
    authority = re.split(r"[/#?]", tail, maxsplit=1)[0]
    if (
        scheme.lower() not in ("https", "http") or not authority or authority.startswith(":")
        or "@" in authority
        or any(c.isspace() or unicodedata.category(c) == "Cc" or c == "\\" for c in url)
    ):
        raise ValueError("invalid HWPX web target")
    command = "".join(("\\" + c) if c in ":;#" else c for c in url) + ";1;0;0;"
    # HWP stores the command length in an unsigned 16-bit field in UTF-16 units.
    if len(command.encode("utf-16-le")) // 2 > 0xFFFF:
        raise ValueError("HWPX web target is too long")
    return command


def field(doc: xml.Document, number: int, link: Link | None) -> xml.Element:
    control = doc.createElement("hp:ctrl")
    if link is None:
        end = doc.createElement("hp:fieldEnd")
        end.setAttribute("beginIDRef", str(number))
        control.appendChild(end)
    else:
        begin = doc.createElement("hp:fieldBegin")
        for name, value in (("id", str(number)), ("type", "HYPERLINK"), ("name", ""), ("editable", "0")):
            begin.setAttribute(name, value)
        parameters = doc.createElement("hp:parameters")
        command = doc.createElement("hp:stringParam")
        command.setAttribute("name", "Command")
        command.appendChild(doc.createTextNode(link.command))
        parameters.appendChild(command)
        begin.appendChild(parameters)
        control.appendChild(begin)
    return control


def displayed(node: xml.Node) -> str:
    if isinstance(node, xml.Text):
        return node.data
    if isinstance(node, xml.Element):
        if node.tagName == "hp:tab":
            return "\t"
        if node.tagName == "hp:lineBreak":
            return "\n"
        if node.tagName == "hp:fwSpace":
            return "\u2007"
        if node.tagName == "hp:nbSpace":
            return "\u00a0"
        if node.tagName == "hp:hypen":
            return "\u00ad"
    raise ValueError("unexpected HWPX text control")


def apply_runs(doc: xml.Document, paragraph: xml.Element, runs: tuple[Run, ...],
               faces: Faces, ids: Iterator[int]) -> None:
    index = offset = 0
    link_id: int | None = None
    # Appending preserves the order of controls and layout nodes without
    # looking up the insertion point for every new text fragment.
    updated = clone(paragraph, deep=False)
    for original in paragraph.childNodes:
        if not isinstance(original, xml.Element) or original.tagName != "hp:run" or not children(original, "hp:t"):
            updated.appendChild(original.cloneNode(True))
            continue
        base = original.getAttribute("charPrIDRef")
        for child_node in list(original.childNodes):
            if not isinstance(child_node, xml.Element):
                continue
            if child_node.tagName != "hp:t" or not child_node.childNodes:
                # Retain section properties, pictures and other controls in
                # their original order, even when they share a run with text.
                extra = clone(original, deep=False)
                extra.appendChild(clone(child_node, deep=True))
                updated.appendChild(extra)
                continue
            for token in child_node.childNodes:
                text = displayed(token)
                cursor = 0
                while cursor < len(text):
                    if index >= len(runs):
                        raise ValueError("extra text in HWPX paragraph")
                    part = runs[index]
                    size = min(len(part.text) - offset, len(text) - cursor)
                    chunk = text[cursor:cursor + size]
                    if chunk != part.text[offset:offset + size]:
                        raise ValueError("HWPX text and draft disagree")
                    new = clone(original, deep=False)
                    new.setAttribute("charPrIDRef", faces.reference(base, part))
                    if part.link is not None and link_id is None:
                        link_id = next(ids)
                        new.appendChild(field(doc, link_id, part.link))
                    content = clone(child_node, deep=False)
                    if isinstance(token, xml.Text):
                        content.appendChild(doc.createTextNode(chunk))
                    else:
                        content.appendChild(token.cloneNode(True))
                    new.appendChild(content)
                    cursor += size
                    offset += size
                    if offset == len(part.text):
                        index += 1
                        offset = 0
                        if link_id is not None and (index == len(runs) or runs[index].link is not part.link):
                            new.appendChild(field(doc, link_id, None))
                            link_id = None
                    updated.appendChild(new)
    if index != len(runs):
        raise ValueError("missing text in HWPX paragraph")
    paragraph.parentNode.replaceChild(updated, paragraph)


def table_cells(paragraph: xml.Element) -> dict[tuple[int, int], xml.Element]:
    table = only([t for r in children(paragraph, "hp:run") for t in children(r, "hp:tbl")], "table")
    cells: dict[tuple[int, int], xml.Element] = {}
    for row in children(table, "hp:tr"):
        for cell in children(row, "hp:tc"):
            address = child(cell, "hp:cellAddr")
            key = int(address.getAttribute("rowAddr")), int(address.getAttribute("colAddr"))
            if key in cells:
                raise ValueError("duplicate HWPX cell")
            cells[key] = child(child(cell, "hp:subList"), "hp:p")
    return cells


HEADER = "Contents/header.xml"
SECTION = "Contents/section0.xml"


OUTLINE_LEVELS = 10
NO_CHARACTER_STYLE = str(0xFFFFFFFF)


def replace_parts(source: str, destination: str, changed: dict[str, bytes]) -> None:
    with zipfile.ZipFile(source) as archive, zipfile.ZipFile(destination, "w") as output:
        for entry in archive.infolist():
            data = changed.get(entry.filename)
            output.writestr(entry, archive.read(entry) if data is None else data)


def write_unnumbered(source: str, destination: str) -> None:
    """Keep the outline level of each heading, without a number in front of it.

    The scaffold names no numbering, and an editor then counts the headings by
    its own default. Give the section a numbering whose levels print nothing.
    """
    with zipfile.ZipFile(source) as archive, xml.parseString(archive.read(HEADER)) as header, \
            xml.parseString(archive.read(SECTION)) as section:
        if header.getElementsByTagName("hh:numberings"):
            raise ValueError("the scaffold already numbers its headings")
        numbering = header.createElement("hh:numbering")
        numbering.setAttribute("id", "1")
        numbering.setAttribute("start", "0")
        for level in range(1, OUTLINE_LEVELS + 1):
            head = header.createElement("hh:paraHead")
            for name, value in (
                ("start", "1"), ("level", str(level)), ("align", "LEFT"), ("useInstWidth", "1"),
                ("autoIndent", "1"), ("widthAdjust", "0"), ("textOffsetType", "PERCENT"),
                ("textOffset", "0"), ("numFormat", "DIGIT"), ("charPrIDRef", NO_CHARACTER_STYLE),
                ("checkable", "0"),
            ):
                head.setAttribute(name, value)
            numbering.appendChild(head)
        numberings = header.createElement("hh:numberings")
        numberings.setAttribute("itemCnt", "1")
        numberings.appendChild(numbering)
        paragraphs = only(list(header.getElementsByTagName("hh:paraProperties")), "paragraph table")
        if paragraphs.parentNode is None:
            raise ValueError("the scaffold's paragraph table has no place")
        paragraphs.parentNode.insertBefore(numberings, paragraphs)
        only(list(section.getElementsByTagName("hp:secPr")), "section").setAttribute("outlineShapeIDRef", "1")
        changed = {HEADER: header.toxml(encoding="utf-8"), SECTION: section.toxml(encoding="utf-8")}
    replace_parts(source, destination, changed)


def write(source: str, destination: str, positions: tuple[int, ...], targets: tuple[Target, ...]) -> None:
    with zipfile.ZipFile(source) as archive, xml.parseString(archive.read(HEADER)) as header, \
            xml.parseString(archive.read(SECTION)) as section:
        faces = Faces(header)
        fields = section.getElementsByTagName("hp:fieldBegin")
        ids = count(1 + max((int(n.getAttribute("id")) for n in fields), default=0))
        paragraphs = children(section.documentElement, "hp:p")
        tables: dict[int, dict[tuple[int, int], xml.Element]] = {}
        for target in targets:
            position = positions[target.block]
            if position >= len(paragraphs):
                raise ValueError("missing HWPX block after picture insertion")
            paragraph = paragraphs[position]
            if target.cell is not None:
                if position not in tables:
                    tables[position] = table_cells(paragraph)
                if target.cell not in tables[position]:
                    raise ValueError("missing HWPX table cell")
                paragraph = tables[position][target.cell]
            apply_runs(section, paragraph, target.runs, faces, ids)
        changed = {HEADER: header.toxml(encoding="utf-8"), SECTION: section.toxml(encoding="utf-8")}
    replace_parts(source, destination, changed)
