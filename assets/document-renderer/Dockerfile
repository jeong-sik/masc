# MASC isolated document renderer (RFC workspace-documents-arrive-as-pages-and-text §3.2).
# Converts HWP/HWPX/DOC/DOCX/XLS/XLSX/PPT/PPTX/PDF into PDF, page PNGs, and extracted text
# with --network none, --read-only, --cap-drop ALL, and tmpfs /tmp.
# Exports drafts and published pages the same way; Chromium prints the pages.

# The Dashboard's own code draws the charts of a page here too.
FROM debian:trixie-slim AS charts
RUN apt-get update && apt-get install -y --no-install-recommends esbuild
COPY artifact-masc-charts.ts /build/
RUN esbuild /build/artifact-masc-charts.ts --format=iife --global-name=mascCharts --outfile=/build/charts.js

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
      chromium-headless-shell \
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
      python3-xlsxwriter \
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
COPY worker.py hwpx_inline.py hwpx_look.py page_blocks.py page_browser.py page_color.py page_export.py page_letters.py page_look.py sheet_formula.py slide_plan.py slide_reference.py word_reference.py workbook.py workbook_kept.py /opt/masc-document-renderer/
COPY --from=charts /build/charts.js /opt/masc-document-renderer/
# COPY keeps the modes of the host, where the umask may let only the owner read.
RUN chmod 0444 *.py charts.js && chmod 0555 worker.py \
    && python3 word_reference.py reference.docx && python3 slide_reference.py reference.pptx

USER 10001:10001
ENTRYPOINT ["python3", "/opt/masc-document-renderer/worker.py"]
