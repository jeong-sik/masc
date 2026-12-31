// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  DOCUMENT_FORMAT_WIRE_MIME,
  DOCUMENT_RENDERER_MISSING_MESSAGE,
  DOCUMENT_RENDERER_SETUP_COMMAND,
  type AttachmentRef,
} from '../../api/attachments'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import { bumpSessionEpoch, currentSessionEpoch, resolveWorkspaceUrl, authSession } from '../../core/auth'
import { currentRoute, resetRouterForTests } from '../../routes/router'
import { shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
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
  authSession.value = { kind: 'probing' }
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('<DocumentPreviewCard>', () => {
  it('downloads the original shared document without using rendition, draft, or HWP edit', async () => {
    authSession.value = { ...makeSignedInSession({ role: 'admin' }), contentAccess: 'shared_read_only' }
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => 'blob:shared-document'),
      revokeObjectURL: vi.fn(),
    }))
    const attachment = makeDocAttachment({ filename: 'shared.hwpx', mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx })
    const fetchMock = vi.fn<typeof fetch>(async () => new Response('document bytes', { status: 200 }))
    const view = render(html`<${DocumentPreviewCard} attachment=${attachment} fetchImpl=${fetchMock} />`)

    expect(view.queryByRole('button', { name: '페이지 보기' })).toBeNull()
    expect(view.queryByTestId('dpv-import-draft-btn')).toBeNull()
    expect(view.queryByTestId('dpv-edit-hwp-btn')).toBeNull()
    expect(fetchMock).not.toHaveBeenCalled()

    fireEvent.click(view.getByRole('button', { name: '원본 다운로드' }))
    await waitFor(() => expect(view.queryByRole('button', { name: '원본 다운로드' })).not.toBeNull())
    expect(fetchMock.mock.calls.map(([input]) => String(input))).toEqual([`${window.location.origin}${ATT_URL}?download=1`])
  })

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
    const observers: Array<{
      readonly rootMargin: string
      readonly cb: IntersectionObserverCallback
      readonly elements: Element[]
    }> = []
    class FakeIntersectionObserver {
      private readonly record: {
        readonly rootMargin: string
        readonly cb: IntersectionObserverCallback
        readonly elements: Element[]
      }
      constructor(cb: IntersectionObserverCallback, options?: IntersectionObserverInit) {
        this.record = { rootMargin: options?.rootMargin ?? '0px', cb, elements: [] }
        observers.push(this.record)
      }
      observe(el: Element) {
        this.record.elements.push(el)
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

    // Prefetch observer (320px margin) triggers lazy fetch of /pages/2 without altering active page 1.
    const slot2El = view.getByTestId('document-page-slot-2')
    const prefetchObserver = observers.find((o) => o.rootMargin === '320px 0px')
    const activeObserver = observers.find((o) => o.rootMargin === '0px')
    expect(prefetchObserver?.elements.length).toBe(3)
    expect(activeObserver?.elements.length).toBe(3)
    prefetchObserver!.cb(
      [{ isIntersecting: true, target: slot2El } as unknown as IntersectionObserverEntry],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(slot2El.querySelector('img')?.getAttribute('src')).toBe('blob:page-2')
    })
    expect(view.getByTestId('dpv-page-counter').textContent).toContain('1 / 3쪽')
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

  it('traps Tab/Shift+Tab inside the viewer dialog and restores focus to the trigger on Escape', async () => {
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

    const view = render(html`
      <div>
        <button type="button" data-testid="dpv-bg-before">이전 배경 버튼</button>
        <button type="button" data-testid="dpv-trigger" onClick=${() => openDocumentPageViewer(makeDocAttachment())}>
          열기
        </button>
        <button type="button" data-testid="dpv-bg-after">다음 배경 버튼</button>
        <${DocumentPageViewerHost} />
      </div>
    `)

    const trigger = view.getByTestId('dpv-trigger') as HTMLButtonElement
    trigger.focus()
    expect(document.activeElement).toBe(trigger)

    fireEvent.click(trigger)
    const dialog = await view.findByTestId('document-page-viewer-dialog')
    await waitFor(() => {
      expect(document.activeElement).toBe(dialog)
    })
    await view.findByRole('button', { name: '명령 복사' })

    const tabbables = Array.from(dialog.querySelectorAll<HTMLButtonElement>('button:not(:disabled)'))
    expect(tabbables.length).toBeGreaterThanOrEqual(2)
    const first = tabbables[0]!
    const last = tabbables[tabbables.length - 1]!

    fireEvent.keyDown(dialog, { key: 'Tab', shiftKey: true })
    expect(document.activeElement).toBe(last)

    fireEvent.keyDown(last, { key: 'Tab' })
    expect(document.activeElement).toBe(first)

    fireEvent.keyDown(first, { key: 'Tab', shiftKey: true })
    expect(document.activeElement).toBe(last)

    fireEvent.keyDown(window, { key: 'Escape' })
    await waitFor(() => {
      expect(view.queryByTestId('document-page-viewer-dialog')).toBeNull()
    })
    expect(document.activeElement).toBe(trigger)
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
    const alert = view.getByRole('alert')
    expect(alert.contains(retryBtn)).toBe(false)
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

  it('keeps active page tracking decoupled from the 320px prefetch margin on 다음/이전 navigation and scroll', async () => {
    const observers: Array<{
      readonly rootMargin: string
      readonly cb: IntersectionObserverCallback
      readonly elements: Element[]
    }> = []
    class DualObserver {
      private readonly record: {
        readonly rootMargin: string
        readonly cb: IntersectionObserverCallback
        readonly elements: Element[]
      }
      constructor(cb: IntersectionObserverCallback, options?: IntersectionObserverInit) {
        this.record = { rootMargin: options?.rootMargin ?? '0px', cb, elements: [] }
        observers.push(this.record)
      }
      observe(el: Element) {
        this.record.elements.push(el)
      }
      unobserve() {}
      disconnect() {}
    }
    vi.stubGlobal('IntersectionObserver', DualObserver)

    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 3)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    let seq = 0
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => `blob:nav-${++seq}`),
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

    const slot1 = await view.findByTestId('document-page-slot-1')
    const slot2 = view.getByTestId('document-page-slot-2')
    const slot3 = view.getByTestId('document-page-slot-3')
    const scrollSpies = new Map<number, ReturnType<typeof vi.fn<Element['scrollIntoView']>>>([
      [1, vi.fn<Element['scrollIntoView']>()],
      [2, vi.fn<Element['scrollIntoView']>()],
      [3, vi.fn<Element['scrollIntoView']>()],
    ])
    slot1.scrollIntoView = scrollSpies.get(1)!
    slot2.scrollIntoView = scrollSpies.get(2)!
    slot3.scrollIntoView = scrollSpies.get(3)!

    await waitFor(() => {
      expect(observers.find((o) => o.rootMargin === '320px 0px')?.elements.length).toBe(3)
      expect(observers.find((o) => o.rootMargin === '0px')?.elements.length).toBe(3)
    })
    const prefetchObserver = observers.find((o) => o.rootMargin === '320px 0px')!
    const activeObserver = observers.find((o) => o.rootMargin === '0px')!

    // Initial state at page 1: page 1 visible in viewport and prefetch zone.
    activeObserver.cb(
      [
        {
          isIntersecting: true,
          intersectionRatio: 0.7,
          intersectionRect: { height: 780 },
          target: slot1,
        } as unknown as IntersectionObserverEntry,
      ],
      {} as IntersectionObserver,
    )
    expect(view.getByTestId('dpv-page-counter').textContent).toContain('1 / 3쪽')

    // Click 다음 -> page 2. Previous page 1 still sits inside the 320px prefetch margin
    // (gap is 20px), while only page 2 intersects the 0px viewport.
    const nextBtn = view.getByRole('button', { name: '다음' })
    const prevBtn = view.getByRole('button', { name: '이전' })
    fireEvent.click(nextBtn)
    expect(scrollSpies.get(2)).toHaveBeenCalledTimes(1)

    prefetchObserver.cb(
      [
        { isIntersecting: true, target: slot1 } as unknown as IntersectionObserverEntry,
        { isIntersecting: true, target: slot2 } as unknown as IntersectionObserverEntry,
      ],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(view.getByTestId('dpv-page-counter').textContent).toContain('2 / 3쪽')
    })

    activeObserver.cb(
      [
        {
          isIntersecting: false,
          intersectionRatio: 0,
          intersectionRect: { height: 0 },
          target: slot1,
        } as unknown as IntersectionObserverEntry,
        {
          isIntersecting: true,
          intersectionRatio: 0.7,
          intersectionRect: { height: 780 },
          target: slot2,
        } as unknown as IntersectionObserverEntry,
      ],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(view.getByTestId('dpv-page-counter').textContent).toContain('2 / 3쪽')
    })

    // Second click on 다음 must advance to page 3 (not get stuck on page 2).
    fireEvent.click(nextBtn)
    expect(scrollSpies.get(3)).toHaveBeenCalledTimes(1)
    prefetchObserver.cb(
      [
        { isIntersecting: true, target: slot2 } as unknown as IntersectionObserverEntry,
        { isIntersecting: true, target: slot3 } as unknown as IntersectionObserverEntry,
      ],
      {} as IntersectionObserver,
    )
    activeObserver.cb(
      [
        {
          isIntersecting: false,
          intersectionRatio: 0,
          intersectionRect: { height: 0 },
          target: slot2,
        } as unknown as IntersectionObserverEntry,
        {
          isIntersecting: true,
          intersectionRatio: 0.7,
          intersectionRect: { height: 780 },
          target: slot3,
        } as unknown as IntersectionObserverEntry,
      ],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(view.getByTestId('dpv-page-counter').textContent).toContain('3 / 3쪽')
    })

    // Clicking 이전 from page 3 must go to page 2 (not skip to page 1).
    fireEvent.click(prevBtn)
    expect(scrollSpies.get(2)).toHaveBeenCalledTimes(2)
    expect(scrollSpies.get(1)).toHaveBeenCalledTimes(0)
    await waitFor(() => {
      expect(view.getByTestId('dpv-page-counter').textContent).toContain('2 / 3쪽')
    })

    // Direct scroll picks the page with the largest visible viewport overlap.
    activeObserver.cb(
      [
        {
          isIntersecting: false,
          intersectionRatio: 0,
          intersectionRect: { height: 0 },
          target: slot3,
        } as unknown as IntersectionObserverEntry,
        {
          isIntersecting: true,
          intersectionRatio: 0.12,
          intersectionRect: { height: 140 },
          target: slot1,
        } as unknown as IntersectionObserverEntry,
        {
          isIntersecting: true,
          intersectionRatio: 0.55,
          intersectionRect: { height: 620 },
          target: slot2,
        } as unknown as IntersectionObserverEntry,
      ],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(view.getByTestId('dpv-page-counter').textContent).toContain('2 / 3쪽')
    })

    activeObserver.cb(
      [
        {
          isIntersecting: true,
          intersectionRatio: 0.52,
          intersectionRect: { height: 600 },
          target: slot1,
        } as unknown as IntersectionObserverEntry,
        {
          isIntersecting: true,
          intersectionRatio: 0.14,
          intersectionRect: { height: 160 },
          target: slot2,
        } as unknown as IntersectionObserverEntry,
      ],
      {} as IntersectionObserver,
    )
    await waitFor(() => {
      expect(view.getByTestId('dpv-page-counter').textContent).toContain('1 / 3쪽')
    })
  })
})

describe('<DocumentPreviewCard> RBAC Zero-404, Import to Draft & Lazy HWP Edit', () => {
  function setLocalAdmin(accountId: string) {
    authSession.value = makeSignedInSession({ accountId, role: 'admin' })
    bumpSessionEpoch()
  }

  it('gates 「초안으로 가져오기」 on Admin and 「HWP 편집」 on Member for HWP/HWPX only', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const renderedFetch = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 1)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:rbac-thumb'),
        revokeObjectURL: vi.fn(),
      }),
    )

    const hwpxDoc = makeDocAttachment({ filename: '기안.hwpx', mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx })
    const pdfDoc = makeDocAttachment({ filename: '보고서.pdf', mime_type: DOCUMENT_FORMAT_WIRE_MIME.pdf })

    // 1. Admin on HWPX: both import and HWP edit shown
    authSession.value = makeSignedInSession({ accountId: 'acct-admin', role: 'admin' })
    const adminView = render(html`<${DocumentPreviewCard} attachment=${hwpxDoc} fetchImpl=${renderedFetch} />`)
    expect(adminView.queryByTestId('dpv-import-draft-btn')).not.toBeNull()
    expect(adminView.queryByTestId('dpv-edit-hwp-btn')).not.toBeNull()
    adminView.unmount()

    // 2. Worker on HWPX: HWP edit allowed, import hidden
    authSession.value = makeSignedInSession({ accountId: 'acct-worker', role: 'worker' })
    const workerView = render(html`<${DocumentPreviewCard} attachment=${hwpxDoc} fetchImpl=${renderedFetch} />`)
    expect(workerView.queryByTestId('dpv-import-draft-btn')).toBeNull()
    expect(workerView.queryByTestId('dpv-edit-hwp-btn')).not.toBeNull()
    workerView.unmount()

    // 3. Player on HWPX: neither shown
    authSession.value = makePlayerSession()
    const playerView = render(html`<${DocumentPreviewCard} attachment=${hwpxDoc} fetchImpl=${renderedFetch} />`)
    expect(playerView.queryByTestId('dpv-import-draft-btn')).toBeNull()
    expect(playerView.queryByTestId('dpv-edit-hwp-btn')).toBeNull()
    playerView.unmount()

    // 4. Admin on PDF: import shown, HWP edit hidden
    authSession.value = makeSignedInSession({ accountId: 'acct-admin', role: 'admin' })
    const pdfView = render(html`<${DocumentPreviewCard} attachment=${pdfDoc} fetchImpl=${renderedFetch} />`)
    expect(pdfView.queryByTestId('dpv-import-draft-btn')).not.toBeNull()
    expect(pdfView.queryByTestId('dpv-edit-hwp-btn')).toBeNull()
    pdfView.unmount()
  })

  it('imports document to draft from DocumentPreviewCard and navigates with ?open_draft=1 when no callback is passed', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    resetRouterForTests('/knowledge/board')
    authSession.value = makeSignedInSession({ role: 'admin' })
    const importedArtId = `artifact-${'9'.repeat(32)}`
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 1)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.endsWith('/api/v1/artifact-drafts/imports') && init?.method === 'POST') {
        return new Response(
          JSON.stringify({
            status: 'imported', import_id: JSON.parse(String(init.body)).import_id,
            source_attachment_id: ATT_ID,
            source_format: 'docx',
            artifact: {
              id: importedArtId,
              revision: 1,
              title: 'architecture-plan',
              summary: '',
              format: 'markdown',
              author: 'operator',
              created_at: '2026-12-02T02:00:00Z',
              body: { _blob: { sha256: 'a'.repeat(64), bytes: 64 } },
              task_id: null,
              goal_id: null,
            },
            draft: {
              mode: 'full',
              target: { artifact_id: importedArtId, generation: '01950000-0000-7000-8000-000000000099' },
              base_publication: 1,
              base_sha256: 'a'.repeat(64),
              rev: 0,
              blocks: [],
              content: '',
              threads: [],
              exports: [],
              next_request_id: '01950000-0000-7000-8000-00000000009a',
            },
          }),
          { status: 201, headers: { 'Content-Type': 'application/json' } },
        )
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:import-thumb'),
        revokeObjectURL: vi.fn(),
      }),
    )

    const view = render(html`<${DocumentPreviewCard} attachment=${makeDocAttachment()} fetchImpl=${fetchMock} />`)
    const importBtn = await view.findByTestId('dpv-import-draft-btn')
    fireEvent.click(importBtn)

    await waitFor(() => {
      expect(currentRoute.value.path).toBe(`/knowledge/artifacts/${importedArtId}`)
      expect(currentRoute.value.query.open_draft).toBe('1')
    })
  })

  it('opens the existing artifact when import published it before draft opening failed', async () => {
    resetRouterForTests('/knowledge/wiki')
    setLocalAdmin('admin-tok')
    const artifactId = `artifact-${'4'.repeat(32)}`
    const importRequest = vi.fn((init: RequestInit) => new Response(JSON.stringify({
      import_status: 'published', import_id: JSON.parse(String(init.body)).import_id,
      source_attachment_id: ATT_ID, source_format: 'docx',
      error: 'Shared draft storage is unavailable.',
      code: 'draft_unavailable',
      artifact_id: artifactId,
      revision: 1,
      artifact: {
        id: artifactId, revision: 1, title: 'architecture-plan', format: 'markdown',
        author: 'operator', summary: 'Imported document', created_at: '2026-12-02T02:00:00Z',
        body: { _blob: { sha256: 'a'.repeat(64), bytes: 64 } }, task_id: null, goal_id: null,
      },
    }), { status: 503, headers: { 'Content-Type': 'application/json' } }))
    const fetchMock = vi.fn<typeof fetch>(async (input, init) =>
      String(input).endsWith('/api/v1/artifact-drafts/imports') && init?.method === 'POST'
        ? importRequest(init)
        : new Response(null, { status: 404 }),
    )

    const view = render(html`<${DocumentPreviewCard} attachment=${makeDocAttachment()} fetchImpl=${fetchMock} />`)
    fireEvent.click(await view.findByTestId('dpv-import-draft-btn'))

    const recover = await view.findByRole('button', { name: '발행된 문서에서 초안 열기' })
    expect(view.queryByTestId('dpv-import-draft-btn')).toBeNull()
    fireEvent.click(recover)
    expect(currentRoute.value.path).toBe(`/knowledge/artifacts/${artifactId}`)
    expect(currentRoute.value.query.open_draft).toBe('1')
    expect(importRequest).toHaveBeenCalledTimes(1)
  })

  it('lazily loads hwp-editor-modal only when clicking 「HWP 편집」 on an HWPX card', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    authSession.value = makeSignedInSession({ role: 'worker' })
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 1)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes('/pages/')) {
        return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
      }
      // Return 404 on raw attachment bytes so modal opens cleanly into its error/retry UI without hitting external network
      return new Response(null, { status: 404 })
    })
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:hwp-lazy-thumb'),
        revokeObjectURL: vi.fn(),
      }),
    )

    const hwpxDoc = makeDocAttachment({ filename: '편집대상.hwpx', mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx })
    const view = render(html`
      <${DocumentPreviewCard}
        attachment=${hwpxDoc}
        hwpStudioUrl="/dashboard/assets/rhwp-studio/index.html"
        fetchImpl=${fetchMock}
      />
    `)

    expect(view.queryByTestId('hwp-editor-dialog')).toBeNull()
    fireEvent.click(await view.findByTestId('dpv-edit-hwp-btn'))

    const dialog = await view.findByTestId('hwp-editor-dialog')
    expect(dialog.textContent).toContain('편집대상.hwpx')
    fireEvent.click(view.getByTestId('hwp-editor-close-btn'))
    await waitFor(() => {
      expect(view.queryByTestId('hwp-editor-dialog')).toBeNull()
    })
  })

  it('catches unexpected rejections in handleImportToDraft and surfaces an error notice without unhandled rejection', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    setLocalAdmin('admin-tok')
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify(makeRenderedPayload('docx', 1)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:import-err-thumb'),
        revokeObjectURL: vi.fn(),
      }),
    )

    const draftsApi = await import('../../api/artifact-drafts')
    const importSpy = vi
      .spyOn(draftsApi, 'importDocumentToArtifactDraft')
      .mockRejectedValueOnce(new Error('동적 모듈 로드 실패'))

    const view = render(html`<${DocumentPreviewCard} attachment=${makeDocAttachment()} fetchImpl=${fetchMock} />`)
    const importBtn = (await view.findByTestId('dpv-import-draft-btn')) as HTMLButtonElement
    fireEvent.click(importBtn)

    const errBanner = await view.findByTestId('dpv-import-error')
    expect(errBanner.textContent).toContain('동적 모듈 로드 실패')
    expect(importBtn.disabled).toBe(false)
    expect(importSpy).toHaveBeenCalledTimes(1)
  })

  it('discards a queued draft import when the admin session changes during lazy loading', async () => {
    setLocalAdmin('first-admin-tok')
    const fetchMock = vi.fn<typeof fetch>(async () => new Response(null, { status: 404 }))
    const draftsApi = await import('../../api/artifact-drafts')
    const importSpy = vi
      .spyOn(draftsApi, 'importDocumentToArtifactDraft')
      .mockRejectedValue(new Error('queued draft import should be retired'))
    const view = render(html`<${DocumentPreviewCard} attachment=${makeDocAttachment()} fetchImpl=${fetchMock} />`)

    await act(async () => {
      fireEvent.click(view.getByTestId('dpv-import-draft-btn'))
      setLocalAdmin('second-admin-tok')
      await vi.dynamicImportSettled()
    })

    expect(importSpy).not.toHaveBeenCalled()
    expect(view.queryByTestId('dpv-import-error')).toBeNull()
    expect((view.getByTestId('dpv-import-draft-btn') as HTMLButtonElement).disabled).toBe(false)
  })

  it.each(['session', 'attachment'] as const)(
    'keeps the successor draft import busy when its predecessor rejects after a %s change',
    async (scope) => {
      setLocalAdmin('first-admin-tok')
      const fetchMock = vi.fn<typeof fetch>(async () => new Response(null, { status: 404 }))
      let rejectPrevious!: (reason: Error) => void
      let rejectCurrent!: (reason: Error) => void
      const draftsApi = await import('../../api/artifact-drafts')
      const importSpy = vi.spyOn(draftsApi, 'importDocumentToArtifactDraft')
        .mockImplementationOnce(() => new Promise((_resolve, reject) => { rejectPrevious = reject }))
        .mockImplementationOnce(() => new Promise((_resolve, reject) => { rejectCurrent = reject }))
      const view = render(html`<${DocumentPreviewCard} attachment=${makeDocAttachment()} fetchImpl=${fetchMock} />`)
      const importButton = () => view.getByTestId('dpv-import-draft-btn') as HTMLButtonElement
      fireEvent.click(importButton())
      await waitFor(() => expect(importSpy).toHaveBeenCalledTimes(1))

      if (scope === 'session') {
        act(() => setLocalAdmin('second-admin-tok'))
      } else {
        const successor = makeDocAttachment({ attachment_id: 'att_successor', id: 'att_successor' })
        view.rerender(html`<${DocumentPreviewCard} attachment=${successor} fetchImpl=${fetchMock} />`)
      }
      expect(importSpy.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
      expect(importButton().disabled).toBe(false)
      fireEvent.click(importButton())
      await waitFor(() => expect(importSpy).toHaveBeenCalledTimes(2))

      const oldMessage = 'retired import rejected'
      await act(async () => rejectPrevious(new Error(oldMessage)))
      expect(importButton().disabled).toBe(true)
      expect(view.queryByTestId('dpv-import-error')).toBeNull()
      expect(shellToasts.peek().some((toast) => toast.message === oldMessage)).toBe(false)

      await act(async () => rejectCurrent(new Error('current import rejected')))
      expect(view.getByTestId('dpv-import-error').textContent).toContain('current import rejected')
      expect(importButton().disabled).toBe(false)
    },
  )

  it('aborts in-flight original/PDF downloads in DocumentPageViewerHost on document switch and modal close without clobbering successor state', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const docASha = 'a'.repeat(64)
    const docAId = `att_${docASha}`
    const docA = makeDocAttachment({
      id: docAId,
      attachment_id: docAId,
      sha256: docASha,
      url: `/api/v1/attachments/${docAId}`,
      filename: 'doc-a.docx',
    })
    const docBSha = 'b'.repeat(64)
    const docBId = `att_${docBSha}`
    const docB = makeDocAttachment({
      id: docBId,
      attachment_id: docBId,
      sha256: docBSha,
      url: `/api/v1/attachments/${docBId}`,
      filename: 'doc-b.docx',
    })

    const downloadCalls: Array<{
      readonly url: string
      readonly signal: AbortSignal | null | undefined
      readonly resolve: (res: Response) => void
    }> = []

    const fetchMock = vi.fn<typeof fetch>((input, init) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return Promise.resolve(new Response(JSON.stringify(makeRenderedPayload('docx', 1)), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        }))
      }
      if (url.includes('/pages/')) {
        return Promise.resolve(new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } }))
      }
      if (url.includes('download=1')) {
        return new Promise<Response>((resolve) => {
          downloadCalls.push({ url, signal: init?.signal, resolve })
        })
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })

    const anchorClick = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
    const createObjectURL = vi.fn((blob: Blob) => {
      if (blob.type === 'image/png') return 'blob:page-img'
      return 'blob:download-file'
    })
    vi.stubGlobal('URL', class extends URL {
      static override createObjectURL = createObjectURL
      static override revokeObjectURL = vi.fn()
    })

    const view = render(html`<${DocumentPageViewerHost} fetchImpl=${fetchMock} />`)
    act(() => openDocumentPageViewer(docA))

    const origBtnA = (await view.findByRole('button', { name: '원본 다운로드' })) as HTMLButtonElement
    const pdfBtnA = (await view.findByRole('button', { name: 'PDF 다운로드' })) as HTMLButtonElement

    // Same-tick double-click on both Original and PDF downloads issues only 1 request each.
    act(() => {
      origBtnA.click()
      origBtnA.click()
      pdfBtnA.click()
      pdfBtnA.click()
    })
    await waitFor(() => expect(downloadCalls).toHaveLength(2))

    const [origCallA, pdfCallA] = downloadCalls

    // Switch viewer from Doc A to Doc B before either download resolves.
    act(() => openDocumentPageViewer(docB))

    expect(origCallA!.signal?.aborted).toBe(true)
    expect(pdfCallA!.signal?.aborted).toBe(true)

    await waitFor(() => {
      expect(view.getByRole('heading', { name: 'doc-b.docx' })).toBeTruthy()
      expect((view.getByRole('button', { name: '원본 다운로드' }) as HTMLButtonElement).disabled).toBe(false)
      expect((view.getByRole('button', { name: 'PDF 다운로드' }) as HTMLButtonElement).disabled).toBe(false)
    })

    const downloadUrlsBeforeSettle = createObjectURL.mock.results.filter((r) => r.value === 'blob:download-file').length

    // Settle Doc A original with 200 OK and Doc A PDF with 500 error: neither may trigger blob download or write actionError onto Doc B.
    await act(async () => {
      origCallA!.resolve(new Response('doc-a bytes', { status: 200, headers: { 'Content-Type': 'application/octet-stream' } }))
      pdfCallA!.resolve(new Response(JSON.stringify({ error: 'doc-a pdf failed' }), { status: 500, headers: { 'Content-Type': 'application/json' } }))
      await Promise.resolve()
    })

    expect(anchorClick).not.toHaveBeenCalled()
    expect(createObjectURL.mock.results.filter((r) => r.value === 'blob:download-file').length).toBe(downloadUrlsBeforeSettle)
    expect(view.queryByRole('alert')).toBeNull()

    // Start Original & PDF downloads on Doc B, then close modal before either resolves.
    fireEvent.click(view.getByRole('button', { name: '원본 다운로드' }))
    fireEvent.click(view.getByRole('button', { name: 'PDF 다운로드' }))
    await waitFor(() => expect(downloadCalls).toHaveLength(4))

    const origCallB = downloadCalls[2]!
    const pdfCallB = downloadCalls[3]!

    act(() => closeDocumentPageViewer())
    expect(origCallB.signal?.aborted).toBe(true)
    expect(pdfCallB.signal?.aborted).toBe(true)

    await act(async () => {
      origCallB.resolve(new Response('doc-b bytes', { status: 200, headers: { 'Content-Type': 'application/octet-stream' } }))
      pdfCallB.resolve(new Response('doc-b pdf', { status: 200, headers: { 'Content-Type': 'application/pdf' } }))
      await Promise.resolve()
    })

    expect(anchorClick).not.toHaveBeenCalled()
    expect(createObjectURL.mock.results.filter((r) => r.value === 'blob:download-file').length).toBe(downloadUrlsBeforeSettle)
  })

  it('aborts in-flight original download on DocumentPreviewCard unmount and attachment switch, and prevents same-tick double fetch', async () => {
    authSession.value = { ...makeSignedInSession({ role: 'admin' }), contentAccess: 'shared_read_only' }
    const docASha = 'e'.repeat(64)
    const docAId = `att_${docASha}`
    const docA = makeDocAttachment({ id: docAId, attachment_id: docAId, sha256: docASha, url: `/api/v1/attachments/${docAId}`, filename: 'a.docx' })
    const docBSha = 'f'.repeat(64)
    const docBId = `att_${docBSha}`
    const docB = makeDocAttachment({ id: docBId, attachment_id: docBId, sha256: docBSha, url: `/api/v1/attachments/${docBId}`, filename: 'b.docx' })

    const calls: Array<{ readonly signal: AbortSignal | null | undefined; readonly resolve: (res: Response) => void }> = []
    const fetchMock = vi.fn<typeof fetch>((_input, init) => new Promise<Response>((resolve) => {
      calls.push({ signal: init?.signal, resolve })
    }))

    const anchorClick = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
    const createObjectURL = vi.fn(() => 'blob:card-download')
    vi.stubGlobal('URL', class extends URL {
      static override createObjectURL = createObjectURL
      static override revokeObjectURL = vi.fn()
    })

    const view = render(html`<${DocumentPreviewCard} attachment=${docA} fetchImpl=${fetchMock} />`)
    const btn = view.getByRole('button', { name: '원본 다운로드' }) as HTMLButtonElement

    // Same-tick double click triggers only 1 fetch.
    act(() => {
      btn.click()
      btn.click()
    })
    await waitFor(() => expect(calls).toHaveLength(1))

    // Switch attachment while Doc A is still downloading.
    view.rerender(html`<${DocumentPreviewCard} attachment=${docB} fetchImpl=${fetchMock} />`)
    expect(calls[0]!.signal?.aborted).toBe(true)
    expect((view.getByRole('button', { name: '원본 다운로드' }) as HTMLButtonElement).disabled).toBe(false)

    // Settling Doc A with an error must not render an alert on Doc B.
    await act(async () => {
      calls[0]!.resolve(new Response('fail', { status: 500 }))
      await Promise.resolve()
    })
    expect(view.queryByRole('alert')).toBeNull()

    // Start Doc B download, then unmount before it settles.
    fireEvent.click(view.getByRole('button', { name: '원본 다운로드' }))
    await waitFor(() => expect(calls).toHaveLength(2))
    view.unmount()
    expect(calls[1]!.signal?.aborted).toBe(true)

    await act(async () => {
      calls[1]!.resolve(new Response('bytes', { status: 200 }))
      await Promise.resolve()
    })
    expect(anchorClick).not.toHaveBeenCalled()
    expect(createObjectURL).not.toHaveBeenCalled()
  })
})
