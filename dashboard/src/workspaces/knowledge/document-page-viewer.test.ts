// @vitest-environment jsdom

import { cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  DOCUMENT_FORMAT_WIRE_MIME,
  DOCUMENT_RENDERER_MISSING_MESSAGE,
  DOCUMENT_RENDERER_SETUP_COMMAND,
  type AttachmentRef,
} from '../../api/attachments'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import { bumpSessionEpoch, currentSessionEpoch, resolveWorkspaceUrl } from '../../core/auth'
import {
  DocumentPageViewerHost,
  DocumentPageViewerModal,
  DocumentPreviewCard,
  closeDocumentPageViewer,
  openDocumentPageViewer,
} from './document-page-viewer'

const PNG_BYTES = Uint8Array.from(
  atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII='),
  (c) => c.charCodeAt(0),
)
const ATT_SHA = 'd'.repeat(64)
const ATT_ID = `att_${ATT_SHA}`
const ATT_URL = `/api/v1/attachments/${ATT_ID}`

function makeDocAttachment(overrides: Partial<AttachmentRef> = {}): AttachmentRef {
  return {
    id: ATT_ID,
    attachment_id: ATT_ID,
    sha256: ATT_SHA,
    url: ATT_URL,
    mime_type: DOCUMENT_FORMAT_WIRE_MIME.docx,
    kind: 'document',
    bytes: 48_000,
    filename: 'architecture-plan.docx',
    origin: 'user_upload',
    ...overrides,
  }
}

function makeRenderedPayload(format: 'docx' | 'pdf' = 'docx', pageCount = 3) {
  return {
    ok: true,
    data: {
      status: 'rendered',
      rendition: {
        source_sha256: ATT_SHA,
        renderer: { runtime: 'docker', image_digest: 'sha256:1234', revision: '1' },
        format,
        page_count: pageCount,
        pages: {
          kind: 'from_pdf',
          boxes: Array.from({ length: pageCount }, (_, i) => ({
            index: i + 1,
            width_pt: 595,
            height_pt: 842,
          })),
          first: { index: 1, png_sha256: '1'.repeat(64), width_px: 900, height_px: 1270 },
        },
        pdf: { kind: 'ready', sha256: '2'.repeat(64) },
        text: format === 'pdf'
          ? { kind: 'builtin_pdf_reader' }
          : { kind: 'extracted', sha256: '3'.repeat(64) },
      },
    },
  }
}

afterEach(() => {
  closeDocumentPageViewer()
  cleanup()
  vi.unstubAllGlobals()
})

describe('<DocumentPreviewCard>', () => {
  it('fetches /rendition + /pages/1?max_px=320 thumbnail, shows format badge & page count, and opens viewer on click', async () => {
    const requestedUrls: string[] = []
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 4)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    let seq = 0
    const createObjectURL = vi.fn(() => `blob:thumb-${++seq}`)
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const onOpen = vi.fn()
    const doc = makeDocAttachment()
    const view = render(html`
      <${DocumentPreviewCard} attachment=${doc} onOpenViewer=${onOpen} fetchImpl=${fetchMock} />
    `)

    await waitFor(() => {
      expect(view.getByText('4쪽')).toBeTruthy()
      const img = view.container.querySelector('img')
      expect(img?.getAttribute('src')).toBe('blob:thumb-1')
    })

    expect(view.getByText('DOCX')).toBeTruthy()
    expect(requestedUrls).toEqual([
      `${window.location.origin}${ATT_URL}/rendition`,
      `${window.location.origin}${ATT_URL}/pages/1?max_px=320`,
    ])

    fireEvent.click(view.getByRole('button', { name: '페이지 보기' }))
    expect(onOpen).toHaveBeenCalledWith(doc)

    view.unmount()
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:thumb-1')
  })

  it('shows installation message, copyable setup command, and original download when renderer image is missing', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(
        JSON.stringify({
          ok: true,
          data: {
            status: 'unavailable',
            unavailable: { kind: 'image_missing', setup_command: DOCUMENT_RENDERER_SETUP_COMMAND },
          },
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    )
    const writeText = vi.fn(async () => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })

    const view = render(html`
      <${DocumentPreviewCard}
        attachment=${makeDocAttachment({ filename: '공문.hwp', mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwp })}
        fetchImpl=${fetchMock}
      />
    `)

    const banner = await view.findByTestId('document-renderer-missing')
    expect(banner.textContent).toContain(DOCUMENT_RENDERER_MISSING_MESSAGE)
    expect(banner.textContent).toContain(DOCUMENT_RENDERER_SETUP_COMMAND)
    expect(view.container.querySelector('.dpv-format-badge')?.textContent).toBe('HWP')
    expect(view.getByRole('button', { name: '원본 다운로드' })).toBeTruthy()

    fireEvent.click(view.getByRole('button', { name: '명령 복사' }))
    await waitFor(() => {
      expect(writeText).toHaveBeenCalledWith(DOCUMENT_RENDERER_SETUP_COMMAND)
    })
  })

  it('shows refusal banner with evidence when document is corrupt', async () => {
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(
        JSON.stringify({
          ok: true,
          data: {
            status: 'refused',
            refusal: { kind: 'corrupt', evidence: 'invalid zip central directory' },
          },
        }),
        { status: 200, headers: { 'Content-Type': 'application/json' } },
      ),
    )

    const view = render(html`
      <${DocumentPreviewCard} attachment=${makeDocAttachment()} fetchImpl=${fetchMock} />
    `)

    const banner = await view.findByTestId('document-refused-banner')
    expect(banner.textContent).toContain('invalid zip central directory')
  })
})

describe('<DocumentPageViewerModal> & <DocumentPageViewerHost>', () => {
  it('lazy-loads only visible pages via IntersectionObserver, loads extracted text for DOCX, and closes on Escape', async () => {
    let observerCallback: IntersectionObserverCallback | null = null
    const observedElements: Element[] = []
    class FakeIntersectionObserver {
      constructor(cb: IntersectionObserverCallback) {
        observerCallback = cb
      }
      observe(el: Element) {
        observedElements.push(el)
      }
      unobserve() {}
      disconnect() {}
    }
    vi.stubGlobal('IntersectionObserver', FakeIntersectionObserver)

    const requestedUrls: string[] = []
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      requestedUrls.push(url)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 3)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/pages/')) {
        return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
      }
      if (url.endsWith('/text')) {
        return new Response('# Architecture Plan\n\nSection 1', {
          status: 200,
          headers: { 'Content-Type': 'text/markdown; charset=utf-8' },
        })
      }
      return new Response(new Uint8Array([0x25, 0x50, 0x44, 0x46]), {
        status: 200,
        headers: { 'Content-Type': 'application/pdf' },
      })
    })
    let seq = 0
    const createObjectURL = vi.fn(() => `blob:page-${++seq}`)
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const onClose = vi.fn()
    const view = render(html`
      <${DocumentPageViewerModal}
        attachment=${makeDocAttachment()}
        onClose=${onClose}
        fetchImpl=${fetchMock}
      />
    `)

    // Page 1 loads eagerly; pages 2 and 3 wait for IntersectionObserver.
    await waitFor(() => {
      const slot1 = view.getByTestId('document-page-slot-1')
      expect(slot1.querySelector('img')?.getAttribute('src')).toBe('blob:page-1')
    })
    expect(requestedUrls.some((u) => u.includes('/pages/2'))).toBe(false)
    expect(requestedUrls.some((u) => u.includes('/pages/3'))).toBe(false)

    // Intersecting page 2 triggers lazy fetch of /pages/2 only.
    const slot2El = view.getByTestId('document-page-slot-2')
    expect(observedElements.length).toBe(3)
    observerCallback!(
      [{ isIntersecting: true, target: slot2El } as unknown as IntersectionObserverEntry],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(slot2El.querySelector('img')?.getAttribute('src')).toBe('blob:page-2')
    })
    expect(requestedUrls.some((u) => u.includes('/pages/3'))).toBe(false)

    // Extracted text drawer toggles open for non-PDF document.
    fireEvent.click(view.getByRole('button', { name: '추출 텍스트' }))
    const drawer = await view.findByTestId('dpv-text-drawer')
    await waitFor(() => {
      expect(drawer.textContent).toContain('# Architecture Plan')
    })

    // Escape closes modal and unmount revokes page object URLs.
    fireEvent.keyDown(window, { key: 'Escape' })
    expect(onClose).toHaveBeenCalledTimes(1)

    view.unmount()
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:page-1')
    expect(revokeObjectURL).toHaveBeenCalledWith('blob:page-2')
  })

  it('hides extracted text toggle for PDF documents (RFC §3.4)', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('pdf', 1)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    const createObjectURL = vi.fn(() => 'blob:pdf-page-1')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const view = render(html`
      <${DocumentPageViewerModal}
        attachment=${makeDocAttachment({ filename: 'spec.pdf', mime_type: DOCUMENT_FORMAT_WIRE_MIME.pdf })}
        onClose=${() => {}}
        fetchImpl=${fetchMock}
      />
    `)

    await waitFor(() => {
      expect(view.getByTestId('dpv-page-counter').textContent).toContain('1 / 1쪽')
    })
    expect(view.queryByRole('button', { name: '추출 텍스트' })).toBeNull()
  })

  it('mounts and unmounts through <DocumentPageViewerHost> via open/close signals', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal(
      'fetch',
      vi.fn<typeof fetch>(async () =>
        new Response(
          JSON.stringify({
            ok: true,
            data: {
              status: 'unavailable',
              unavailable: { kind: 'image_missing', setup_command: DOCUMENT_RENDERER_SETUP_COMMAND },
            },
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        ),
      ),
    )

    const view = render(html`<${DocumentPageViewerHost} />`)
    expect(view.queryByTestId('document-page-viewer-dialog')).toBeNull()

    openDocumentPageViewer(makeDocAttachment())
    const dialog = await view.findByTestId('document-page-viewer-dialog')
    expect(dialog).toBeTruthy()
    await waitFor(() => {
      expect(document.activeElement).toBe(dialog)
    })

    bumpSessionEpoch()
    await waitFor(() => {
      expect(view.queryByTestId('document-page-viewer-dialog')).toBeNull()
    })
  })

  it('recovers extracted text drawer cleanly after modal reload retry', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    let renditionAttempt = 0
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        renditionAttempt += 1
        if (renditionAttempt === 1) {
          return new Response(
            JSON.stringify({
              ok: true,
              data: { status: 'unavailable', unavailable: { kind: 'timed_out' } },
            }),
            { status: 200, headers: { 'Content-Type': 'application/json' } },
          )
        }
        return new Response(JSON.stringify(makeRenderedPayload('docx', 1)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.endsWith('/text')) {
        return new Response('## Recovered Text', {
          status: 200,
          headers: { 'Content-Type': 'text/markdown; charset=utf-8' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    const createObjectURL = vi.fn(() => 'blob:retry-page-1')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const view = render(html`
      <${DocumentPageViewerModal}
        attachment=${makeDocAttachment()}
        onClose=${() => {}}
        fetchImpl=${fetchMock}
      />
    `)

    const retryBtn = await view.findByRole('button', { name: '다시 시도' })
    fireEvent.click(retryBtn)

    const textToggle = await view.findByRole('button', { name: '추출 텍스트' })
    fireEvent.click(textToggle)
    const drawer = await view.findByTestId('dpv-text-drawer')
    await waitFor(() => {
      expect(drawer.textContent).toContain('## Recovered Text')
    })
  })

  it('defers card /rendition fetch until IntersectionObserver reports card in view', async () => {
    let observerCallback: IntersectionObserverCallback | null = null
    let observedTarget: Element | null = null
    class LazyCardObserver {
      constructor(cb: IntersectionObserverCallback) {
        observerCallback = cb
      }
      observe(el: Element) {
        observedTarget = el
      }
      unobserve() {}
      disconnect() {}
    }
    vi.stubGlobal('IntersectionObserver', LazyCardObserver)

    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 2)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:lazy-card-thumb'),
        revokeObjectURL: vi.fn(),
      }),
    )

    const view = render(html`<${DocumentPreviewCard} attachment=${makeDocAttachment()} fetchImpl=${fetchMock} />`)
    expect(observedTarget).not.toBeNull()
    expect(fetchMock).not.toHaveBeenCalled()

    observerCallback!(
      [{ isIntersecting: true, target: observedTarget! } as unknown as IntersectionObserverEntry],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(view.getByText('2쪽')).toBeTruthy()
    })
    expect(fetchMock).toHaveBeenCalledTimes(2)
  })

  it('renders <DocumentPreviewCard> inside <AttachmentGallery> and opens <DocumentPageViewerHost> modal on click', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 2)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal('fetch', fetchMock)
    let seq = 0
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => `blob:gallery-${++seq}`),
        revokeObjectURL: vi.fn(),
      }),
    )

    const hwpxDoc = makeDocAttachment({
      filename: '기안서.hwpx',
      mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx,
    })
    const view = render(html`
      <div>
        <${AttachmentGallery} attachments=${[hwpxDoc]} workspaceEpoch=${currentSessionEpoch()} />
        <${DocumentPageViewerHost} fetchImpl=${fetchMock} />
      </div>
    `)

    const card = await view.findByTestId('document-preview-card')
    expect(card.textContent).toContain('HWPX')
    expect(card.textContent).toContain('기안서.hwpx')
    await waitFor(() => {
      expect(card.textContent).toContain('2쪽')
    })

    fireEvent.click(view.getByRole('button', { name: '페이지 보기' }))
    const dialog = await view.findByTestId('document-page-viewer-dialog')
    expect(dialog.textContent).toContain('기안서.hwpx')
    await waitFor(() => {
      const slot1 = view.getByTestId('document-page-slot-1')
      expect(slot1.querySelector('img')).not.toBeNull()
    })
  })

  it('caps simultaneous in-flight page fetches in <DocumentPageViewerModal> to 2', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    let inFlight = 0
    let maxInFlight = 0
    const pendingResolvers: Array<() => void> = []

    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 5)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      inFlight += 1
      if (inFlight > maxInFlight) maxInFlight = inFlight
      await new Promise<void>((resolve) => {
        pendingResolvers.push(() => {
          inFlight -= 1
          resolve()
        })
      })
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    let seq = 0
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => `blob:capped-${++seq}`),
        revokeObjectURL: vi.fn(),
      }),
    )

    const view = render(html`
      <${DocumentPageViewerModal}
        attachment=${makeDocAttachment()}
        onClose=${() => {}}
        fetchImpl=${fetchMock}
      />
    `)

    await waitFor(() => {
      expect(pendingResolvers.length).toBe(2)
    })
    expect(maxInFlight).toBe(2)

    // Drain queued page fetches batch by batch and verify cap is never exceeded.
    while (view.container.querySelectorAll('.dpv-page-img').length < 5) {
      const release = pendingResolvers.shift()
      if (release) release()
      await new Promise((r) => setTimeout(r, 10))
    }
    expect(maxInFlight).toBeLessThanOrEqual(2)
  })

  it('preserves PDF attachment origin metadata and working ID/URL copy buttons via <AttachmentGallery>', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('pdf', 2)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal('fetch', fetchMock)
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:pdf-origin-thumb'),
        revokeObjectURL: vi.fn(),
      }),
    )
    const writeText = vi.fn(async () => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })

    const pdfDoc = makeDocAttachment({
      filename: 'quarterly-report.pdf',
      mime_type: DOCUMENT_FORMAT_WIRE_MIME.pdf,
      origin: 'model_generated',
    })
    const view = render(html`
      <${AttachmentGallery} attachments=${[pdfDoc]} workspaceEpoch=${currentSessionEpoch()} />
    `)

    const card = await view.findByTestId('document-preview-card')
    expect(card.textContent).toContain('PDF')
    expect(card.textContent).toContain('quarterly-report.pdf')
    expect(card.textContent).toContain('application/pdf')
    expect(card.textContent).toContain('모델 생성')

    fireEvent.click(view.getByRole('button', { name: 'ID 복사' }))
    await waitFor(() => {
      expect(writeText).toHaveBeenCalledWith(pdfDoc.attachment_id)
      expect(view.getByRole('button', { name: 'ID 복사됨' })).toBeTruthy()
    })

    fireEvent.click(view.getByRole('button', { name: 'URL 복사' }))
    await waitFor(() => {
      expect(writeText).toHaveBeenCalledWith(resolveWorkspaceUrl(pdfDoc.url))
      expect(view.getByRole('button', { name: 'URL 복사됨' })).toBeTruthy()
    })
  })
})
