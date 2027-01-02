"""Make the slides whose layouts, letters and colors pandoc gives a PowerPoint file.

Run once while the image is built, and dressed in the title and the color of
each document that is exported. pandoc picks a layout by its name and finds the
places in it by their type and number, so those are pandoc's own.
"""

from dataclasses import dataclass
import io
import re
import subprocess
import sys
from xml.sax.saxutils import escape
import zipfile

from page_color import Color

A = "http://schemas.openxmlformats.org/drawingml/2006/main"
P = "http://schemas.openxmlformats.org/presentationml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
DECLARATION = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'

FONT, CODE_FONT = "맑은 고딕", "Consolas"
ACCENT = Color(0x1D, 0x4F, 0x91)
INK, MUTED, LINE, LINK = "1F2937", "475569", "D5DCE5", "1D4ED8"
MORE_ACCENTS = ("2A78D6", "1BAF7A", "EDA100", "4A3AA7")
# How much of the accent is in a fill.
HEAD_SHARE, BAND_SHARE = 0.12, 0.04
LONGEST_FOOTER_TITLE = 60
EMU = 12700  # in a point


@dataclass(frozen=True, slots=True)
class Box:
    """A place on a slide of 720 by 405 points, and the size of its letters."""

    left: int
    top: int
    width: int
    height: int
    letters: int
    gap: int = 0  # in front of each paragraph


SLIDE_WIDTH, SLIDE_HEIGHT = 720, 405
HEADING = Box(36, 14, 648, 62, 24)
BODY = Box(36, 88, 648, 272, 16, 6)
BESIDE = Box(36, 88, 240, 272, 14, 6)  # the words to the left of a picture or a narrow table
SHOWN = Box(290, 88, 394, 272, 14, 6)
ABOVE = Box(36, 80, 648, 54, 14, 3)  # the words over a table
UNDER = Box(36, 138, 648, 222, 16, 6)
COVER = Box(54, 78, 612, 140, 36)
COVER_WORDS = Box(54, 230, 612, 110, 16, 4)
PART = Box(36, 110, 648, 110, 32)
PART_WORDS = Box(36, 228, 648, 80, 16, 4)
FOOT = Box(36, 374, 560, 20, 9)
NUMBER = Box(604, 374, 80, 20, 9)
TABLE_LETTERS = 11
INDENT = 27  # for each level of a list, as far as pandoc hangs a number
BOX_SIDE, BOX_TOP = 7.2, 3.6  # what PowerPoint keeps free inside a box


def solid(color: str) -> str:
    return f'<a:solidFill><a:srgbClr val="{color}"/></a:solidFill>'


def scheme(name: str) -> str:
    return f'<a:solidFill><a:schemeClr val="{name}"/></a:solidFill>'


def place(box: Box) -> str:
    return (
        f'<a:xfrm><a:off x="{box.left * EMU}" y="{box.top * EMU}"/><a:ext cx="{box.width * EMU}" cy="{box.height * EMU}"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
    )


def level(number: int, box: Box, color: str, *, bold: bool = False, mark: bool = False) -> str:
    """How a paragraph of this level looks. A mark hangs in front of its lines."""
    letters = box.letters if number == 1 else max(box.letters - 2, 11)
    hang = INDENT * EMU if mark else 0
    return (
        f'<a:lvl{number}pPr marL="{hang * number}" indent="{-hang}" algn="l" defTabSz="{72 * EMU // 2}" rtl="0" eaLnBrk="1" latinLnBrk="0" hangingPunct="1">'
        f'<a:spcBef><a:spcPts val="{box.gap * 100}"/></a:spcBef>'
        + ('<a:buClr><a:schemeClr val="accent1"/></a:buClr><a:buFont typeface="Arial"/><a:buChar char="•"/>' if mark else "<a:buNone/>")
        + f'<a:defRPr sz="{letters * 100}" b="{int(bold)}" kern="1200">{scheme(color)}'
        '<a:latin typeface="+mn-lt"/><a:ea typeface="+mn-ea"/><a:cs typeface="+mn-cs"/></a:defRPr>'
        f"</a:lvl{number}pPr>"
    )


def levels(box: Box, color: str, *, mark: bool = False) -> str:
    return "".join(level(number, box, color, mark=mark) for number in range(1, 10))


def holder(number: int, name: str, kind: str, box: Box | None, look: str = "", anchor: str = "") -> str:
    """A place that a slide fills. Without a box it stands where the master has it."""
    anchored = f' anchor="{anchor}"' if anchor else ""
    return (
        f'<p:sp><p:nvSpPr><p:cNvPr id="{number}" name="{name}"/><p:cNvSpPr><a:spLocks noGrp="1"/></p:cNvSpPr>'
        f"<p:nvPr><p:ph {kind}/></p:nvPr></p:nvSpPr><p:spPr>{place(box) if box else ''}</p:spPr>"
        f"<p:txBody><a:bodyPr{anchored}><a:normAutofit/></a:bodyPr><a:lstStyle>{look}</a:lstStyle>"
        '<a:p><a:endParaRPr lang="ko-KR"/></a:p></p:txBody></p:sp>'
    )


def bar(number: int, box: tuple[int, int, int, int]) -> str:
    return (
        f'<p:sp><p:nvSpPr><p:cNvPr id="{number}" name="Accent {number}"/><p:cNvSpPr/><p:nvPr userDrawn="1"/></p:nvSpPr>'
        f"<p:spPr>{place(Box(*box, 0))}{scheme('accent2')}<a:ln><a:noFill/></a:ln></p:spPr>"
        '<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="ko-KR"/></a:p></p:txBody></p:sp>'
    )


def said(number: int, name: str, box: Box, align: str, inside: str) -> str:
    """Words that every slide shows and no slide can change."""
    return (
        f'<p:sp><p:nvSpPr><p:cNvPr id="{number}" name="{name}"/><p:cNvSpPr txBox="1"/><p:nvPr userDrawn="1"/></p:nvSpPr>'
        f'<p:spPr>{place(box)}<a:noFill/></p:spPr><p:txBody><a:bodyPr wrap="square" anchor="ctr"/><a:lstStyle/>'
        f'<a:p><a:pPr marL="0" indent="0" algn="{align}"/>{inside}</a:p></p:txBody></p:sp>'
    )


def drawn(shapes: str, background: str = "") -> str:
    return (
        f'{background}<p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        '<p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>'
        f"{shapes}</p:spTree>"
    )


def layout(name: str, kind: str, shapes: str, *, background: str = "", alone: bool = False) -> bytes:
    """[alone] leaves out what the master draws on every slide."""
    hidden = ' showMasterSp="0"' if alone else ""
    return (
        f'{DECLARATION}<p:sldLayout xmlns:a="{A}" xmlns:r="{R}" xmlns:p="{P}" type="{kind}" preserve="1"{hidden}>'
        f'<p:cSld name="{name}">{drawn(shapes, background)}</p:cSld>'
        "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"
    ).encode()


TITLE_KIND = 'type="title"'


def layouts(accent: Color) -> dict[str, bytes]:
    """The layouts that pandoc picks from, by the part of the file each is kept in."""
    filled = accent.readable_on_paper()  # white on it reads as well as it does on white
    ink, background = ("bg1", f"<p:bg><p:bgPr>{scheme('accent2')}<a:effectLst/></p:bgPr></p:bg>") if filled else ("tx1", "")
    title = holder(2, "Title 1", TITLE_KIND, None)
    return {
        f"ppt/slideLayouts/slideLayout{number}.xml": part
        for number, part in (
            (1, layout(
                "Title Slide", "title",
                ("" if filled else bar(4, (0, 0, 16, SLIDE_HEIGHT)))
                + holder(2, "Title 1", 'type="ctrTitle"', COVER, level(1, COVER, ink, bold=True), "b")
                + holder(3, "Subtitle 2", 'type="subTitle" idx="1"', COVER_WORDS, levels(COVER_WORDS, ink)),
                background=background, alone=True,
            )),
            (2, layout("Title and Content", "obj", title + holder(3, "Content Placeholder 2", 'idx="1"', None))),
            (3, layout(
                "Section Header", "secHead",
                holder(2, "Title 1", TITLE_KIND, PART, level(1, PART, "tx1", bold=True), "b")
                + holder(3, "Text Placeholder 2", 'type="body" idx="1"', PART_WORDS, levels(PART_WORDS, "tx2")),
            )),
            (4, layout(
                "Two Content", "twoObj",
                title + holder(3, "Content Placeholder 2", 'sz="half" idx="1"', BESIDE, levels(BESIDE, "tx1", mark=True))
                + holder(4, "Content Placeholder 3", 'sz="half" idx="2"', SHOWN, levels(SHOWN, "tx1", mark=True)),
            )),
            (8, layout(
                "Content with Caption", "objTx",
                title + holder(3, "Content Placeholder 2", 'idx="1"', UNDER)
                + holder(4, "Text Placeholder 3", 'type="body" sz="half" idx="2"', ABOVE, levels(ABOVE, "tx2", mark=True)),
            )),
        )
    }


def master(title: str) -> tuple[str, str]:
    """What the master draws, and how it writes titles, bodies and everything else."""
    named = title if len(title) <= LONGEST_FOOTER_TITLE else title[: LONGEST_FOOTER_TITLE - 1].rstrip() + "…"
    small = f'lang="ko-KR" sz="{FOOT.letters * 100}"'
    shapes = (
        bar(7, (HEADING.left + 7, 0, 56, 5))
        + holder(2, "Title Placeholder 1", TITLE_KIND, HEADING, "", "b")
        + holder(3, "Text Placeholder 2", 'type="body" idx="1"', BODY)
        + said(8, "Document", FOOT, "l", f"<a:r><a:rPr {small}>{scheme('tx2')}</a:rPr><a:t>{escape(named)}</a:t></a:r>" if named else "")
        + said(9, "Number", NUMBER, "r", (
            f'<a:fld id="{{C5EF2332-01BF-834F-8236-50238282D533}}" type="slidenum"><a:rPr {small}>{scheme("tx2")}</a:rPr><a:t>‹#›</a:t></a:fld>'
        ))
    )
    # pandoc hangs a number behind the margin that its level has here, and so far only where no indent is given.
    other = "".join(
        f'<a:lvl{number}pPr marL="{INDENT * EMU * (number - 1)}"><a:defRPr sz="{TABLE_LETTERS * 100}">{scheme("tx1")}</a:defRPr></a:lvl{number}pPr>'
        for number in range(1, 10)
    )
    looks = (
        f"<p:titleStyle>{level(1, HEADING, 'tx1', bold=True)}</p:titleStyle>"
        f"<p:bodyStyle>{levels(BODY, 'tx1', mark=True)}</p:bodyStyle>"
        f"<p:otherStyle>{other}</p:otherStyle>"
    )
    return drawn(shapes, '<p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg>'), looks


def edge(side: str, color: str, eighths: int) -> str:
    return f'<a:{side}><a:ln w="{eighths * EMU // 8}" cmpd="sng">{color}</a:ln></a:{side}>'


# pandoc gives each table the style of this name, which is one of PowerPoint's own.
TABLE_STYLE = "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}"


def table_styles(accent: Color) -> bytes:
    def part(name: str, fill: str = "", borders: str = "", bold: bool = False) -> str:
        weight = ' b="on"' if bold else ""
        return (
            f'<a:{name}><a:tcTxStyle{weight}><a:fontRef idx="minor"><a:prstClr val="black"/></a:fontRef><a:schemeClr val="dk1"/></a:tcTxStyle>'
            f"<a:tcStyle><a:tcBdr>{borders}</a:tcBdr>{fill}</a:tcStyle></a:{name}>"
        )

    def filled(share: float) -> str:
        return f"<a:fill>{solid(accent.tint(share))}</a:fill>"

    line = solid(LINE)
    return (
        f'{DECLARATION}<a:tblStyleLst xmlns:a="{A}" def="{TABLE_STYLE}"><a:tblStyle styleId="{TABLE_STYLE}" styleName="masc">'
        + part("wholeTbl", borders=edge("top", line, 6) + edge("bottom", solid(MUTED), 8) + edge("insideH", line, 6))
        + part("band2H", filled(BAND_SHARE))
        + part("lastRow", borders=edge("top", solid(MUTED), 8), bold=True)
        + part("firstRow", filled(HEAD_SHARE), edge("bottom", solid(accent.code), 12), bold=True)
        + "</a:tblStyle></a:tblStyleLst>"
    ).encode()


def theme(accent: Color) -> tuple[str, str]:
    strong = accent.code if accent.readable_on_paper() else INK
    colors = "".join(
        f'<a:{name}><a:srgbClr val="{color}"/></a:{name}>'
        for name, color in (
            ("dk1", INK), ("lt1", "FFFFFF"), ("dk2", MUTED), ("lt2", accent.tint(BAND_SHARE)), ("accent1", strong), ("accent2", accent.code),
            *((f"accent{number}", color) for number, color in enumerate(MORE_ACCENTS, 3)), ("hlink", LINK), ("folHlink", LINK),
        )
    )
    face = f'<a:latin typeface="{FONT}"/><a:ea typeface="{FONT}"/><a:cs typeface=""/>'
    return (
        f'<a:clrScheme name="masc">{colors}</a:clrScheme>',
        f'<a:fontScheme name="masc"><a:majorFont>{face}</a:majorFont><a:minorFont>{face}</a:minorFont></a:fontScheme>',
    )


def with_element(part: bytes, name: str, new: str) -> bytes:
    """[part] with its one element of this name replaced."""
    text, count = re.subn(rf"<{name}[ >].*?</{name}>", lambda _: new, part.decode(), flags=re.DOTALL)
    if count != 1:
        raise ValueError(f"expected one {name}, found {count}")
    return text.encode()


def dressed(base: bytes, title: str = "", accent: Color = ACCENT) -> bytes:
    """The slides of pandoc, or those that this made of them, for a document of this title and color."""
    drawing, looks = master(title)
    colors, fonts = theme(accent)
    made = layouts(accent)
    left = {"ppt/slideMasters/slideMaster1.xml", "ppt/theme/theme1.xml", "ppt/presentation.xml", "ppt/tableStyles.xml", *made}
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(base)) as old, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as new:
        for entry in old.namelist():
            part = old.read(entry)
            left.discard(entry)
            match entry:
                case "ppt/slideMasters/slideMaster1.xml":
                    part = with_element(with_element(part, "p:cSld", f"<p:cSld>{drawing}</p:cSld>"), "p:txStyles", f"<p:txStyles>{looks}</p:txStyles>")
                case "ppt/theme/theme1.xml":
                    part = with_element(with_element(part, "a:clrScheme", colors), "a:fontScheme", fonts)
                case "ppt/presentation.xml":
                    # A table has the letters of the file, and pandoc names no size in it.
                    words = levels(Box(0, 0, 0, 0, TABLE_LETTERS), "tx1")
                    part = with_element(part, "p:defaultTextStyle", f"<p:defaultTextStyle>{words}</p:defaultTextStyle>")
                case "ppt/tableStyles.xml":
                    part = table_styles(accent)
                case _:
                    part = made.get(entry, part)
            new.writestr(entry, part)
    if left:
        raise ValueError(f"the slides lack {', '.join(sorted(left))}")
    return out.getvalue()


if __name__ == "__main__":
    default = subprocess.run(["pandoc", "--print-default-data-file", "reference.pptx"], check=True, stdout=subprocess.PIPE).stdout
    with open(sys.argv[1], "wb") as out:
        out.write(dressed(default))
