"""Make the document whose styles, paper and page numbers pandoc gives a Word file.

Run once while the image is built, and dressed in the title and the color of
each document that is exported. pandoc looks a style up by its identifier, so
the names below are pandoc's own.
"""

import io
import subprocess
import sys
from xml.sax.saxutils import escape
import zipfile

W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
DECLARATION = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'

INK = "1F2937"
MUTED = "64748B"
LINE = "CBD5E1"
HEAD_LINE = "94A3B8"

Color = tuple[int, int, int]  # red, green and blue, each to 255
ACCENT: Color = (0x1D, 0x4F, 0x91)
WHITE = 255
# How much of the accent is in a fill, and the rest is the white of the paper.
HEAD_SHARE, QUOTE_SHARE, BAND_SHARE = 0.10, 0.05, 0.03
# WCAG AA asks for this much of letters of any size.
READABLE = 4.5
LONGEST_FOOTER_TITLE = 48
FONTS = '<w:rFonts w:ascii="맑은 고딕" w:hAnsi="맑은 고딕" w:eastAsia="맑은 고딕" w:cs="Arial"/>'
CODE_FONTS = '<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:eastAsia="맑은 고딕" w:cs="Consolas"/>'

# Lengths are twentieths of a point, and font sizes are half points.
A4 = '<w:pgSz w:w="11906" w:h="16838"/>'
MARGINS = '<w:pgMar w:top="1361" w:right="1304" w:bottom="1247" w:left="1304" w:header="709" w:footer="624" w:gutter="0"/>'
BODY_SIZE, TABLE_SIZE, NOTE_SIZE, CODE_SIZE = 21, 19, 18, 18


def paragraph(name: str, title: str, layout: str = "", letters: str = "", base: str = "Normal", then: str = "") -> str:
    after = f'<w:next w:val="{then}"/>' if then else ""
    return (
        f'<w:style w:type="paragraph" w:styleId="{name}"><w:name w:val="{title}"/><w:basedOn w:val="{base}"/>{after}'
        f"<w:qFormat/><w:pPr>{layout}</w:pPr><w:rPr>{letters}</w:rPr></w:style>"
    )


def letters(name: str, title: str, look: str) -> str:
    return (
        f'<w:style w:type="character" w:styleId="{name}"><w:name w:val="{title}"/>'
        f'<w:basedOn w:val="DefaultParagraphFont"/><w:rPr>{look}</w:rPr></w:style>'
    )


def size(half_points: int) -> str:
    return f'<w:sz w:val="{half_points}"/><w:szCs w:val="{half_points}"/>'


def ink(color: str) -> str:
    return f'<w:color w:val="{color}"/>'


def code(color: Color) -> str:
    return "".join(f"{part:02X}" for part in color)


def tint(color: Color, share: float) -> str:
    red, green, blue = (round(WHITE + (part - WHITE) * share) for part in color)
    return code((red, green, blue))


def contrast_on_paper(color: Color) -> float:
    """WCAG 2.2, against white."""
    linear = [part / 12.92 if part <= 0.04045 else ((part + 0.055) / 1.055) ** 2.4 for part in (value / WHITE for value in color)]
    return 1.05 / (0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2] + 0.05)


def space(before: int, after: int, line: int | None = None) -> str:
    height = f' w:line="{line}" w:lineRule="auto"' if line else ""
    return f'<w:spacing w:before="{before}" w:after="{after}"{height}/>'


def edge(side: str, color: str, eighths: int = 4, gap: int = 0) -> str:
    return f'<w:{side} w:val="single" w:sz="{eighths}" w:space="{gap}" w:color="{color}"/>'


def fill(color: str) -> str:
    return f'<w:shd w:val="clear" w:color="auto" w:fill="{color}"/>'


def heading(level: int, half_points: int, color: str, before: int, after: int, border: str = "") -> str:
    layout = f'<w:keepNext/><w:keepLines/>{border}{space(before, after, 288)}<w:outlineLvl w:val="{level - 1}"/>'
    return paragraph(f"Heading{level}", f"heading {level}", layout, f"<w:b/><w:bCs/>{ink(color)}{size(half_points)}", then="BodyText")


KEEP = "<w:keepNext/>"


def styles(accent: Color = ACCENT) -> str:
    """Every style of the document. An accent too light to read on paper still draws its lines."""
    line, band = code(accent), tint(accent, BAND_SHARE)
    words = line if contrast_on_paper(accent) >= READABLE else INK
    return "".join((
        f'<w:docDefaults><w:rPrDefault><w:rPr>{FONTS}{ink(INK)}{size(BODY_SIZE)}'
        '<w:lang w:val="en-US" w:eastAsia="ko-KR" w:bidi="ar-SA"/></w:rPr></w:rPrDefault>'
        f"<w:pPrDefault><w:pPr>{space(0, 140, 324)}</w:pPr></w:pPrDefault></w:docDefaults>",
        '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>',
        '<w:style w:type="character" w:default="1" w:styleId="DefaultParagraphFont">'
        '<w:name w:val="Default Paragraph Font"/><w:uiPriority w:val="1"/><w:semiHidden/></w:style>',
        '<w:style w:type="numbering" w:default="1" w:styleId="NoList"><w:name w:val="No List"/><w:semiHidden/></w:style>',
        paragraph("BodyText", "Body Text"),
        paragraph("FirstParagraph", "First Paragraph", base="BodyText", then="BodyText"),
        paragraph("Compact", "Compact", space(20, 40, 300), base="BodyText"),
        paragraph("Title", "Title", f"{KEEP}<w:keepLines/>{space(0, 120, 276)}", f"<w:b/><w:bCs/>{ink(INK)}{size(48)}", then="BodyText"),
        paragraph("Subtitle", "Subtitle", f"{KEEP}{space(0, 200)}", f"{ink(MUTED)}{size(26)}", then="BodyText"),
        paragraph("Author", "Author", space(0, 40), ink(MUTED), then="BodyText"),
        paragraph("Date", "Date", space(0, 240), ink(MUTED), then="BodyText"),
        paragraph("Abstract", "Abstract", f'{space(120, 240)}<w:ind w:left="284" w:right="284"/>', size(20), then="BodyText"),
        heading(1, 36, INK, 400, 180, f"<w:pBdr>{edge('bottom', line, 12, 6)}</w:pBdr>"),
        heading(2, 28, words, 360, 120),
        heading(3, 24, INK, 280, 100),
        heading(4, 22, INK, 240, 80),
        heading(5, 21, MUTED, 200, 60),
        heading(6, 20, MUTED, 200, 60),
        paragraph("BlockText", "Block Text", f"<w:pBdr>{edge('left', line, 24, 10)}</w:pBdr>{fill(tint(accent, QUOTE_SHARE))}{space(80, 160)}"
                  '<w:ind w:left="284" w:right="142"/>', base="BodyText"),
        paragraph("SourceCode", "Source Code", "<w:pBdr>" + "".join(edge(side, LINE, 4, 6) for side in ("top", "left", "bottom", "right"))
                  + f'</w:pBdr>{fill(band)}<w:wordWrap w:val="0"/>{space(120, 200, 276)}<w:ind w:left="142" w:right="142"/>',
                  f"{CODE_FONTS}{size(CODE_SIZE)}"),
        paragraph("DefinitionTerm", "Definition Term", f"{KEEP}{space(120, 20)}", "<w:b/><w:bCs/>", then="Definition"),
        paragraph("Definition", "Definition", '<w:ind w:left="284"/>'),
        paragraph("FootnoteText", "footnote text", space(0, 40, 264), size(NOTE_SIZE)),
        paragraph("Caption", "caption", space(60, 160), f"{ink(MUTED)}{size(NOTE_SIZE)}"),
        paragraph("TableCaption", "Table Caption", f"{KEEP}{space(200, 80)}", "<w:b/><w:bCs/>", base="Caption"),
        paragraph("ImageCaption", "Image Caption", base="Caption"),
        # A Word table has no space of its own below it.
        paragraph("AfterTable", "After Table", space(200, 140), base="BodyText", then="BodyText"),
        paragraph("CompactAfterTable", "Compact After Table", space(200, 40, 300), base="Compact", then="Compact"),
        paragraph("Figure", "Figure", space(120, 60)),
        paragraph("CaptionedFigure", "Captioned Figure", KEEP, base="Figure"),
        paragraph("Footer", "footer", f'{space(0, 0)}<w:jc w:val="center"/>', f"{ink(MUTED)}{size(NOTE_SIZE)}"),
        letters("VerbatimChar", "Verbatim Char", f"{CODE_FONTS}{size(CODE_SIZE + 1)}{fill('EEF2F7')}"),
        letters("Hyperlink", "Hyperlink", f'{ink("1D4ED8")}<w:u w:val="single"/>'),
        letters("FootnoteReference", "footnote reference", '<w:vertAlign w:val="superscript"/>'),
        '<w:style w:type="table" w:default="1" w:styleId="TableNormal"><w:name w:val="Normal Table"/><w:semiHidden/>'
        '<w:tblPr><w:tblInd w:w="0" w:type="dxa"/><w:tblCellMar><w:top w:w="0" w:type="dxa"/><w:left w:w="108" w:type="dxa"/>'
        '<w:bottom w:w="0" w:type="dxa"/><w:right w:w="108" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>',
        '<w:style w:type="table" w:customStyle="1" w:styleId="Table"><w:name w:val="Table"/><w:basedOn w:val="TableNormal"/><w:qFormat/>'
        f"<w:rPr>{size(TABLE_SIZE)}</w:rPr>"
        '<w:tblPr><w:tblStyleRowBandSize w:val="1"/><w:tblBorders>'
        f"{edge('top', HEAD_LINE, 8)}{edge('bottom', HEAD_LINE, 8)}{edge('insideH', LINE)}{edge('insideV', LINE)}"
        '</w:tblBorders><w:tblCellMar><w:top w:w="50" w:type="dxa"/><w:left w:w="110" w:type="dxa"/>'
        '<w:bottom w:w="50" w:type="dxa"/><w:right w:w="110" w:type="dxa"/></w:tblCellMar></w:tblPr>'
        f'<w:tblStylePr w:type="firstRow"><w:rPr><w:b/><w:bCs/></w:rPr><w:tcPr><w:tcBorders>{edge("bottom", HEAD_LINE, 8)}</w:tcBorders>'
        f'{fill(tint(accent, HEAD_SHARE))}<w:vAlign w:val="center"/></w:tcPr></w:tblStylePr>'
        f'<w:tblStylePr w:type="lastRow"><w:rPr><w:b/><w:bCs/></w:rPr><w:tcPr><w:tcBorders>{edge("top", HEAD_LINE, 8)}</w:tcBorders>'
        f"{fill(band)}</w:tcPr></w:tblStylePr>"
        '<w:tblStylePr w:type="firstCol"><w:rPr><w:b/><w:bCs/></w:rPr></w:tblStylePr>'
        f'<w:tblStylePr w:type="band2Horz"><w:tcPr>{fill(band)}</w:tcPr></w:tblStylePr></w:style>',
    ))


def field(name: str) -> str:
    parts = ('<w:fldChar w:fldCharType="begin"/>', f'<w:instrText xml:space="preserve"> {name} </w:instrText>',
             '<w:fldChar w:fldCharType="separate"/>', "<w:t>1</w:t>", '<w:fldChar w:fldCharType="end"/>')
    return "".join(f"<w:r>{part}</w:r>" for part in parts)


def footer(title: str = "") -> str:
    """The name of the document and the number of each page."""
    named = title if len(title) <= LONGEST_FOOTER_TITLE else title[: LONGEST_FOOTER_TITLE - 1].rstrip() + "…"
    before = f'<w:r><w:t xml:space="preserve">{escape(named)}  ·  </w:t></w:r>' if named else ""
    return (
        f'{DECLARATION}<w:ftr xmlns:w="{W}"><w:p><w:pPr><w:pStyle w:val="Footer"/></w:pPr>{before}'
        f'{field("PAGE")}<w:r><w:t xml:space="preserve"> / </w:t></w:r>{field("NUMPAGES")}</w:p></w:ftr>'
    )


FOOTER_PART = "word/footer1.xml"
FOOTER_LINK = "rIdPageNumbers"
# Without this Word opens the file in the compatibility mode of Word 2007.
CURRENT_WORD = (
    '<w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat>'
)
DOCUMENT = (
    f'{DECLARATION}<w:document xmlns:w="{W}" xmlns:r="{R}"><w:body><w:p/><w:sectPr>'
    f'<w:footerReference w:type="default" r:id="{FOOTER_LINK}"/>{A4}{MARGINS}</w:sectPr></w:body></w:document>'
)


def styles_part(accent: Color) -> bytes:
    return f'{DECLARATION}<w:styles xmlns:w="{W}">{styles(accent)}</w:styles>'.encode()


def replace_once(text: str, old: str, new: str) -> str:
    if text.count(old) != 1:
        raise ValueError(f"pandoc's reference document has {text.count(old)} of {old}")
    return text.replace(old, new)


def reference(original: bytes) -> bytes:
    """pandoc's own reference document, with our styles, paper and page numbers."""
    made = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(original)) as old, zipfile.ZipFile(made, "w", zipfile.ZIP_DEFLATED) as new:
        for entry in old.namelist():
            part = old.read(entry)
            match entry:
                case "word/styles.xml":
                    part = styles_part(ACCENT)
                case "word/document.xml":
                    part = DOCUMENT.encode()
                case "word/settings.xml":
                    part = replace_once(part.decode(), "<m:mathPr>", CURRENT_WORD + "<m:mathPr>").encode()
                case "word/_rels/document.xml.rels":
                    link = f'<Relationship Id="{FOOTER_LINK}" Type="{R}/footer" Target="footer1.xml"/>'
                    part = replace_once(part.decode(), "</Relationships>", link + "</Relationships>").encode()
                case "[Content_Types].xml":
                    kind = "application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"
                    part = replace_once(
                        part.decode(), "</Types>", f'<Override PartName="/word/footer1.xml" ContentType="{kind}"/></Types>'
                    ).encode()
            new.writestr(entry, part)
        new.writestr(FOOTER_PART, footer())
    return made.getvalue()


def dressed(made: bytes, title: str, accent: Color) -> bytes:
    """Our reference document, for a document of this title and color."""
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(made)) as old, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as new:
        for entry in old.namelist():
            match entry:
                case "word/styles.xml":
                    new.writestr(entry, styles_part(accent))
                case "word/footer1.xml":
                    new.writestr(entry, footer(title))
                case _:
                    new.writestr(entry, old.read(entry))
    return out.getvalue()


if __name__ == "__main__":
    default = subprocess.run(["pandoc", "--print-default-data-file", "reference.docx"], check=True, stdout=subprocess.PIPE)
    with open(sys.argv[1], "wb") as out:
        out.write(reference(default.stdout))
