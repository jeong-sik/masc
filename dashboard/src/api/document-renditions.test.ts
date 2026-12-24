// @vitest-environment jsdom

import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  DOCUMENT_FORMATS,
  DOCUMENT_FORMAT_EXTENSIONS,
  DOCUMENT_FORMAT_LABELS,
  DOCUMENT_FORMAT_WIRE_MIME,
  DOCUMENT_RENDERER_SETUP_COMMAND,
  decodeDocumentRenditionOutcome,
  documentFormatOfFilename,
  documentFormatOfMime,
  documentPagePath,
  documentRenditionPath,
  documentRenditionPdfPath,
  documentTextPath,
  downloadDocumentRenditionPdf,
  fetchAttachmentBlob,
  fetchDocumentPageBlob,
  fetchDocumentRendition,
  fetchDocumentText,
  parseDocumentFormat,
  uploadAttachment,
  type AttachmentRef,
} from './attachments'
import { authSession, resetAuthStateForTests } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import {
  ATTACHMENT_INPUT_ACCEPT,
  documentFormatBadge,
  resolveAttachmentMimeType,
  validateAttachmentFile,
} from '../components/attachments/validation'

const PNG_BYTES = Uint8Array.from(
  atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII='),
  (c) => c.charCodeAt(0),
)
const ATT_SHA = 'c'.repeat(64)
const ATT_ID = `att_${ATT_SHA}`
const ATT_URL = `/api/v1/attachments/${ATT_ID}`

function makeDocRef(overrides: Partial<AttachmentRef> = {}): AttachmentRef {
  return {
    id: ATT_ID,
    attachment_id: ATT_ID,
    sha256: ATT_SHA,
    url: ATT_URL,
    mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx,
    kind: 'document',
    bytes: 24576,
    filename: '안내서.hwpx',
    origin: 'user_upload',
    ...overrides,
  }
}

afterEach(() => {
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('9-format closed document metadata & upload contract', () => {
  it('supports every document format across parser, MIME aliases, badges, and validation', () => {
    for (const fmt of DOCUMENT_FORMATS) {
      expect(parseDocumentFormat(fmt)).toBe(fmt)
      const mime = DOCUMENT_FORMAT_WIRE_MIME[fmt]
      const ext = DOCUMENT_FORMAT_EXTENSIONS[fmt]
      expect(documentFormatOfMime(mime)).toBe(fmt)
      expect(documentFormatOfFilename(`sample${ext}`)).toBe(fmt)
      expect(documentFormatBadge(mime)).toBe(DOCUMENT_FORMAT_LABELS[fmt])
      expect(ATTACHMENT_INPUT_ACCEPT).toContain(ext)
      expect(validateAttachmentFile({ name: `sample${ext}`, type: mime, size: 1024 })).toBeNull()
      // Empty browser MIME falls back to extension for client picker validation.
      expect(validateAttachmentFile({ name: `sample${ext}`, type: '', size: 1024 })).toBeNull()
    }

    // Browser ZIP MIME on OOXML/HWPX packages passes validation, while executables stay rejected.
    expect(resolveAttachmentMimeType({ name: '안내서.hwpx', type: 'application/zip' })).toBe(DOCUMENT_FORMAT_WIRE_MIME.hwpx)
    expect(resolveAttachmentMimeType({ name: 'spec.docx', type: 'application/x-zip-compressed' })).toBe(DOCUMENT_FORMAT_WIRE_MIME.docx)
    // Exact server HWP/HWPX MIME aliases (lib/attachment_store/attachment_store.ml:176-178)
    expect(resolveAttachmentMimeType({ name: 'report.hwp', type: 'application/vnd.haansoft-hwp' })).toBe(DOCUMENT_FORMAT_WIRE_MIME.hwp)
    expect(resolveAttachmentMimeType({ name: 'report.hwp', type: 'application/x-hwp-v5' })).toBe(DOCUMENT_FORMAT_WIRE_MIME.hwp)
    expect(resolveAttachmentMimeType({ name: 'report.hwpx', type: 'application/x-hwp+zip' })).toBe(DOCUMENT_FORMAT_WIRE_MIME.hwpx)
    expect(resolveAttachmentMimeType({ name: 'report.hwpx', type: 'application/x-hwpx' })).toBe(DOCUMENT_FORMAT_WIRE_MIME.hwpx)
    expect(resolveAttachmentMimeType({ name: 'report.hwpx', type: 'application/vnd.hancom.hwpx' })).toBe(DOCUMENT_FORMAT_WIRE_MIME.hwpx)
    // Unsourced aliases are not silently accepted
    expect(documentFormatOfMime('application/haansofthwp')).toBeNull()
    expect(documentFormatOfMime('application/x-pdf')).toBeNull()
    expect(validateAttachmentFile({ name: '안내서.hwpx', type: 'application/zip', size: 4096 })).toBeNull()
    expect(validateAttachmentFile({ name: 'payload.svg', type: 'image/svg+xml', size: 100 })).toContain('보안상')
    expect(validateAttachmentFile({ name: 'evil.html', type: 'text/html', size: 100 })).toContain('보안상')
    expect(parseDocumentFormat('odt')).toBeNull()
  })

  it('uploads all 9 document formats with Content-Type: application/octet-stream (RFC §3.1)', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-doc-1' })
    const sentContentTypes: string[] = []
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      if (String(input).endsWith('/attachments/limits')) {
        return Response.json({ ok: true, data: { max_bytes: 1024, max_video_bytes: 2048 } })
      }
      const headers = init?.headers as Record<string, string>
      sentContentTypes.push(headers['Content-Type'] ?? '')
      return new Response(JSON.stringify({ ok: true, data: makeDocRef() }), {
        status: 201,
        headers: { 'Content-Type': 'application/json' },
      })
    })

    for (const fmt of DOCUMENT_FORMATS) {
      const ext = DOCUMENT_FORMAT_EXTENSIONS[fmt]
      const file = new File([new Uint8Array([1, 2, 3, 4])], `sample${ext}`, {
        type: DOCUMENT_FORMAT_WIRE_MIME[fmt],
      })
      const res = await uploadAttachment(file, { fetchImpl: fetchMock })
      expect(res.ok).toBe(true)
    }

    expect(sentContentTypes).toHaveLength(DOCUMENT_FORMATS.length)
    expect(sentContentTypes.every((ct) => ct === 'application/octet-stream')).toBe(true)
  })

  it('surfaces Korean unlock guidance for encrypted_document rejection (RFC §2)', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(
        JSON.stringify({
          ok: false,
          code: 'encrypted_document',
          error: 'encrypted document cannot be processed',
        }),
        { status: 415, headers: { 'Content-Type': 'application/json' } },
      ),
    )

    const file = new File([new Uint8Array([0xd0, 0xcf, 0x11, 0xe0])], 'locked.hwp', {
      type: DOCUMENT_FORMAT_WIRE_MIME.hwp,
    })
    const res = await uploadAttachment(file, { fetchImpl: fetchMock })
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error.code).toBe('encrypted_document')
      expect(res.error.message).toContain('암호를 푼 뒤 다시 올려 주세요')
    }
  })
})

describe('document rendition decoders and HTTP API helpers', () => {
  it('builds canonical rendition URLs and rejects invalid ids or page numbers', () => {
    expect(documentRenditionPath(ATT_ID)).toBe(`${ATT_URL}/rendition`)
    expect(documentPagePath(ATT_ID, 1, 320)).toBe(`${ATT_URL}/pages/1?max_px=320`)
    expect(documentPagePath(ATT_ID, 2)).toBe(`${ATT_URL}/pages/2`)
    expect(documentPagePath(ATT_ID, 0)).toBeNull()
    expect(documentRenditionPdfPath(ATT_ID, true)).toBe(`${ATT_URL}/rendition.pdf?download=1`)
    expect(documentTextPath(ATT_ID)).toBe(`${ATT_URL}/text`)
    expect(documentRenditionPath('bad-id')).toBeNull()
  })

  it('strictly decodes rendered (from_pdf & prerendered), refused, and unavailable outcomes', () => {
    const renderedDocx = decodeDocumentRenditionOutcome({
      ok: true,
      data: {
        status: 'rendered',
        rendition: {
          source_sha256: ATT_SHA,
          renderer: { runtime: 'docker', image_digest: 'sha256:abc', revision: '1' },
          format: 'docx',
          page_count: 2,
          pages: {
            kind: 'from_pdf',
            boxes: [
              { index: 1, width_pt: 595, height_pt: 842 },
              { index: 2, width_pt: 595, height_pt: 842 },
            ],
            first: { index: 1, png_sha256: '1'.repeat(64), width_px: 900, height_px: 1270 },
          },
          pdf: { kind: 'ready', sha256: '2'.repeat(64) },
          text: { kind: 'extracted', sha256: '3'.repeat(64) },
        },
      },
    })
    expect(renderedDocx?.status).toBe('rendered')
    if (renderedDocx?.status === 'rendered') {
      expect(renderedDocx.rendition.format).toBe('docx')
      expect(renderedDocx.rendition.page_count).toBe(2)
    }

    const renderedHwpx = decodeDocumentRenditionOutcome({
      status: 'rendered',
      rendition: {
        source_sha256: ATT_SHA,
        renderer: { runtime: 'apple_container', image_digest: 'sha256:def', revision: '2' },
        format: 'hwpx',
        page_count: 1,
        pages: {
          kind: 'prerendered',
          images: [{ index: 1, png_sha256: '4'.repeat(64), width_px: 910, height_px: 1280 }],
        },
        pdf: { kind: 'on_request' },
        text: { kind: 'extracted', sha256: '5'.repeat(64) },
      },
    })
    expect(renderedHwpx?.status).toBe('rendered')

    const missing = decodeDocumentRenditionOutcome({
      ok: true,
      data: {
        status: 'unavailable',
        unavailable: { kind: 'image_missing', setup_command: DOCUMENT_RENDERER_SETUP_COMMAND },
      },
    })
    expect(missing).toEqual({
      status: 'unavailable',
      unavailable: { kind: 'image_missing', setup_command: DOCUMENT_RENDERER_SETUP_COMMAND },
    })

    const refused = decodeDocumentRenditionOutcome({
      status: 'refused',
      refusal: { kind: 'corrupt', evidence: 'truncated stream' },
    })
    expect(refused).toEqual({
      status: 'refused',
      refusal: { kind: 'corrupt', evidence: 'truncated stream' },
    })

    // Unknown status, unknown format, mismatched page_count, or missing setup_command returns null (strict_parse_no_default).
    expect(decodeDocumentRenditionOutcome({ status: 'unknown' })).toBeNull()
    expect(
      decodeDocumentRenditionOutcome({
        status: 'unavailable',
        unavailable: { kind: 'image_missing' },
      }),
    ).toBeNull()
    expect(
      decodeDocumentRenditionOutcome({
        status: 'rendered',
        rendition: {
          source_sha256: ATT_SHA,
          renderer: { runtime: 'docker', image_digest: 'sha256:abc', revision: '1' },
          format: 'docx',
          page_count: 5,
          pages: {
            kind: 'from_pdf',
            boxes: [{ index: 1, width_pt: 595, height_pt: 842 }],
            first: { index: 1, png_sha256: '1'.repeat(64), width_px: 900, height_px: 1270 },
          },
          pdf: { kind: 'ready', sha256: '2'.repeat(64) },
          text: { kind: 'extracted', sha256: '3'.repeat(64) },
        },
      }),
    ).toBeNull()
    expect(
      decodeDocumentRenditionOutcome({
        status: 'rendered',
        rendition: {
          source_sha256: ATT_SHA,
          renderer: { runtime: 'docker', image_digest: 'sha256:abc', revision: '1' },
          format: 'odt',
          page_count: 1,
          pages: { kind: 'prerendered', images: [] },
          pdf: { kind: 'on_request' },
          text: { kind: 'builtin_pdf_reader' },
        },
      }),
    ).toBeNull()
  })

  it('fetches rendition, page PNG, PDF download (appending .pdf), and extracted markdown with same-origin cookie auth', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const requestedUrls: string[] = []
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      requestedUrls.push(url)
      const headers = (init?.headers ?? {}) as Record<string, string>
      expect(init?.credentials).toBe('same-origin')
      expect(headers.Authorization).toBeUndefined()
      if (url.endsWith('/rendition')) {
        return new Response(
          JSON.stringify({
            ok: true,
            data: {
              status: 'rendered',
              rendition: {
                source_sha256: ATT_SHA,
                renderer: { runtime: 'docker', image_digest: 'sha256:abc', revision: '1' },
                format: 'hwpx',
                page_count: 1,
                pages: {
                  kind: 'prerendered',
                  images: [{ index: 1, png_sha256: '4'.repeat(64), width_px: 910, height_px: 1280 }],
                },
                pdf: { kind: 'on_request' },
                text: { kind: 'extracted', sha256: '5'.repeat(64) },
              },
            },
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      if (url.includes('/pages/1')) {
        return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
      }
      if (url.includes('/rendition.pdf')) {
        return new Response(new Uint8Array([0x25, 0x50, 0x44, 0x46]), {
          status: 200,
          headers: { 'Content-Type': 'application/pdf' },
        })
      }
      return new Response('## 1쪽\n\n한글 본문', {
        status: 200,
        headers: { 'Content-Type': 'text/markdown; charset=utf-8' },
      })
    })

    const createObjectURL = vi.fn(() => 'blob:mock-pdf')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const doc = makeDocRef()
    const rend = await fetchDocumentRendition(doc, { fetchImpl: fetchMock })
    expect(rend.ok).toBe(true)

    const page = await fetchDocumentPageBlob(doc, 1, { maxPx: 320, fetchImpl: fetchMock })
    expect(page.ok).toBe(true)

    const clickedDownloads: string[] = []
    const origClick = HTMLAnchorElement.prototype.click
    HTMLAnchorElement.prototype.click = function clickStub(this: HTMLAnchorElement) {
      clickedDownloads.push(this.download)
    }
    try {
      const pdf = await downloadDocumentRenditionPdf(doc, { fetchImpl: fetchMock })
      expect(pdf.ok).toBe(true)
      expect(clickedDownloads).toEqual(['안내서.hwpx.pdf'])
    } finally {
      HTMLAnchorElement.prototype.click = origClick
    }

    const text = await fetchDocumentText(doc, { fetchImpl: fetchMock })
    expect(text.ok).toBe(true)
    if (text.ok) expect(text.value).toBe('## 1쪽\n\n한글 본문')

    expect(requestedUrls).toEqual([
      `${window.location.origin}${ATT_URL}/rendition`,
      `${window.location.origin}${ATT_URL}/pages/1?max_px=320`,
      `${window.location.origin}${ATT_URL}/rendition.pdf?download=1`,
      `${window.location.origin}${ATT_URL}/text`,
    ])
  })

  it('answers with a failure when the connection breaks after the headers', async () => {
    const brokenBody = (contentType: string, onRead?: () => void) => new Response(
      new ReadableStream({
        start: (body) => body.enqueue(PNG_BYTES),
        pull: (body) => {
          onRead?.()
          body.error(new TypeError('network error'))
        },
      }, { highWaterMark: 0 }),
      { status: 200, headers: { 'Content-Type': contentType } },
    )
    const doc = makeDocRef()

    const answers = await Promise.all([
      fetchAttachmentBlob(doc.url, { fetchImpl: async () => brokenBody('audio/mpeg') }),
      fetchDocumentPageBlob(doc, 1, { fetchImpl: async () => brokenBody('image/png') }),
      downloadDocumentRenditionPdf(doc, { fetchImpl: async () => brokenBody('application/pdf') }),
      fetchDocumentText(doc, { fetchImpl: async () => brokenBody('text/markdown') }),
    ])
    for (const answer of answers) {
      expect(answer).toMatchObject({ ok: false, error: { kind: 'network', retryable: true } })
    }

    const closed = new AbortController()
    const left = await fetchDocumentPageBlob(doc, 1, {
      signal: closed.signal,
      fetchImpl: async () => brokenBody('image/png', () => closed.abort()),
    })
    expect(left).toMatchObject({ ok: false, error: { kind: 'aborted' } })
  })
})
