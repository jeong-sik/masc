#!/usr/bin/env python3
"""Isolated MASC document renderer worker.

Reads input bytes from stdin, runs format-specific conversion under /tmp,
and writes a closed POSIX ustar tar archive to stdout.
"""

import csv
import glob
import io
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tarfile
import tempfile
import traceback
from types import TracebackType
from typing import TYPE_CHECKING, NoReturn
import xml.etree.ElementTree as ET
import zipfile

if TYPE_CHECKING:
    from collections.abc import Sequence

    import page_color
    import workbook

RENDER_DPI = 110
FONT_PATH = "/usr/share/fonts"
# Exit codes >= 126 (cannot execute / command not found / 128+signal such as OOM 137)
# and negative signal codes represent runtime/environment faults -> keep as Unavailable.
SIGNAL_OR_EXEC_EXIT_MIN = 126

FORMAT_EXT = {
    "pdf": ".pdf",
    "hwp": ".hwp",
    "hwpx": ".hwpx",
    "doc": ".doc",
    "docx": ".docx",
    "xls": ".xls",
    "xlsx": ".xlsx",
    "ppt": ".ppt",
    "pptx": ".pptx",
}

EXPORT_EXT = {
    "docx": ".docx",
    "pptx": ".pptx",
    "pdf": ".pdf",
    "xlsx": ".xlsx",
    "hwpx": ".hwpx",
    "hwp": ".hwp",
}
PAGE_EXPORT_EXT = {**EXPORT_EXT, "markdown": ".md", "html": ".html"}
LOSS_EXAMPLES = 5  # Enough to find the place in the workbook; the count says how many there are.
HWPUNIT_PER_PIXEL = 75  # 7,200 to the inch, and a CSS pixel is 1/96 inch.
# The page's own containers say nothing that a document can hold.
PAGE_READER = "html-native_divs-native_spans"
# A workbook reads from a span which cell its number comes from.
SHEET_READER = "html-native_divs"
# word_reference.py and slide_reference.py made these while the image was built.
WORD_REFERENCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "reference.docx")
SLIDE_REFERENCE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "reference.pptx")


def fail_refusal(kind: str, detail: str) -> NoReturn:
    clean = detail.replace("\n", " ").strip()[:500]
    sys.stderr.write(f"MASC_DOC_REFUSAL:{kind}:{clean}\n")
    sys.stderr.flush()
    sys.exit(2)


def tell_where_it_broke(kind: type[BaseException], _error: BaseException, trace: TracebackType | None) -> None:
    """The server logs this, and what an error says can quote the document: only its kind and its place are told."""
    sys.stderr.write("".join((kind.__name__, "\n", *traceback.format_tb(trace))))


def run_cmd(argv: list[str], cwd: str | None = None) -> subprocess.CompletedProcess:
    env = os.environ.copy()
    env["HOME"] = "/tmp"
    env["RHWP_WEBFONT_OFFLINE"] = "1"
    proc = subprocess.run(
        argv,
        cwd=cwd,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if proc.returncode != 0:
        tool = os.path.basename(argv[0]) if argv else "worker"
        if proc.returncode < 0 or proc.returncode >= SIGNAL_OR_EXEC_EXIT_MIN:
            sys.stderr.write(f"{tool} exited {proc.returncode}\n")
            sys.exit(proc.returncode if proc.returncode > 0 else 1)
        stderr_text = proc.stderr.decode("utf-8", errors="replace") if proc.stderr else ""
        tail = stderr_text.strip().splitlines()[-1] if stderr_text.strip() else ""
        detail = f"{tool} exited {proc.returncode}" + (f": {tail}" if tail else "")
        fail_refusal("corrupt", detail)
    return proc


def read_expected_file(path: str, label: str) -> bytes:
    if not os.path.isfile(path):
        fail_refusal("corrupt", f"conversion produced no {label}")
    with open(path, "rb") as fh:
        return fh.read()


def png_dimensions(data: bytes) -> tuple[int, int]:
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n":
        fail_refusal("corrupt", "conversion output is not a valid PNG")
    w, h = struct.unpack(">II", data[16:24])
    if w <= 0 or h <= 0:
        fail_refusal("corrupt", "conversion output has invalid PNG dimensions")
    return int(w), int(h)


def parse_pdfinfo_boxes(pdf_path: str) -> list[dict]:
    proc = run_cmd(["pdfinfo", pdf_path])
    text = proc.stdout.decode("utf-8", errors="replace")
    m_pages = re.search(r"^Pages:\s+(\d+)\s*$", text, re.MULTILINE)
    if not m_pages:
        fail_refusal("corrupt", "pdfinfo did not report page count")
    count = int(m_pages.group(1))
    if count <= 0:
        fail_refusal("empty_document", "PDF has zero pages")
    proc_all = run_cmd(["pdfinfo", "-f", "1", "-l", str(count), pdf_path])
    all_text = proc_all.stdout.decode("utf-8", errors="replace")
    boxes: list[dict] = []
    default_w, default_h = 595.0, 842.0
    m_def = re.search(r"^Page size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts", text, re.MULTILINE)
    if m_def:
        default_w, default_h = float(m_def.group(1)), float(m_def.group(2))
    per_page: dict[int, tuple[float, float]] = {}
    for m in re.finditer(
        r"^Page\s+(\d+)\s+size:\s+([0-9.]+)\s+x\s+([0-9.]+)\s+pts",
        all_text,
        re.MULTILINE,
    ):
        per_page[int(m.group(1))] = (float(m.group(2)), float(m.group(3)))
    for idx in range(1, count + 1):
        w, h = per_page.get(idx, (default_w, default_h))
        boxes.append({"index": idx, "width_pt": w, "height_pt": h})
    return boxes


def render_pdf_page(pdf_path: str, page: int, workdir: str) -> bytes:
    prefix = os.path.join(workdir, f"page-{page}")
    run_cmd([
        "pdftoppm",
        "-png",
        "-r",
        str(RENDER_DPI),
        "-f",
        str(page),
        "-l",
        str(page),
        "-singlefile",
        pdf_path,
        prefix,
    ])
    png_path = prefix + ".png"
    return read_expected_file(png_path, f"page-{page}.png")


def emit_tar(entries: list[tuple[str, bytes]]) -> None:
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.USTAR_FORMAT) as tf:
        for name, data in entries:
            info = tarfile.TarInfo(name=name)
            info.size = len(data)
            info.mode = 0o644
            info.mtime = 0
            info.uid = 0
            info.gid = 0
            tf.addfile(info, io.BytesIO(data))
    sys.stdout.buffer.write(buf.getvalue())
    sys.stdout.buffer.flush()


def csv_to_markdown_table(csv_text: str) -> str:
    rows = list(csv.reader(io.StringIO(csv_text)))
    if not rows:
        return ""
    width = max(len(r) for r in rows)
    if width == 0:
        return ""
    norm = [r + [""] * (width - len(r)) for r in rows]

    def esc(cell: str) -> str:
        return cell.replace("|", "\\|").replace("\r\n", " ").replace("\n", " ").strip()

    lines = [
        "| " + " | ".join(esc(c) for c in norm[0]) + " |",
        "| " + " | ".join(["---"] * width) + " |",
    ]
    for row in norm[1:]:
        lines.append("| " + " | ".join(esc(c) for c in row) + " |")
    return "\n".join(lines)


def soffice_convert(input_path: str, target_fmt: str, out_dir: str, profile_dir: str) -> None:
    run_cmd([
        "soffice",
        "--headless",
        "--norestore",
        "--nolockcheck",
        f"-env:UserInstallation=file://{profile_dir}",
        "--convert-to",
        target_fmt,
        "--outdir",
        out_dir,
        input_path,
    ])


def natural_sort_key(path: str) -> list[tuple[int, int | str]]:
    parts = re.split(r"(\d+)", os.path.basename(path))
    return [(0, int(tok)) if tok.isdigit() else (1, tok) for tok in parts]


def handle_render(fmt: str, payload: bytes) -> None:
    ext = FORMAT_EXT.get(fmt)
    if ext is None:
        sys.stderr.write(f"unknown document format: {fmt}\n")
        sys.exit(1)
    if len(payload) == 0:
        fail_refusal("empty_document", "input document is empty")
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="masc-doc-") as workdir:
        in_path = os.path.join(workdir, "input" + ext)
        with open(in_path, "wb") as fh:
            fh.write(payload)

        if fmt in ("hwp", "hwpx"):
            png_dir = os.path.join(workdir, "pngs")
            txt_dir = os.path.join(workdir, "txts")
            os.makedirs(png_dir, exist_ok=True)
            os.makedirs(txt_dir, exist_ok=True)
            run_cmd([
                "rhwp",
                "export-png",
                "--dpi",
                str(RENDER_DPI),
                "--font-path",
                FONT_PATH,
                "--output",
                png_dir,
                in_path,
            ])
            png_files = sorted(glob.glob(os.path.join(png_dir, "*.png")), key=natural_sort_key)
            if not png_files:
                fail_refusal("empty_document", "rhwp produced zero pages")
            run_cmd(["rhwp", "export-text", "--output", txt_dir, in_path])
            txt_files = sorted(glob.glob(os.path.join(txt_dir, "*.txt")), key=natural_sort_key)
            sections = []
            for idx, txt_path in enumerate(txt_files, start=1):
                try:
                    with open(txt_path, "r", encoding="utf-8", errors="strict") as fh:
                        body = fh.read().strip()
                except UnicodeDecodeError as exc:
                    fail_refusal("corrupt", f"extracted HWP text is not valid UTF-8: {exc}")
                sections.append(f"## {idx}쪽\n\n{body}")
            text_md = "\n\n".join(sections).encode("utf-8")
            entries: list[tuple[str, bytes]] = []
            pages_meta = []
            for idx, png_path in enumerate(png_files, start=1):
                png_bytes = read_expected_file(png_path, f"page-{idx}.png")
                w, h = png_dimensions(png_bytes)
                pages_meta.append({"index": idx, "width_px": w, "height_px": h})
                entries.append((f"page-{idx}.png", png_bytes))
            manifest = {
                "format": fmt,
                "pages_kind": "prerendered",
                "pages": pages_meta,
            }
            entries.insert(0, ("manifest.json", json.dumps(manifest).encode("utf-8")))
            entries.append(("text.md", text_md))
            emit_tar(entries)
            return

        if fmt == "pdf":
            boxes = parse_pdfinfo_boxes(in_path)
            first_png = render_pdf_page(in_path, 1, workdir)
            w, h = png_dimensions(first_png)
            manifest = {
                "format": "pdf",
                "pages_kind": "from_pdf",
                "boxes": boxes,
                "first": {"index": 1, "width_px": w, "height_px": h},
            }
            emit_tar([
                ("manifest.json", json.dumps(manifest).encode("utf-8")),
                ("document.pdf", payload),
                ("page-1.png", first_png),
            ])
            return

        out_dir = os.path.join(workdir, "out")
        profile_dir = os.path.join(workdir, "lo-profile")
        os.makedirs(out_dir, exist_ok=True)
        os.makedirs(profile_dir, exist_ok=True)
        soffice_convert(in_path, "pdf", out_dir, profile_dir)
        pdf_path = os.path.join(out_dir, "input.pdf")
        pdf_bytes = read_expected_file(pdf_path, "document.pdf")
        boxes = parse_pdfinfo_boxes(pdf_path)
        first_png = render_pdf_page(pdf_path, 1, workdir)
        w, h = png_dimensions(first_png)

        if fmt in ("doc", "docx"):
            txt_out = os.path.join(workdir, "txt-out")
            os.makedirs(txt_out, exist_ok=True)
            # LibreOffice never ends the text of a docx whose last block is a
            # table, as pandoc writes one. As ODT the same document has an end.
            soffice_convert(in_path, "odt", txt_out, profile_dir)
            soffice_convert(os.path.join(txt_out, "input.odt"), "txt:Text (encoded):UTF8", txt_out, profile_dir)
            txt_path = os.path.join(txt_out, "input.txt")
            raw_txt = read_expected_file(txt_path, "text.md")
            if raw_txt.startswith(b"\xef\xbb\xbf"):
                raw_txt = raw_txt[3:]
            try:
                text_md = raw_txt.decode("utf-8", errors="strict").encode("utf-8")
            except UnicodeDecodeError as exc:
                fail_refusal("corrupt", f"extracted document text is not valid UTF-8: {exc}")
        elif fmt in ("xls", "xlsx"):
            csv_out = os.path.join(workdir, "csv-out")
            os.makedirs(csv_out, exist_ok=True)
            soffice_convert(
                in_path,
                "csv:Text - txt - csv (StarCalc):44,34,76,1,,0,false,true,false,false,false,-1",
                csv_out,
                profile_dir,
            )
            csv_files = sorted(glob.glob(os.path.join(csv_out, "*.csv")), key=natural_sort_key)
            sheet_parts = []
            for idx, csv_path in enumerate(csv_files, start=1):
                stem = os.path.splitext(os.path.basename(csv_path))[0]
                sheet_name = stem[len("input-"):] if stem.startswith("input-") else f"Sheet {idx}"
                try:
                    with open(csv_path, "r", encoding="utf-8-sig", errors="strict") as fh:
                        table = csv_to_markdown_table(fh.read())
                except UnicodeDecodeError as exc:
                    fail_refusal("corrupt", f"extracted spreadsheet CSV is not valid UTF-8: {exc}")
                sheet_parts.append(f"## {sheet_name}\n\n{table}")
            text_md = "\n\n".join(sheet_parts).encode("utf-8")
        else:
            proc_txt = run_cmd(["pdftotext", "-layout", pdf_path, "-"])
            try:
                decoded_slides = proc_txt.stdout.decode("utf-8", errors="strict")
            except UnicodeDecodeError as exc:
                fail_refusal("corrupt", f"extracted slide text is not valid UTF-8: {exc}")
            raw_slides = decoded_slides.split("\x0c")
            slides = [s.strip() for s in raw_slides]
            if slides and slides[-1] == "":
                slides.pop()
            slide_parts = [f"## 슬라이드 {idx}\n\n{body}" for idx, body in enumerate(slides, start=1)]
            text_md = "\n\n".join(slide_parts).encode("utf-8")

        manifest = {
            "format": fmt,
            "pages_kind": "from_pdf",
            "boxes": boxes,
            "first": {"index": 1, "width_px": w, "height_px": h},
        }
        emit_tar([
            ("manifest.json", json.dumps(manifest).encode("utf-8")),
            ("document.pdf", pdf_bytes),
            ("page-1.png", first_png),
            ("text.md", text_md),
        ])


def handle_page(page_str: str, payload: bytes) -> None:
    page = int(page_str)
    if page <= 0:
        sys.stderr.write("page index must be positive\n")
        sys.exit(1)
    if len(payload) == 0:
        fail_refusal("empty_document", "input PDF is empty")
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="masc-page-") as workdir:
        pdf_path = os.path.join(workdir, "document.pdf")
        with open(pdf_path, "wb") as fh:
            fh.write(payload)
        png_bytes = render_pdf_page(pdf_path, page, workdir)
        png_dimensions(png_bytes)
        emit_tar([(f"page-{page}.png", png_bytes)])


def handle_pdf(fmt: str, payload: bytes) -> None:
    if fmt not in ("hwp", "hwpx"):
        sys.stderr.write(f"pdf operation only supports hwp/hwpx, got: {fmt}\n")
        sys.exit(1)
    if len(payload) == 0:
        fail_refusal("empty_document", "input document is empty")
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="masc-pdf-") as workdir:
        in_path = os.path.join(workdir, "input." + fmt)
        out_path = os.path.join(workdir, "document.pdf")
        with open(in_path, "wb") as fh:
            fh.write(payload)
        run_cmd([
            "rhwp",
            "export-pdf",
            "--font-path",
            FONT_PATH,
            "--output",
            out_path,
            in_path,
        ])
        pdf_bytes = read_expected_file(out_path, "document.pdf")
        emit_tar([("document.pdf", pdf_bytes)])


def is_safe_segment(seg: str) -> bool:
    if not seg or seg in (".", ".."):
        return False
    return all(0x20 <= ord(c) <= 0x7E and c not in ("/", "\\") for c in seg)


def extract_export_input_tar(payload: bytes, workdir: str) -> dict[str, str]:
    extracted: dict[str, str] = {}
    try:
        with tarfile.open(fileobj=io.BytesIO(payload), mode="r:") as tf:
            for member in tf.getmembers():
                if not member.isfile():
                    fail_refusal("corrupt", f"non-regular entry in export tar: {member.name}")
                parts = member.name.split("/")
                valid = (
                    (len(parts) == 1 and is_safe_segment(parts[0]))
                    or (len(parts) == 2 and parts[0] == "media" and is_safe_segment(parts[1]))
                )
                if not valid:
                    fail_refusal("corrupt", f"disallowed path in export tar: {member.name}")
                if member.name in extracted:
                    fail_refusal("corrupt", f"duplicate entry in export tar: {member.name}")
                fh = tf.extractfile(member)
                if fh is None:
                    fail_refusal("corrupt", f"unreadable entry in export tar: {member.name}")
                dest = os.path.join(workdir, *parts)
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                with open(dest, "wb") as out_fh:
                    out_fh.write(fh.read())
                extracted[member.name] = dest
    except (tarfile.TarError, EOFError, OSError) as exc:
        fail_refusal("corrupt", f"invalid export input tar: {exc}")
    return extracted


HP = "{http://www.hancom.co.kr/hwpml/2011/paragraph}"


def hwpx_block_positions(hwpx_path: str, has_title: bool, kinds: tuple[str, ...]) -> tuple[int, ...]:
    """Map scaffold blocks to section paragraphs before editing the document."""
    try:
        with zipfile.ZipFile(hwpx_path, "r") as zf:
            xml_bytes = zf.read("Contents/section0.xml")
        paragraphs = ET.fromstring(xml_bytes).findall(HP + "p")
    except (zipfile.BadZipFile, KeyError, ET.ParseError, OSError) as exc:
        fail_refusal("corrupt", f"failed to inspect scaffolded hwpx section0.xml: {exc}")

    # rhwp scaffold trims the title and emits a separate empty paragraph
    # after each table. Paragraphs in a table cell are not section positions.
    cursor = int(has_title)
    positions: list[int] = []
    for kind in kinds:
        if cursor >= len(paragraphs):
            fail_refusal("corrupt", "missing scaffold paragraph")
        table = paragraphs[cursor].find(f"{HP}run/{HP}tbl")
        if (kind == "table") != (table is not None):
            fail_refusal("corrupt", f"unexpected table layout at paragraph {cursor}")
        positions.append(cursor)
        cursor += 1
        if table is not None:
            if cursor >= len(paragraphs):
                fail_refusal("corrupt", "missing paragraph after table")
            spacer = paragraphs[cursor]
            if spacer.find(f"{HP}run/{HP}tbl") is not None or any(
                t.text for t in spacer.findall(f"{HP}run/{HP}t")
            ):
                fail_refusal("corrupt", f"expected an empty paragraph after table at {cursor}")
            cursor += 1
    if cursor != len(paragraphs):
        fail_refusal("corrupt", "unexpected extra scaffold paragraphs")
    return tuple(positions)


def hwpx_picture_position(positions: tuple[int, ...], kinds: tuple[str, ...], block: object) -> int:
    if type(block) is not int or not 0 <= block < len(positions) or kinds[block] != "paragraph":
        fail_refusal("corrupt", "picture must refer to a paragraph block in hwpx.json")
    return positions[block]


def hwpx_picture_control(result: bytes, paragraph: int) -> tuple[int, int, int]:
    """The picture's control number, with the width and height it was given."""
    try:
        placement: object = json.loads(result)
    except (json.JSONDecodeError, UnicodeDecodeError):
        fail_refusal("corrupt", "invalid rhwp picture reply")
    match placement:
        case {"section": section, "paragraph": para, "ctrl": ctrl, "width": width, "height": height} if (
            type(section) is int and section == 0
            and type(para) is int and para == paragraph
            and type(ctrl) is int and ctrl >= 0
            and type(width) is int and width > 0
            and type(height) is int and height > 0
        ):
            return ctrl, width, height
    fail_refusal("corrupt", "rhwp did not identify the picture in its requested paragraph")


def hwpx_text_width(hwpx_path: str) -> int:
    """The width between the side margins of the first section, in HWPUNIT."""
    try:
        with zipfile.ZipFile(hwpx_path, "r") as zf:
            page = ET.fromstring(zf.read("Contents/section0.xml")).find(f".//{HP}pagePr")
        margin = None if page is None else page.find(HP + "margin")
        if page is None or margin is None:
            fail_refusal("corrupt", "scaffolded hwpx has no page size")
        return int(page.attrib["width"]) - int(margin.attrib["left"]) - int(margin.attrib["right"])
    except (zipfile.BadZipFile, KeyError, ValueError, ET.ParseError, OSError) as exc:
        fail_refusal("corrupt", f"failed to read the page size of scaffolded hwpx: {exc}")


def write_xlsx(
    sheets: "list[workbook.Sheet]", out_path: str, lines: "Sequence[workbook.Line]" = (), accent: "page_color.Color | None" = None
) -> None:
    import workbook

    if not sheets:
        fail_refusal("empty_document", "xlsx export requires at least one table")
    try:
        workbook.write(sheets, out_path, lines, accent)
    except ValueError as exc:
        fail_refusal("corrupt", str(exc))


def write_hwpx(
    spec: object, files: dict[str, str], workdir: str, name: str = "", accent: "page_color.Color | None" = None
) -> str:
    """Lay out hwpx.json: the scaffold, its pictures, then its formatted runs."""
    from xml.parsers.expat import ExpatError
    import hwpx_inline
    import hwpx_look

    out_path = os.path.join(workdir, "export.hwpx")
    if not isinstance(spec, dict):
        fail_refusal("corrupt", "hwpx.json is not an object")
    scaffold = spec.get("scaffold")
    pictures = spec.get("pictures", [])
    if not isinstance(scaffold, dict):
        fail_refusal("corrupt", "hwpx.json missing scaffold object")
    if not isinstance(pictures, list):
        fail_refusal("corrupt", "invalid pictures in hwpx.json")
    try:
        scaffold, kinds, targets = hwpx_inline.prepare(scaffold)
        looks = spec.get("looks") or hwpx_look.of_draft(
            scaffold["blocks"],
            {pic["block_index"] for pic in pictures},
            {item["block_index"]: item["mark"] for item in spec.get("list_items", [])},
        )
    except (KeyError, TypeError) as exc:
        fail_refusal("corrupt", f"invalid picture or list item in hwpx.json: {exc!r}")
    except ValueError as exc:
        fail_refusal("corrupt", str(exc))
    scaffold_path = os.path.join(workdir, "scaffold.json")
    with open(scaffold_path, "w", encoding="utf-8") as fh:
        json.dump(scaffold, fh, ensure_ascii=False)
    run_cmd(["rhwp", "scaffold", scaffold_path, "-o", out_path, "--json"], cwd=workdir)
    positions = hwpx_block_positions(out_path, bool(scaffold["title"]), kinds)
    text_width = hwpx_text_width(out_path)
    # Alternate two files so each picture doesn't leave a full copy
    # of the document on the renderer's tmpfs.
    inserted = os.path.join(workdir, "inserted.hwpx")
    for pic in pictures:
        rel = pic.get("path") if isinstance(pic, dict) else None
        block_idx = pic.get("block_index") if isinstance(pic, dict) else None
        if not isinstance(rel, str) or rel not in files:
            fail_refusal("corrupt", "invalid picture descriptor in hwpx.json")
        para_idx = hwpx_picture_position(positions, kinds, block_idx)
        # Without a width the picture gets one CSS pixel for each of its own.
        shown = pic.get("width")
        size = [] if shown is None else ["--width", str(shown * HWPUNIT_PER_PIXEL)]
        result = run_cmd(
            [
                "rhwp",
                "edit",
                "insert-picture",
                out_path,
                "--image",
                files[rel],
                "--section",
                "0",
                "--para",
                str(para_idx),
                "--offset",
                "0",
                *size,
                "-o",
                inserted,
                "--json",
            ],
            cwd=workdir,
        )
        ctrl, width, height = hwpx_picture_control(result.stdout, para_idx)
        # insert-picture initially floats at the paper origin. The
        # editor recomposes the host line when it becomes inline.
        props: dict[str, object] = {"treatAsChar": True}
        if width > text_width:
            props |= {"width": text_width, "height": max(1, height * text_width // width)}
        run_cmd(
            [
                "rhwp", "edit", "set-picture", inserted,
                "--section", "0", "--para", str(para_idx), "--ctrl", str(ctrl),
                "--props", json.dumps(props), "-o", out_path, "--json",
            ],
            cwd=workdir,
        )
    # Both edits follow the final picture edit so a subsequent rhwp save
    # cannot discard what it did not create.
    try:
        placed = tuple(zip(positions, looks, strict=True))
        titled = bool(scaffold["title"])
        hwpx_look.dress(
            out_path, inserted, placed, text_width, titled=titled, name=name or str(scaffold["title"]), accent=accent,
        )
        os.replace(inserted, out_path)
        if targets:
            hwpx_inline.write(out_path, inserted, positions, targets)
            os.replace(inserted, out_path)
        hwpx_inline.write_unnumbered(out_path, inserted)
        os.replace(inserted, out_path)
    except (ValueError, KeyError, OSError, zipfile.BadZipFile, ExpatError) as exc:
        fail_refusal("corrupt", f"invalid formatted HWPX document: {exc}")
    return out_path


def write_hangul(
    fmt: str, spec: object, files: dict[str, str], workdir: str, name: str = "", accent: "page_color.Color | None" = None
) -> str:
    hwpx_path = write_hwpx(spec, files, workdir, name, accent)
    if fmt == "hwpx":
        return hwpx_path
    # --verify reads the result back and exits non-zero when it differs.
    hwp_path = os.path.join(workdir, "export.hwp")
    run_cmd(["rhwp", "convert", hwpx_path, hwp_path, "--verify"], cwd=workdir)
    return hwp_path


def read_json(path: str, name: str) -> object:
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except (OSError, json.JSONDecodeError, UnicodeDecodeError) as exc:
        fail_refusal("corrupt", f"invalid {name}: {exc}")


def emit_export(fmt: str, out_name: str, out_path: str) -> None:
    out_bytes = read_expected_file(out_path, out_name)
    if len(out_bytes) == 0:
        fail_refusal("empty_document", f"exported {fmt} output is empty")
    manifest = {
        "format": fmt,
        "filename": out_name,
        "bytes": len(out_bytes),
    }
    emit_tar([
        ("manifest.json", json.dumps(manifest).encode("utf-8")),
        (out_name, out_bytes),
    ])


def pandoc_tree(source: str, reader: str, workdir: str) -> dict[str, object]:
    tree_path = os.path.join(workdir, "tree.json")
    run_cmd(["pandoc", "--from=" + reader, "--to=json", "-o", tree_path, source], cwd=workdir)
    tree = read_json(tree_path, "tree.json")
    if not isinstance(tree, dict):
        fail_refusal("corrupt", "pandoc did not return a document")
    return tree


def write_from_tree(tree: object, options: list[str], out_path: str, workdir: str) -> None:
    tree_path = os.path.join(workdir, "prepared.json")
    with open(tree_path, "w", encoding="utf-8") as fh:
        json.dump(tree, fh, ensure_ascii=False)
    run_cmd(
        ["pandoc", "--from=json", *options, "--resource-path=" + workdir, "-o", out_path, tree_path],
        cwd=workdir,
    )


def write_word(
    tree: dict[str, object], out_path: str, workdir: str, said: str = "", accent: "page_color.Color | None" = None
) -> None:
    import page_blocks
    import word_reference

    dressed = os.path.join(workdir, "reference.docx")
    with open(WORD_REFERENCE, "rb") as made, open(dressed, "wb") as out:
        title = page_blocks.document_name(tree, said)
        out.write(word_reference.dressed(made.read(), title, word_reference.ACCENT if accent is None else accent))
    write_from_tree(page_blocks.word_document(tree), ["--reference-doc=" + dressed], out_path, workdir)


def write_slides(
    tree: dict[str, object], out_path: str, workdir: str, said: str = "", accent: "page_color.Color | None" = None
) -> None:
    import page_blocks
    import slide_plan
    import slide_reference

    dressed = os.path.join(workdir, "reference.pptx")
    with open(SLIDE_REFERENCE, "rb") as made, open(dressed, "wb") as out:
        title = page_blocks.document_name(tree, said)
        out.write(slide_reference.dressed(made.read(), title, slide_reference.ACCENT if accent is None else accent))
    write_from_tree(slide_plan.deck(tree), ["--slide-level=2", "--reference-doc=" + dressed], out_path, workdir)


def handle_export(fmt: str, payload: bytes) -> None:
    ext = EXPORT_EXT.get(fmt)
    if ext is None:
        sys.stderr.write(f"unknown export format: {fmt}\n")
        sys.exit(1)
    if len(payload) == 0:
        fail_refusal("empty_document", "export input tar is empty")
    out_name = "export" + ext
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="masc-export-") as workdir:
        files = extract_export_input_tar(payload, workdir)
        out_path = os.path.join(workdir, out_name)

        if fmt == "docx":
            md_path = files.get("document.md")
            if md_path is None:
                fail_refusal("corrupt", "docx export tar missing document.md")
            write_word(pandoc_tree(md_path, "gfm", workdir), out_path, workdir)
        elif fmt == "pptx":
            md_path = files.get("document.md")
            if md_path is None:
                fail_refusal("corrupt", "pptx export tar missing document.md")
            write_slides(pandoc_tree(md_path, "gfm", workdir), out_path, workdir)
        elif fmt == "pdf":
            md_path = files.get("document.md")
            if md_path is None:
                fail_refusal("corrupt", "pdf export tar missing document.md")
            tmp_docx = os.path.join(workdir, "intermediate.docx")
            write_word(pandoc_tree(md_path, "gfm", workdir), tmp_docx, workdir)
            pdf_out = os.path.join(workdir, "pdf-out")
            profile_dir = os.path.join(workdir, "lo-profile")
            os.makedirs(pdf_out, exist_ok=True)
            os.makedirs(profile_dir, exist_ok=True)
            soffice_convert(tmp_docx, "pdf", pdf_out, profile_dir)
            out_path = os.path.join(pdf_out, "intermediate.pdf")
        elif fmt == "xlsx":
            tables_path = files.get("tables.json")
            if tables_path is None:
                fail_refusal("corrupt", "xlsx export tar missing tables.json")
            import workbook

            write_xlsx(workbook.draft_sheets(read_json(tables_path, "tables.json")), out_path)
        elif fmt in ("hwpx", "hwp"):
            spec_path = files.get("hwpx.json")
            if spec_path is None:
                fail_refusal("corrupt", f"{fmt} export tar missing hwpx.json")
            out_path = write_hangul(fmt, read_json(spec_path, "hwpx.json"), files, workdir)

        emit_export(fmt, out_name, out_path)


def can_follow(url: str) -> bool:
    import hwpx_inline

    try:
        hwpx_inline.web_command(url)
    except ValueError:
        return False
    return True


def convert_page(fmt: str, files: dict[str, str], workdir: str) -> str:
    import page_blocks
    import page_export

    out_path = os.path.join(workdir, "export" + PAGE_EXPORT_EXT[fmt])
    if fmt == "pdf":
        with open(out_path, "wb") as out:
            out.write(page_export.print_page(files, workdir))
        return out_path
    if fmt == "html":
        with open(out_path, "w", encoding="utf-8", newline="") as out:
            out.write(page_export.page_with_pictures(files))
        return out_path
    page = page_export.readable_page(files, workdir)
    tree = pandoc_tree(page.path, SHEET_READER if fmt == "xlsx" else PAGE_READER, workdir)
    if fmt == "markdown":
        inside = {name: page_export.data_uri(path) for name, path in page.pictures.items()}
        embedded = page_blocks.with_embedded_pictures(tree, inside)
        write_from_tree(embedded, ["--to=gfm", "--wrap=none"], out_path, workdir)
        return out_path
    if fmt == "xlsx":
        sheets, lines = page_blocks.tables(tree)
        write_xlsx(sheets, out_path, lines, page.accent)
        return out_path
    tree = page_blocks.with_chart_tables_last(tree)
    if fmt == "docx":
        write_word(tree, out_path, workdir, page.title, page.accent)
        return out_path
    if fmt == "pptx":
        write_slides(tree, out_path, workdir, page.title, page.accent)
        return out_path
    spec = page_blocks.hwpx_spec(tree, can_follow)
    if spec is None:
        fail_refusal("empty_document", "the page has no text, table or picture")
    return write_hangul(fmt, spec, page.pictures, workdir, page_blocks.document_name(tree, page.title), page.accent)


def handle_page_export(fmt: str, payload: bytes) -> None:
    if fmt not in PAGE_EXPORT_EXT:
        sys.stderr.write(f"unknown page export format: {fmt}\n")
        sys.exit(1)
    if len(payload) == 0:
        fail_refusal("empty_document", "export input tar is empty")
    from page_browser import PageError

    with tempfile.TemporaryDirectory(dir="/tmp", prefix="masc-page-export-") as workdir:
        files = extract_export_input_tar(payload, workdir)
        if "page.html" not in files:
            fail_refusal("corrupt", "page export tar missing page.html")
        try:
            out_path = convert_page(fmt, files, workdir)
        except (PageError, ValueError) as exc:
            fail_refusal("corrupt", str(exc))
        emit_export(fmt, "export" + PAGE_EXPORT_EXT[fmt], out_path)


def told_formulas(files: dict[str, str], workdir: str, written: int) -> dict[str, object]:
    """What the Excel file of the page makes of its formulas, read from what goes into it."""
    import page_blocks
    import page_export
    import workbook

    # The browser that took the pictures left its profile in [workdir].
    apart = os.path.join(workdir, "tables")
    os.mkdir(apart)
    page = page_export.readable_page(files, apart)
    sheets, lines = page_blocks.tables(pandoc_tree(page.path, SHEET_READER, apart))
    return workbook.told(sheets, written, lines)


def handle_look(screen: str, first: str, payload: bytes) -> None:
    import page_letters
    import page_look
    from page_browser import PageError

    if screen not in page_look.SCREENS:
        sys.stderr.write(f"unknown screen: {screen}\n")
        sys.exit(1)
    if not first.isascii() or not first.isdigit() or int(first) == 0:
        sys.stderr.write(f"invalid screen number: {first}\n")
        sys.exit(1)
    if len(payload) == 0:
        fail_refusal("empty_document", "look input tar is empty")
    with tempfile.TemporaryDirectory(dir="/tmp", prefix="masc-page-look-") as workdir:
        files = extract_export_input_tar(payload, workdir)
        if "page.html" not in files:
            fail_refusal("corrupt", "look input tar missing page.html")
        try:
            seen = page_look.look(files, workdir, page_look.SCREENS[screen], int(first))
            manifest: dict[str, object] = {
                "screens": seen.screens,
                "wider_by": seen.wider_by,
                "faint_letters": page_letters.told(seen.faint),
                "takes_any_answer": seen.open_questions.told(),
            }
            if seen.formulas > 0:
                manifest["formulas"] = told_formulas(files, workdir, seen.formulas)
        except (PageError, ValueError) as exc:
            fail_refusal("corrupt", str(exc))
        emit_tar([
            ("manifest.json", json.dumps(manifest).encode("utf-8")),
            *((f"screen-{number}.png", picture) for number, picture in seen.pictures),
        ])


def handle_losses(fmt: str, payload: bytes) -> None:
    """What the second of two workbooks no longer says of the first."""
    if fmt != "xlsx":
        sys.stderr.write(f"losses are only told of xlsx, got: {fmt}\n")
        sys.exit(1)
    import workbook_kept

    with tempfile.TemporaryDirectory(dir="/tmp", prefix="masc-losses-") as workdir:
        files = extract_export_input_tar(payload, workdir)
        if files.keys() != {"before.xlsx", "after.xlsx"}:
            fail_refusal("corrupt", "losses are told of before.xlsx and after.xlsx")
        before, after = Path(files["before.xlsx"]), Path(files["after.xlsx"])
        try:
            outcomes = workbook_kept.compare(before, after)
            missing = workbook_kept.gone(before, after)
        # A StopIteration that leaves a generator is a RuntimeError.
        except (zipfile.BadZipFile, ET.ParseError, LookupError, ValueError, StopIteration, RuntimeError) as exc:
            fail_refusal("corrupt", f"a workbook could not be read: {exc!r}")
    told = {
        "features": [
            {"feature": seen.feature, "had": seen.had, "lost": len(seen.lost), "examples": seen.lost[:LOSS_EXAMPLES]}
            for seen in outcomes
            if seen.lost
        ],
        "gone": missing,
    }
    emit_tar([("manifest.json", json.dumps(told, ensure_ascii=False).encode("utf-8"))])


def main() -> None:
    sys.excepthook = tell_where_it_broke
    if len(sys.argv) < 3:
        sys.stderr.write("usage: worker.py <render <fmt> | page <n> | pdf <fmt> | export <fmt> | export-page <fmt> | look <screen> <first> | losses <fmt>>\n")
        sys.exit(1)
    op = sys.argv[1]
    arg = sys.argv[2]
    payload = sys.stdin.buffer.read()
    if op == "render":
        handle_render(arg, payload)
    elif op == "page":
        handle_page(arg, payload)
    elif op == "pdf":
        handle_pdf(arg, payload)
    elif op == "export":
        handle_export(arg, payload)
    elif op == "export-page":
        handle_page_export(arg, payload)
    elif op == "look" and len(sys.argv) == 4:
        handle_look(arg, sys.argv[3], payload)
    elif op == "losses":
        handle_losses(arg, payload)
    else:
        sys.stderr.write(f"unknown operation: {op}\n")
        sys.exit(1)


if __name__ == "__main__":
    main()
