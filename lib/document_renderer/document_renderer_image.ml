type file =
  { path : string
  ; contents : string
  }

let image_name = "masc-document-renderer:latest"
let image_label = "org.masc.document-renderer.inputs"
let contract_revision = "1"

let dockerfile_contents =
  {|# MASC isolated document renderer (RFC workspace-documents-arrive-as-pages-and-text §3.2).
# Converts HWP/HWPX/DOC/DOCX/XLS/XLSX/PPT/PPTX/PDF into PDF, page PNGs, and extracted text
# with --network none, --read-only, --cap-drop ALL, and tmpfs /tmp.
FROM debian:trixie-slim

ARG TARGETARCH
ARG RHWP_VERSION=0.9.1
ARG RHWP_SHA256_AMD64=9283dd9ecd3182ddb50eeba9a2f26d2d23b5386e39defb081e52a3706916e65d
ARG RHWP_SHA256_ARM64=85d17b51b96badadafd4a1f890c0d182a44d3100ff1a9f41c9235bf901f4cdd8

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    RHWP_WEBFONT_OFFLINE=1 \
    HOME=/tmp

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      fontconfig \
      fonts-nanum \
      fonts-noto-cjk \
      libreoffice-calc \
      libreoffice-impress \
      libreoffice-writer \
      pandoc \
      poppler-utils \
      python3 \
    && fc-cache -f \
    && rm -rf /var/lib/apt/lists/*

RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) rhwp_arch="x86_64"; expected_sha="${RHWP_SHA256_AMD64}" ;; \
      arm64) rhwp_arch="aarch64"; expected_sha="${RHWP_SHA256_ARM64}" ;; \
      *) echo "unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    test -n "${expected_sha}"; \
    base_url="https://github.com/edwardkim/rhwp/releases/download/v${RHWP_VERSION}"; \
    asset="rhwp-v${RHWP_VERSION}-linux-${rhwp_arch}.tar.gz"; \
    curl -fsSL "${base_url}/SHA256SUMS.txt" -o /tmp/SHA256SUMS.txt; \
    curl -fsSL "${base_url}/${asset}" -o "/tmp/${asset}"; \
    grep "  ${asset}\$" /tmp/SHA256SUMS.txt | (cd /tmp && sha256sum -c -); \
    printf '%s  /tmp/%s\n' "${expected_sha}" "${asset}" | sha256sum -c -; \
    tar -xzf "/tmp/${asset}" -C /usr/local/bin --strip-components=1 rhwp/rhwp; \
    test -f /usr/local/bin/rhwp; \
    chmod 0755 /usr/local/bin/rhwp; \
    /usr/local/bin/rhwp --version; \
    soffice --version; \
    pandoc --version; \
    pdfinfo -v; \
    pdftoppm -v; \
    pdftotext -v; \
    python3 --version; \
    rm -f /tmp/SHA256SUMS.txt "/tmp/${asset}"

RUN useradd --create-home --home-dir /tmp --shell /usr/sbin/nologin --uid 10001 renderer
WORKDIR /opt/masc-document-renderer
COPY worker.py /opt/masc-document-renderer/worker.py
RUN chmod 0555 /opt/masc-document-renderer/worker.py

USER 10001:10001
ENTRYPOINT ["python3", "/opt/masc-document-renderer/worker.py"]
|}
;;

let worker_py_contents =
  {|#!/usr/bin/env python3
"""Isolated MASC document renderer worker.

Reads input bytes from stdin, runs format-specific conversion under /tmp,
and writes a closed POSIX ustar tar archive to stdout.
"""

import csv
import glob
import io
import json
import os
import re
import struct
import subprocess
import sys
import tarfile
import tempfile
import xml.etree.ElementTree as ET
import xml.sax.saxutils as xml_sax
import zipfile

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
}


def fail_refusal(kind: str, detail: str) -> None:
    clean = detail.replace("\n", " ").strip()[:500]
    sys.stderr.write(f"MASC_DOC_REFUSAL:{kind}:{clean}\n")
    sys.stderr.flush()
    sys.exit(2)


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
        stderr_text = proc.stderr.decode("utf-8", errors="replace") if proc.stderr else ""
        if proc.returncode < 0 or proc.returncode >= SIGNAL_OR_EXEC_EXIT_MIN:
            if stderr_text:
                sys.stderr.write(stderr_text[-1024:])
                sys.stderr.flush()
            sys.exit(proc.returncode if proc.returncode > 0 else 1)
        tool = os.path.basename(argv[0]) if argv else "worker"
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
            soffice_convert(in_path, "txt:Text (encoded):UTF8", txt_out, profile_dir)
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


def sanitize_sheet_name(raw: str, idx: int, used: set[str]) -> str:
    cleaned = re.sub(r"[\\/?*\[\]:]", " ", raw).strip()[:31]
    base = cleaned if cleaned else f"Sheet {idx}"
    candidate = base
    suffix = 2
    while candidate.lower() in used:
        tag = f" ({suffix})"
        candidate = base[: 31 - len(tag)] + tag
        suffix += 1
    used.add(candidate.lower())
    return candidate


def build_ods_from_tables(tables: list[dict], ods_path: str) -> None:
    used_names: set[str] = set()
    table_chunks: list[str] = []
    for idx, tbl in enumerate(tables, start=1):
        name = sanitize_sheet_name(str(tbl.get("name", f"Sheet {idx}")), idx, used_names)
        rows = tbl.get("rows", [])
        row_chunks: list[str] = []
        for row in rows:
            cell_chunks: list[str] = []
            for cell in row:
                text = xml_sax.escape(str(cell))
                cell_chunks.append(
                    f'<table:table-cell office:value-type="string"><text:p>{text}</text:p></table:table-cell>'
                )
            row_chunks.append("<table:table-row>" + "".join(cell_chunks) + "</table:table-row>")
        table_chunks.append(
            f"<table:table table:name={xml_sax.quoteattr(name)}>"
            + "".join(row_chunks)
            + "</table:table>"
        )
    content_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<office:document-content'
        ' xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"'
        ' xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"'
        ' xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"'
        ' office:version="1.2">'
        "<office:body><office:spreadsheet>"
        + "".join(table_chunks)
        + "</office:spreadsheet></office:body></office:document-content>"
    ).encode("utf-8")
    manifest_xml = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<manifest:manifest'
        ' xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"'
        ' manifest:version="1.2">'
        '<manifest:file-entry manifest:full-path="/"'
        ' manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/>'
        '<manifest:file-entry manifest:full-path="content.xml"'
        ' manifest:media-type="text/xml"/>'
        "</manifest:manifest>"
    ).encode("utf-8")
    with zipfile.ZipFile(ods_path, "w") as zf:
        zf.writestr(
            "mimetype",
            "application/vnd.oasis.opendocument.spreadsheet",
            compress_type=zipfile.ZIP_STORED,
        )
        zf.writestr("META-INF/manifest.xml", manifest_xml, compress_type=zipfile.ZIP_DEFLATED)
        zf.writestr("content.xml", content_xml, compress_type=zipfile.ZIP_DEFLATED)


def count_hwpx_paragraphs(hwpx_path: str) -> int:
    try:
        with zipfile.ZipFile(hwpx_path, "r") as zf:
            xml_bytes = zf.read("Contents/section0.xml")
        root = ET.fromstring(xml_bytes)
        return sum(1 for child in root if child.tag == "p" or child.tag.endswith("}p"))
    except (zipfile.BadZipFile, KeyError, ET.ParseError, OSError) as exc:
        fail_refusal("corrupt", f"failed to inspect scaffolded hwpx section0.xml: {exc}")
        return 0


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
            run_cmd(
                [
                    "pandoc",
                    "--from=gfm",
                    "--resource-path=" + workdir,
                    "-o",
                    out_path,
                    md_path,
                ],
                cwd=workdir,
            )
        elif fmt == "pptx":
            md_path = files.get("document.md")
            if md_path is None:
                fail_refusal("corrupt", "pptx export tar missing document.md")
            run_cmd(
                [
                    "pandoc",
                    "--from=gfm",
                    "--slide-level=1",
                    "--resource-path=" + workdir,
                    "-o",
                    out_path,
                    md_path,
                ],
                cwd=workdir,
            )
        elif fmt == "pdf":
            md_path = files.get("document.md")
            if md_path is None:
                fail_refusal("corrupt", "pdf export tar missing document.md")
            tmp_docx = os.path.join(workdir, "intermediate.docx")
            run_cmd(
                [
                    "pandoc",
                    "--from=gfm",
                    "--resource-path=" + workdir,
                    "-o",
                    tmp_docx,
                    md_path,
                ],
                cwd=workdir,
            )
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
            try:
                with open(tables_path, "r", encoding="utf-8") as fh:
                    tables = json.load(fh)
            except (OSError, json.JSONDecodeError, UnicodeDecodeError) as exc:
                fail_refusal("corrupt", f"invalid tables.json: {exc}")
            if not isinstance(tables, list) or len(tables) == 0:
                fail_refusal("empty_document", "xlsx export requires at least one table")
            ods_path = os.path.join(workdir, "tables.ods")
            build_ods_from_tables(tables, ods_path)
            xlsx_out = os.path.join(workdir, "xlsx-out")
            profile_dir = os.path.join(workdir, "lo-profile")
            os.makedirs(xlsx_out, exist_ok=True)
            os.makedirs(profile_dir, exist_ok=True)
            soffice_convert(ods_path, "xlsx", xlsx_out, profile_dir)
            out_path = os.path.join(xlsx_out, "tables.xlsx")
        elif fmt == "hwpx":
            spec_path = files.get("hwpx.json")
            if spec_path is None:
                fail_refusal("corrupt", "hwpx export tar missing hwpx.json")
            try:
                with open(spec_path, "r", encoding="utf-8") as fh:
                    spec = json.load(fh)
            except (OSError, json.JSONDecodeError, UnicodeDecodeError) as exc:
                fail_refusal("corrupt", f"invalid hwpx.json: {exc}")
            scaffold = spec.get("scaffold") if isinstance(spec, dict) else None
            pictures = spec.get("pictures", []) if isinstance(spec, dict) else []
            if not isinstance(scaffold, dict):
                fail_refusal("corrupt", "hwpx.json missing scaffold object")
            scaffold_path = os.path.join(workdir, "scaffold.json")
            with open(scaffold_path, "w", encoding="utf-8") as fh:
                json.dump(scaffold, fh, ensure_ascii=False)
            cur_hwpx = os.path.join(workdir, "step-0.hwpx")
            run_cmd(["rhwp", "scaffold", scaffold_path, "-o", cur_hwpx, "--json"], cwd=workdir)
            title_offset = 1 if scaffold.get("title") else 0
            para_count = count_hwpx_paragraphs(cur_hwpx)
            for idx, pic in enumerate(pictures, start=1):
                rel = pic.get("path") if isinstance(pic, dict) else None
                block_idx = pic.get("block_index") if isinstance(pic, dict) else None
                if not isinstance(rel, str) or rel not in files or not isinstance(block_idx, int):
                    fail_refusal("corrupt", "invalid picture descriptor in hwpx.json")
                para_idx = block_idx + title_offset
                if para_idx < 0 or para_idx >= para_count:
                    fail_refusal(
                        "corrupt",
                        f"hwpx picture paragraph index {para_idx} out of range (0..{para_count - 1})",
                    )
                next_hwpx = os.path.join(workdir, f"step-{idx}.hwpx")
                run_cmd(
                    [
                        "rhwp",
                        "edit",
                        "insert-picture",
                        cur_hwpx,
                        "--image",
                        files[rel],
                        "--section",
                        "0",
                        "--para",
                        str(para_idx),
                        "--offset",
                        "0",
                        "-o",
                        next_hwpx,
                        "--json",
                    ],
                    cwd=workdir,
                )
                cur_hwpx = next_hwpx
            out_path = cur_hwpx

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


def main() -> None:
    if len(sys.argv) < 3:
        sys.stderr.write("usage: worker.py <render <fmt> | page <n> | pdf <fmt> | export <fmt>>\n")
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
    else:
        sys.stderr.write(f"unknown operation: {op}\n")
        sys.exit(1)


if __name__ == "__main__":
    main()
|}
;;

let by_path a b = String.compare a.path b.path

let image_inputs =
  List.sort
    by_path
    [ { path = "Dockerfile"; contents = dockerfile_contents }
    ; { path = "worker.py"; contents = worker_py_contents }
    ]
;;

let image_digest =
  let buf = Buffer.create 4096 in
  List.iter
    (fun { path; contents } ->
       Buffer.add_string buf path;
       Buffer.add_char buf '\000';
       Buffer.add_string buf (string_of_int (String.length contents));
       Buffer.add_char buf '\000';
       Buffer.add_string buf contents)
    image_inputs;
  Agent_core_sha256.(to_hex (digest_string (Buffer.contents buf)))
;;

type setup_outcome =
  | Built
  | Already_built

type setup_error =
  | Image_not_built of
      { image : string
      ; reason : string
      }

let setup_outcome_to_string = function
  | Built -> "built"
  | Already_built -> "already built"
;;

let setup_error_to_string = function
  | Image_not_built { image; reason } ->
    Printf.sprintf "image %s was not built: %s" image reason
;;

let io_detail = function
  | Unix.Unix_error (error, call, arg) -> call ^ " " ^ arg ^ ": " ^ Unix.error_message error
  | Sys_error message -> message
  | exn -> raise exn
;;

let status_detail = function
  | Unix.WEXITED code -> Printf.sprintf "exited with %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "was killed by signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "was stopped by signal %d" signal
;;

let holds_label ~docker ~image digest =
  match
    With_process.with_process_args_in
      docker
      [| docker; "image"; "inspect"; "--format"; "{{json .Config.Labels}}"; image |]
      In_channel.input_all
  with
  | raw, Unix.WEXITED 0 ->
    (match Lane_addon_engine.image_label_of_inspect ~name:image_label raw with
     | Ok (Some value) -> String.equal value digest
     | Ok None | Error _ -> false)
  | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) -> false
  | exception (Unix.Unix_error _ | Sys_error _) -> false
;;

let write_context context files =
  List.iter
    (fun { path; contents } ->
       Out_channel.with_open_bin
         (Filename.concat context path)
         (fun ch -> Out_channel.output_string ch contents))
    files
;;

let setup ?(docker = "docker") () =
  if holds_label ~docker ~image:image_name image_digest
  then Ok Already_built
  else (
    match Filename.temp_dir "masc-doc-renderer-image-" "" with
    | exception Sys_error reason -> Error (Image_not_built { image = image_name; reason })
    | context ->
      let result =
        match
          write_context context image_inputs;
          With_process.with_process_args_in
            docker
            [| docker
             ; "build"
             ; "--quiet"
             ; "--label"
             ; image_label ^ "=" ^ image_digest
             ; "--tag"
             ; image_name
             ; context
            |]
            In_channel.input_all
        with
        | _, Unix.WEXITED 0 -> Ok Built
        | _, ((Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) as status) ->
          Error
            (Image_not_built
               { image = image_name; reason = "docker build " ^ status_detail status })
        | exception ((Unix.Unix_error _ | Sys_error _) as exn) ->
          Error (Image_not_built { image = image_name; reason = io_detail exn })
      in
      (match Fs_compat.remove_tree context with
       | () -> ()
       | exception (Unix.Unix_error _ | Sys_error _) -> ());
      result)
;;
