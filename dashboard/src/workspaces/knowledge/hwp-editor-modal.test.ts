// @vitest-environment jsdom

import { storedUpload } from '../../test-support/attachment-upload'
import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { useState } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { DOCUMENT_FORMAT_WIRE_MIME, type AttachmentRef } from '../../api/attachments'
import { AttachmentGallery } from '../../components/attachments/attachment-gallery'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  HwpEditorModal,
  buildEditedHwpCaption,
  buildEditedHwpFilename,
  resolveHwpEditFormat,
} from './hwp-editor-modal'
import {
  MASC_HWP_STUDIO_ASSET_PATH,
  MASC_HWP_STUDIO_META_NAME,
  resolveSameOriginHwpStudioUrl,
} from './hwp-studio-config'

interface MockRhwpEditor {
  loadFile: ReturnType<typeof vi.fn>
  exportHwpx: ReturnType<typeof vi.fn>
  exportHwp: ReturnType<typeof vi.fn>
  notifySaved: ReturnType<typeof vi.fn>
  destroy: ReturnType<typeof vi.fn>
}

const createEditorMock = vi.fn()

vi.mock('@rhwp/editor', () => ({
  createEditor: (...args: unknown[]) => createEditorMock(...args),
}))

const ORIG_SHA = '1'.repeat(64)
const ORIG_ID = `att_${ORIG_SHA}`
const NEW_SHA = '2'.repeat(64)
const NEW_ID = `att_${NEW_SHA}`

function makeHwpAttachment(overrides: Partial<AttachmentRef> = {}): AttachmentRef {
  return {
    id: ORIG_ID,
    attachment_id: ORIG_ID,
    sha256: ORIG_SHA,
    url: `/api/v1/attachments/${ORIG_ID}`,
    mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx,
    kind: 'document',
    bytes: 4096,
    filename: '공문.hwpx',
    origin: 'user_upload',
    ...overrides,
  }
}

function makeMockEditor(overrides: Partial<MockRhwpEditor> = {}): MockRhwpEditor {
  return {
    loadFile: vi.fn(async () => ({ pageCount: 3 })),
    exportHwpx: vi.fn(async () => new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0x01, 0x02])),
    exportHwp: vi.fn(async () => new Uint8Array([0xd0, 0xcf, 0x11, 0xe0, 0x03, 0x04])),
    notifySaved: vi.fn(async () => ({ ok: true as const, wasDirty: true })),
    destroy: vi.fn(),
    ...overrides,
  }
}

beforeEach(() => {
  createEditorMock.mockReset()
  authSession.value = makeSignedInSession({ role: 'admin' })
})

afterEach(() => {
  cleanup()
  for (const el of document.head.querySelectorAll(`meta[name="${MASC_HWP_STUDIO_META_NAME}"]`)) {
    el.remove()
  }
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('HwpEditorModal pure helpers', () => {
  it('resolves hwp/hwpx format and builds edited filename & caption cleanly', () => {
    const hwpx = makeHwpAttachment({ filename: '공문.hwpx', mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx })
    const hwp = makeHwpAttachment({ filename: '기안서.hwp', mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwp })
    const pdf = makeHwpAttachment({ filename: 'spec.pdf', mime_type: DOCUMENT_FORMAT_WIRE_MIME.pdf })

    expect(resolveHwpEditFormat(hwpx)).toBe('hwpx')
    expect(resolveHwpEditFormat(hwp)).toBe('hwp')
    expect(resolveHwpEditFormat(pdf)).toBeNull()

    expect(buildEditedHwpFilename(hwpx, 'hwpx')).toBe('공문-edited.hwpx')
    expect(buildEditedHwpFilename(hwp, 'hwp')).toBe('기안서-edited.hwp')
    expect(buildEditedHwpCaption(hwpx)).toBe('공문.hwpx 편집본')
  })
})

describe('<HwpEditorModal>', () => {
  it('leaves Tab from Close to the editor iframe to the browser', async () => {
    createEditorMock.mockImplementation(async (host: HTMLElement) => {
      const frame = document.createElement('iframe')
      host.append(frame)
      return makeMockEditor()
    })
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04])),
    )
    const view = render(html`
      <${HwpEditorModal}
        attachment=${makeHwpAttachment()}
        onClose=${vi.fn()}
        studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
        fetchImpl=${fetchMock}
      />
    `)
    const close = view.getByTestId('hwp-editor-close-btn')
    const save = view.getByTestId('hwp-editor-save-btn')
    await waitFor(() => expect(save.hasAttribute('disabled')).toBe(false))
    const frame = view.getByTestId('hwp-editor-canvas-host').querySelector('iframe')
    expect(frame).not.toBeNull()
    expect(frame?.hasAttribute('tabindex')).toBe(false)

    // jsdom does not perform native Tab navigation. Check that the scope
    // leaves forward navigation alone and uses the iframe as its last stop.
    close.focus()
    expect(fireEvent.keyDown(close, { key: 'Tab' })).toBe(true)
    expect(document.activeElement).toBe(close)
    save.focus()
    expect(fireEvent.keyDown(save, { key: 'Tab', shiftKey: true })).toBe(false)
    expect(document.activeElement).toBe(frame)
  })

  it('does not upload an export fulfilled as the session closes the modal', async () => {
    let finishExport!: (bytes: Uint8Array) => void
    createEditorMock.mockResolvedValue(makeMockEditor({
      exportHwpx: vi.fn(() => new Promise<Uint8Array>((resolve) => { finishExport = resolve })),
    }))
    const fetchMock = vi.fn<typeof fetch>(async (_input, init) => {
      if (init?.method === 'POST') return new Response(null, { status: 503 })
      return new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]))
    })
    const attachment = makeHwpAttachment()
    function Host() {
      const [open, setOpen] = useState(true)
      return open ? html`
        <${HwpEditorModal} attachment=${attachment}
          studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
          onClose=${() => setOpen(false)}
          fetchImpl=${fetchMock}
        />
      ` : null
    }
    const view = render(html`<${Host} />`)
    await waitFor(() => expect(view.getByTestId('hwp-editor-save-btn').hasAttribute('disabled')).toBe(false))
    fireEvent.click(view.getByTestId('hwp-editor-save-btn'))
    finishExport(new Uint8Array([0x50, 0x4b, 0x03, 0x04]))
    bumpSessionEpoch()
    await waitFor(() => expect(view.queryByTestId('hwp-editor-dialog')).toBeNull())
    expect(fetchMock.mock.calls.filter(([, init]) => init?.method === 'POST')).toHaveLength(0)
  })

  it('loads HWPX via @rhwp/editor, saves as a new attachment (original untouched), calls notifySaved, posts the copy where the document came from, and supports download & ID copy', async () => {
    const mockEditor = makeMockEditor()
    createEditorMock.mockResolvedValue(mockEditor)

    const uploadedRequests: Array<{ url: string; contentType: string | null; xFilename: string | null }> = []
    let downloadFetchCount = 0

    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
        return new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]), {
          status: 200,
          headers: { 'Content-Type': 'application/octet-stream' },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/attachments')) {
        const headers = new Headers(init?.headers)
        uploadedRequests.push({
          url,
          contentType: headers.get('Content-Type'),
          xFilename: headers.get('X-Filename'),
        })
        return storedUpload(init, {
          attachment_id: NEW_ID, mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx, kind: 'document',
          filename: '공문-edited.hwpx',
        })
      }
      if (method === 'GET' && url.includes(`/api/v1/attachments/${NEW_ID}`)) {
        downloadFetchCount += 1
        return new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0x01, 0x02]), {
          status: 200,
          headers: { 'Content-Type': 'application/hwp+zip' },
        })
      }
      return new Response(null, { status: 404 })
    })

    const writeText = vi.fn(async () => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    vi.stubGlobal(
      'URL',
      Object.assign(URL, {
        createObjectURL: vi.fn(() => 'blob:saved-hwpx'),
        revokeObjectURL: vi.fn(),
      }),
    )

    const onClose = vi.fn()
    const onSaved = vi.fn()
    const publishEdited = vi.fn(async () => undefined)
    const att = makeHwpAttachment()

    const view = render(html`
      <${HwpEditorModal}
        attachment=${att}
        publishEdited=${publishEdited}
        onSaved=${onSaved}
        onClose=${onClose}
        studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
        handshakeTimeoutMs=${1500}
        requestTimeoutMs=${8000}
        fetchImpl=${fetchMock}
      />
    `)

    await waitFor(() => {
      expect(view.getByTestId('hwp-editor-page-count').textContent).toContain('3쪽')
    })

    expect(createEditorMock).toHaveBeenCalledTimes(1)
    expect(createEditorMock.mock.calls[0]![0]).toBe(view.getByTestId('hwp-editor-canvas-host'))
    expect(createEditorMock.mock.calls[0]![1]).toEqual({
      studioUrl: `${window.location.origin}${MASC_HWP_STUDIO_ASSET_PATH}`,
      handshakeTimeoutMs: 1500,
      requestTimeoutMs: 8000,
    })
    expect(mockEditor.loadFile).toHaveBeenCalledWith(
      expect.any(Uint8Array),
      '공문.hwpx',
      { suppressDialogs: true },
    )

    fireEvent.click(view.getByTestId('hwp-editor-save-btn'))

    const receipt = await view.findByTestId('hwp-editor-saved-receipt')
    expect(receipt.textContent).toContain(NEW_ID)
    expect(mockEditor.exportHwpx).toHaveBeenCalledTimes(1)
    expect(mockEditor.exportHwp).not.toHaveBeenCalled()
    expect(mockEditor.notifySaved).toHaveBeenCalledWith('공문-edited.hwpx')

    // Original attachment was never overwritten; new attachment uploaded as octet-stream
    expect(uploadedRequests).toHaveLength(1)
    expect(uploadedRequests[0]!.contentType).toBe('application/octet-stream')
    expect(uploadedRequests[0]!.xFilename).toBe(encodeURIComponent('공문-edited.hwpx'))
    expect(onSaved).toHaveBeenCalledWith(
      expect.objectContaining({ attachment_id: NEW_ID }),
      '공문.hwpx 편집본',
    )

    await waitFor(() => {
      expect(view.getByTestId('hwp-editor-origin-posted').textContent).toContain('공문.hwpx 편집본')
    })
    expect(publishEdited).toHaveBeenCalledExactlyOnceWith(
      expect.objectContaining({ attachment_id: NEW_ID }),
      '공문.hwpx 편집본',
    )

    // Copy saved attachment ID & download edited file
    fireEvent.click(view.getByTestId('hwp-editor-copy-saved-id-btn'))
    await waitFor(() => {
      expect(writeText).toHaveBeenCalledWith(NEW_ID)
    })

    fireEvent.click(view.getByTestId('hwp-editor-download-saved-btn'))
    await waitFor(() => {
      expect(downloadFetchCount).toBe(1)
    })

    // Unmount destroys rhwp editor instance cleanly
    view.unmount()
    expect(mockEditor.destroy).toHaveBeenCalledTimes(1)
  })

  it('uses exportHwp() for .hwp files, and offers to post again when the copy was stored but not posted (tolerating notifySaved failure)', async () => {
    const mockEditor = makeMockEditor({
      notifySaved: vi.fn(async () => {
        throw new Error('notify-saved-v1 unsupported')
      }),
    })
    createEditorMock.mockResolvedValue(mockEditor)

    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
        return new Response(new Uint8Array([0xd0, 0xcf, 0x11, 0xe0]), {
          status: 200,
          headers: { 'Content-Type': 'application/octet-stream' },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/attachments')) {
        return storedUpload(init, {
          attachment_id: NEW_ID, mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwp, kind: 'document',
          filename: '기안서-edited.hwp',
        })
      }
      return new Response(null, { status: 404 })
    })

    const publishEdited = vi.fn(async () => undefined).mockRejectedValueOnce(new Error('the Board is away'))
    const hwpAtt = makeHwpAttachment({
      filename: '기안서.hwp',
      mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwp,
    })

    const view = render(html`
      <${HwpEditorModal}
        attachment=${hwpAtt}
        publishEdited=${publishEdited}
        studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
        onClose=${vi.fn()}
        fetchImpl=${fetchMock}
      />
    `)

    await waitFor(() => {
      expect(view.getByTestId('hwp-editor-save-btn').hasAttribute('disabled')).toBe(false)
    })

    fireEvent.click(view.getByTestId('hwp-editor-save-btn'))

    expect((await view.findByTestId('hwp-editor-origin-post-error')).textContent).toContain('the Board is away')
    fireEvent.click(view.getByTestId('hwp-editor-retry-post-btn'))
    await view.findByTestId('hwp-editor-origin-posted')
    expect(publishEdited).toHaveBeenCalledTimes(2)
    expect(publishEdited).toHaveBeenLastCalledWith(
      expect.objectContaining({ attachment_id: NEW_ID }),
      '기안서.hwp 편집본',
    )
    expect(mockEditor.exportHwp).toHaveBeenCalledTimes(1)
    expect(mockEditor.exportHwpx).not.toHaveBeenCalled()
    expect(mockEditor.notifySaved).toHaveBeenCalledWith('기안서-edited.hwp')
    expect(view.queryByTestId('hwp-editor-save-error')).toBeNull()
  })

  it('handles unreachable studioUrl / handshake timeout with retry recovery and does not call notifySaved on export/upload error', async () => {
    const mockEditor = makeMockEditor({
      exportHwpx: vi.fn().mockRejectedValueOnce(new Error('WASM export failure')),
    })
    createEditorMock
      .mockRejectedValueOnce(new Error('Handshake timeout after 1000ms'))
      .mockResolvedValueOnce(mockEditor)

    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
        return new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]), {
          status: 200,
          headers: { 'Content-Type': 'application/octet-stream' },
        })
      }
      return new Response(null, { status: 404 })
    })

    const onClose = vi.fn()
    const view = render(html`
      <${HwpEditorModal}
        attachment=${makeHwpAttachment()}
        studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
        onClose=${onClose}
        fetchImpl=${fetchMock}
      />
    `)

    const errBox = await view.findByTestId('hwp-editor-error')
    expect(errBox.getAttribute('role')).toBeNull()
    const errAlert = errBox.querySelector<HTMLElement>('[role="alert"]')!
    expect(errAlert.textContent).toContain('연결 시간이 초과되었습니다')
    for (const btn of errBox.querySelectorAll('button')) {
      expect(errAlert.contains(btn)).toBe(false)
    }

    // Click Retry -> recovers and loads document
    fireEvent.click(view.getByTestId('hwp-editor-retry-btn'))
    await waitFor(() => {
      expect(view.getByTestId('hwp-editor-page-count').textContent).toContain('3쪽')
    })

    // Trigger export error -> shows save error and never invokes notifySaved
    fireEvent.click(view.getByTestId('hwp-editor-save-btn'))
    const saveErr = await view.findByTestId('hwp-editor-save-error')
    expect(saveErr.getAttribute('role')).toBeNull()
    const saveAlert = saveErr.querySelector<HTMLElement>('[role="alert"]')!
    expect(saveAlert.textContent).toContain('WASM export failure')
    for (const btn of saveErr.querySelectorAll('button')) {
      expect(saveAlert.contains(btn)).toBe(false)
    }
    expect(mockEditor.notifySaved).not.toHaveBeenCalled()

    // Escape closes modal
    fireEvent.keyDown(window, { key: 'Escape' })
    expect(onClose).toHaveBeenCalledTimes(1)

    // Session epoch bump also triggers close
    bumpSessionEpoch()
    expect(onClose).toHaveBeenCalledTimes(2)
  })

  it('blocks closing the editor during a save and skips publishing if the post closes', async () => {
    let resolveExport!: (bytes: Uint8Array) => void
    const mockEditor = makeMockEditor({
      exportHwpx: vi.fn(
        () =>
          new Promise<Uint8Array>((resolve) => {
            resolveExport = resolve
          }),
      ),
    })
    createEditorMock.mockResolvedValue(mockEditor)

    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
        return new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]), {
          status: 200,
          headers: { 'Content-Type': 'application/octet-stream' },
        })
      }
      if (method === 'POST' && url.endsWith('/api/v1/attachments')) {
        return storedUpload(init, {
          attachment_id: NEW_ID, mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx, kind: 'document',
          filename: '공문-edited.hwpx',
        })
      }
      return new Response(null, { status: 404 })
    })

    const onClose = vi.fn()
    const publishEdited = vi.fn(async () => undefined)
    const attachment = makeHwpAttachment()
    const editor = (open: boolean) => html`
      <${HwpEditorModal}
        attachment=${attachment}
        publishEdited=${open ? publishEdited : undefined}
        studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
        onClose=${onClose}
        fetchImpl=${fetchMock}
      />
    `
    const view = render(editor(true))

    await waitFor(() => {
      expect(view.getByTestId('hwp-editor-save-btn').hasAttribute('disabled')).toBe(false)
    })

    // Start save and keep exportHwpx pending
    fireEvent.click(view.getByTestId('hwp-editor-save-btn'))

    const closeBtn = view.getByTestId('hwp-editor-close-btn') as HTMLButtonElement
    await waitFor(() => {
      expect(closeBtn.disabled).toBe(true)
      expect(closeBtn.getAttribute('title')).toBe('저장 완료 후 닫을 수 있습니다')
    })

    // Escape prevents default without closing while saving
    const escEvent = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })
    window.dispatchEvent(escEvent)
    expect(escEvent.defaultPrevented).toBe(true)
    expect(onClose).not.toHaveBeenCalled()

    // Backdrop click and close button click are ignored while saving
    fireEvent.click(view.getByTestId('hwp-editor-overlay'))
    fireEvent.click(closeBtn)
    expect(onClose).not.toHaveBeenCalled()

    // The Board closes while export is pending. Saving can still finish.
    view.rerender(editor(false))
    resolveExport(new Uint8Array([0x50, 0x4b, 0x03, 0x04, 0x01, 0x02]))
    await waitFor(() => {
      expect(closeBtn.disabled).toBe(false)
      expect(closeBtn.title).toBe('')
    })
    expect(view.getByTestId('hwp-editor-copy-saved-id-btn')).toBeTruthy()
    expect(view.getByTestId('hwp-editor-origin-unavailable')).toBeTruthy()
    expect(publishEdited).not.toHaveBeenCalled()
    expect(view.queryByTestId('hwp-editor-retry-post-btn')).toBeNull()

    fireEvent.keyDown(window, { key: 'Escape' })
    expect(onClose).toHaveBeenCalledTimes(1)
    fireEvent.click(view.getByTestId('hwp-editor-overlay'))
    expect(onClose).toHaveBeenCalledTimes(2)
  })
})

describe('Same-origin HWP Studio fail-closed privacy protection', () => {
  it('resolves same-origin URLs and rejects unconfigured, cross-origin, and non-http(s) Studio URLs', () => {
    const origin = 'https://masc.local:8935'
    expect(resolveSameOriginHwpStudioUrl(undefined, document, origin)).toEqual({
      kind: 'unconfigured',
      expectedAssetPath: MASC_HWP_STUDIO_ASSET_PATH,
      metaName: MASC_HWP_STUDIO_META_NAME,
    })
    expect(resolveSameOriginHwpStudioUrl(MASC_HWP_STUDIO_ASSET_PATH, document, origin)).toEqual({
      kind: 'same_origin',
      studioUrl: `${origin}${MASC_HWP_STUDIO_ASSET_PATH}`,
    })
    expect(resolveSameOriginHwpStudioUrl('https://edwardkim.github.io/rhwp/', document, origin)).toEqual({
      kind: 'cross_origin_rejected',
      candidate: 'https://edwardkim.github.io/rhwp/',
      candidateOrigin: 'https://edwardkim.github.io',
      currentOrigin: origin,
    })
    expect(resolveSameOriginHwpStudioUrl('//evil.example/rhwp/', document, origin)).toEqual({
      kind: 'cross_origin_rejected',
      candidate: '//evil.example/rhwp/',
      candidateOrigin: 'https://evil.example',
      currentOrigin: origin,
    })
    expect(resolveSameOriginHwpStudioUrl('javascript:alert(1)', document, origin)).toEqual({
      kind: 'invalid_url',
      candidate: 'javascript:alert(1)',
    })
  })

  it('blocks default <AttachmentGallery> HWP edit before fetching attachment bytes or opening an external frame', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const rawBlobFetches: string[] = []
    vi.stubGlobal(
      'fetch',
      vi.fn<typeof fetch>(async (input) => {
        const url = String(input)
        if (url.endsWith('/rendition')) {
          return new Response(JSON.stringify({ status: 'unavailable', unavailable: { kind: 'image_missing' } }), {
            status: 200,
            headers: { 'Content-Type': 'application/json' },
          })
        }
        if (url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
          rawBlobFetches.push(url)
        }
        return new Response(null, { status: 404 })
      }),
    )

    const view = render(html`
      <${AttachmentGallery} attachments=${[makeHwpAttachment()]} />
    `)

    fireEvent.click(await view.findByTestId('dpv-edit-hwp-btn'))

    const notice = await view.findByTestId('hwp-studio-unconfigured-notice')
    expect(notice.textContent).toContain(MASC_HWP_STUDIO_ASSET_PATH)
    expect(notice.textContent).toContain(MASC_HWP_STUDIO_META_NAME)
    expect(view.queryByTestId('hwp-editor-dialog')).toBeNull()
    expect(rawBlobFetches).toEqual([])
    expect(createEditorMock).not.toHaveBeenCalled()
    expect(document.querySelectorAll('iframe')).toHaveLength(0)
  })

  it('rejects cross-origin Studio URLs via <AttachmentGallery> prop, <meta>, and direct <HwpEditorModal> with zero fetches or iframes', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const rawBlobFetches: string[] = []
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(JSON.stringify({ status: 'unavailable', unavailable: { kind: 'image_missing' } }), {
          status: 200,
          headers: { 'Content-Type': 'application/json' },
        })
      }
      if (url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
        rawBlobFetches.push(url)
      }
      return new Response(null, { status: 404 })
    })
    vi.stubGlobal('fetch', fetchMock)

    // 1. Cross-origin prop on real <AttachmentGallery>
    const galleryPropView = render(html`
      <${AttachmentGallery}
        attachments=${[makeHwpAttachment()]}
        hwpStudioUrl="https://edwardkim.github.io/rhwp/"
      />
    `)
    fireEvent.click(await galleryPropView.findByTestId('dpv-edit-hwp-btn'))
    const propNotice = await galleryPropView.findByTestId('hwp-studio-unconfigured-notice')
    expect(propNotice.textContent).toContain('edwardkim.github.io')
    expect(galleryPropView.queryByTestId('hwp-editor-dialog')).toBeNull()
    galleryPropView.unmount()

    // 2. Cross-origin <meta name="masc-rhwp-studio-url"> with <AttachmentGallery>
    const badMeta = document.createElement('meta')
    badMeta.name = MASC_HWP_STUDIO_META_NAME
    badMeta.content = 'https://edwardkim.github.io/rhwp/'
    document.head.appendChild(badMeta)

    const galleryMetaView = render(html`
      <${AttachmentGallery} attachments=${[makeHwpAttachment()]} />
    `)
    fireEvent.click(await galleryMetaView.findByTestId('dpv-edit-hwp-btn'))
    const metaNotice = await galleryMetaView.findByTestId('hwp-studio-unconfigured-notice')
    expect(metaNotice.textContent).toContain('edwardkim.github.io')
    expect(galleryMetaView.queryByTestId('hwp-editor-dialog')).toBeNull()
    galleryMetaView.unmount()

    // 3. Direct <HwpEditorModal> defense-in-depth with cross-origin studioUrl
    const modalView = render(html`
      <${HwpEditorModal}
        attachment=${makeHwpAttachment()}
        studioUrl="https://edwardkim.github.io/rhwp/"
        onClose=${vi.fn()}
        fetchImpl=${fetchMock}
      />
    `)
    const errBox = await modalView.findByTestId('hwp-editor-error')
    expect(errBox.textContent).toContain('edwardkim.github.io')
    modalView.unmount()

    expect(rawBlobFetches).toEqual([])
    expect(createEditorMock).not.toHaveBeenCalled()
    expect(document.querySelectorAll('iframe')).toHaveLength(0)
  })

  it('opens HWP editor from real <AttachmentGallery> when same-origin <meta name="masc-rhwp-studio-url"> is configured', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const mockEditor = makeMockEditor()
    createEditorMock.mockResolvedValue(mockEditor)

    const okMeta = document.createElement('meta')
    okMeta.name = MASC_HWP_STUDIO_META_NAME
    okMeta.content = MASC_HWP_STUDIO_ASSET_PATH
    document.head.appendChild(okMeta)

    vi.stubGlobal(
      'fetch',
      vi.fn<typeof fetch>(async (input) => {
        const url = String(input)
        if (url.endsWith('/rendition')) {
          return new Response(JSON.stringify({ status: 'unavailable', unavailable: { kind: 'image_missing' } }), {
            status: 200,
            headers: { 'Content-Type': 'application/json' },
          })
        }
        if (url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
          return new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]), {
            status: 200,
            headers: { 'Content-Type': 'application/octet-stream' },
          })
        }
        return new Response(null, { status: 404 })
      }),
    )

    const view = render(html`
      <${AttachmentGallery} attachments=${[makeHwpAttachment()]} />
    `)

    fireEvent.click(await view.findByTestId('dpv-edit-hwp-btn'))

    await waitFor(() => {
      expect(view.getByTestId('hwp-editor-page-count').textContent).toContain('3쪽')
    })
    expect(view.queryByTestId('hwp-studio-unconfigured-notice')).toBeNull()
    expect(createEditorMock).toHaveBeenCalledTimes(1)
    expect(createEditorMock.mock.calls[0]![1]).toEqual({
      studioUrl: `${window.location.origin}${MASC_HWP_STUDIO_ASSET_PATH}`,
    })
  })

  it('finishes the saved-file download after modal unmount and prevents same-tick double fetch', async () => {
    const mockEditor = makeMockEditor()
    createEditorMock.mockResolvedValue(mockEditor)

    const downloadCalls: Array<{ readonly signal: AbortSignal | null | undefined; readonly resolve: (res: Response) => void }> = []
    const fetchMock = vi.fn<typeof fetch>((input, init) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
        return Promise.resolve(new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]), {
          status: 200,
          headers: { 'Content-Type': 'application/octet-stream' },
        }))
      }
      if (method === 'POST' && url.endsWith('/api/v1/attachments')) {
        return Promise.resolve(storedUpload(init, {
          attachment_id: NEW_ID,
          mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx,
          kind: 'document',
          filename: '공문-edited.hwpx',
        }))
      }
      if (method === 'GET' && url.includes(`/api/v1/attachments/${NEW_ID}`) && url.includes('download=1')) {
        return new Promise<Response>((resolve) => {
          downloadCalls.push({ signal: init?.signal, resolve })
        })
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })

    const anchorClick = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
    const createObjectURL = vi.fn(() => 'blob:saved-hwpx')
    vi.stubGlobal('URL', class extends URL {
      static override createObjectURL = createObjectURL
      static override revokeObjectURL = vi.fn()
    })

    const view = render(html`
      <${HwpEditorModal}
        attachment=${makeHwpAttachment()}
        onClose=${vi.fn()}
        studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
        fetchImpl=${fetchMock}
      />
    `)

    await waitFor(() => expect(view.getByTestId('hwp-editor-save-btn').hasAttribute('disabled')).toBe(false))
    fireEvent.click(view.getByTestId('hwp-editor-save-btn'))
    const downloadBtn = await view.findByTestId('hwp-editor-download-saved-btn')

    // Same-tick double-click issues only 1 download fetch.
    act(() => {
      downloadBtn.click()
      downloadBtn.click()
    })
    await waitFor(() => expect(downloadCalls).toHaveLength(1))

    const toastsBefore = shellToasts.peek().length
    view.unmount()
    expect(downloadCalls[0]!.signal?.aborted).toBe(false)
    expect(anchorClick).not.toHaveBeenCalled()

    downloadCalls[0]!.resolve(new Response('saved bytes', { status: 200, headers: { 'Content-Type': 'application/hwp+zip' } }))
    await waitFor(() => expect(anchorClick).toHaveBeenCalledTimes(1))
    expect(createObjectURL).toHaveBeenCalledTimes(1)
    expect(shellToasts.peek().length).toBe(toastsBefore)
  })

  it('suppresses error toast when sessionEpoch changes mid-download in a host that closes the modal on onClose', async () => {
    const mockEditor = makeMockEditor()
    createEditorMock.mockResolvedValue(mockEditor)

    const downloadSignals: Array<AbortSignal | null | undefined> = []
    const fetchMock = vi.fn<typeof fetch>((input, init) => {
      const url = String(input)
      const method = (init?.method ?? 'GET').toUpperCase()
      if (method === 'GET' && url.includes(`/api/v1/attachments/${ORIG_ID}`)) {
        return Promise.resolve(new Response(new Uint8Array([0x50, 0x4b, 0x03, 0x04]), {
          status: 200,
          headers: { 'Content-Type': 'application/octet-stream' },
        }))
      }
      if (method === 'POST' && url.endsWith('/api/v1/attachments')) {
        return Promise.resolve(storedUpload(init, {
          attachment_id: NEW_ID,
          mime_type: DOCUMENT_FORMAT_WIRE_MIME.hwpx,
          kind: 'document',
          filename: '공문-edited.hwpx',
        }))
      }
      if (method === 'GET' && url.includes(`/api/v1/attachments/${NEW_ID}`) && url.includes('download=1')) {
        downloadSignals.push(init?.signal)
        return new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener('abort', () => {
            reject(new DOMException('The operation was aborted.', 'AbortError'))
          }, { once: true })
        })
      }
      return Promise.resolve(new Response(null, { status: 404 }))
    })

    const attachment = makeHwpAttachment()
    function Host() {
      const [open, setOpen] = useState(true)
      return open ? html`
        <${HwpEditorModal}
          attachment=${attachment}
          onClose=${() => setOpen(false)}
          studioUrl=${MASC_HWP_STUDIO_ASSET_PATH}
          fetchImpl=${fetchMock}
        />
      ` : null
    }

    const view = render(html`<${Host} />`)
    await waitFor(() => expect(view.getByTestId('hwp-editor-save-btn').hasAttribute('disabled')).toBe(false))
    fireEvent.click(view.getByTestId('hwp-editor-save-btn'))
    const downloadBtn = await view.findByTestId('hwp-editor-download-saved-btn')

    fireEvent.click(downloadBtn)
    await waitFor(() => expect(downloadSignals).toHaveLength(1))

    const toastsBefore = shellToasts.peek().slice()
    // Flush the full abort microtask chain before act() commits Host's setOpen(false) unmount,
    // matching browser scheduling where microtasks settle ahead of React's commit task.
    await act(async () => {
      bumpSessionEpoch()
      for (let i = 0; i < 8; i += 1) await Promise.resolve()
    })
    await waitFor(() => expect(view.queryByTestId('hwp-editor-dialog')).toBeNull())
    expect(downloadSignals[0]?.aborted).toBe(true)
    expect(shellToasts.peek()).toEqual(toastsBefore)
  })
})
