// @vitest-environment jsdom

import { storedUpload } from '../../test-support/attachment-upload'
import { readFileSync } from 'node:fs'
import { performance as timing, PerformanceObserver } from 'node:perf_hooks'
import { resolve } from 'node:path'
import { act, cleanup, fireEvent, isInaccessible, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { useState } from 'react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  decodeAttachmentRef,
  dedupeAttachments,
  toAttachmentWirePayload,
  uploadAttachment,
  type AttachmentRef,
} from '../../api/attachments'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { ok, err } from '../../lib/result'
import { clearWorkspaceMediaCache } from '../../lib/workspace-media-cache'
import { MarkdownContent } from '../common/markdown-renderer'
import { WorkspaceChatImage } from '../chat/workspace-image'
import {
  AttachmentComposer,
  AttachmentGallery,
  AudioAttachmentCard,
  DocumentAttachmentCard,
  VideoAttachmentCard,
  YoutubeEmbedCard,
  ATTACHMENT_INPUT_ACCEPT,
  documentFormatBadge,
  formatAttachmentBytes,
  readyAttachmentsOf,
  resolveAttachmentMimeType,
  uploadedItem,
  validateAttachmentFile,
  type ComposerAttachmentItem,
} from './index'

// Minimal valid SMF Format 0 MIDI bytes (middle C, 120 BPM).
const MINIMAL_MIDI_BYTES = new Uint8Array([
  0x4d, 0x54, 0x68, 0x64, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00, 0x01, 0x01, 0xe0,
  0x4d, 0x54, 0x72, 0x6b, 0x00, 0x00, 0x00, 0x13,
  0x00, 0xff, 0x51, 0x03, 0x07, 0xa1, 0x20,
  0x00, 0x90, 0x3c, 0x64,
  0x83, 0x60, 0x80, 0x3c, 0x00,
  0x00, 0xff, 0x2f, 0x00,
])

/** Declared names the store takes, with the name it keeps; test_attachment_store.ml checks the same rows. */
const STORED_MIME_BY_DECLARED: Readonly<Record<string, string>> = JSON.parse(
  readFileSync(resolve(__dirname, '../../../../test/fixtures/attachment-mime-names.json'), 'utf8'),
)

const PNG_BYTES = Uint8Array.from(
  atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/lXcAAAAASUVORK5CYII='),
  (c) => c.charCodeAt(0),
)
const ATT_SHA_A = 'a'.repeat(64)
const ATT_ID_A = `att_${ATT_SHA_A}`
const ATT_URL_A = `/api/v1/attachments/${ATT_ID_A}`
const ATT_SHA_B = 'b'.repeat(64)
const ATT_ID_B = `att_${ATT_SHA_B}`
const ATT_URL_B = `/api/v1/attachments/${ATT_ID_B}`

function makeAttachmentRef(overrides: Partial<AttachmentRef> = {}): AttachmentRef {
  return {
    id: ATT_ID_A,
    attachment_id: ATT_ID_A,
    sha256: ATT_SHA_A,
    url: ATT_URL_A,
    mime_type: 'image/png',
    kind: 'image',
    bytes: 4096,
    width: 1280,
    height: 720,
    filename: 'screenshot.png',
    origin: 'tool_capture',
    ...overrides,
  }
}

/**
 * A download lets go of its address a second after the click. A test that ended
 * before that would leave the call to whichever test runs then.
 */
async function downloadsLetGo(
  revoke: { readonly mock: { readonly calls: readonly (readonly unknown[])[] } },
  addresses: readonly string[],
): Promise<void> {
  await waitFor(() => {
    expect(revoke.mock.calls.flat()).toEqual(expect.arrayContaining([...addresses]))
  }, { timeout: 3_000 })
}

afterEach(() => {
  cleanup()
  clearWorkspaceMediaCache()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

// jsdom has native elements but no User Timing API. Consume entries through
// a real observer and control the timestamps of the media events only.
function playbackEvents(send: (emit: (el: HTMLMediaElement, name: keyof HTMLMediaElementEventMap, at: number) => void) => void) {
  const name = 'masc.attachment.playback'
  const observer = new PerformanceObserver(() => {})
  observer.observe({ entryTypes: ['measure'] })
  try {
    send((el, type, at) => {
      const event = new Event(type)
      Object.defineProperty(event, 'timeStamp', { value: at })
      fireEvent(el, event)
    })
    expect(timing.getEntriesByName(name)).toEqual([])
    return observer.takeRecords().filter(row => row.name === name)
      .sort((a, b) => (a.startTime + a.duration) - (b.startTime + b.duration))
      .map(row => ({ ms: row.duration, detail: 'detail' in row ? row.detail : undefined }))
  } finally {
    observer.disconnect()
  }
}

/** The lightbox is a tree of its own, drawn in the microtask after the click that opens it. */
const lightboxDialog = (): Promise<HTMLElement> => waitFor(() => {
  const dialog = document.querySelector<HTMLElement>('[role="dialog"][aria-modal="true"]')
  expect(dialog).not.toBeNull()
  return dialog!
})

describe('attachment validation & boundary decoders', () => {
  it('validates allowed image/pdf/audio types matching exact server sniff_mime set and rejects SVG, HTML, empty, and oversized files', () => {
    const exactServerMimes = [
      'image/png',
      'image/jpeg',
      'image/webp',
      'image/gif',
      'application/pdf',
      'audio/mpeg',
      'audio/wav',
      'audio/ogg',
      'audio/midi',
      'audio/mp4',
      'audio/webm',
      'video/mp4',
      'video/webm',
      'video/quicktime',
    ]
    for (const mime of exactServerMimes) {
      expect(validateAttachmentFile({ name: `sample.${mime.split('/')[1]}`, type: mime, size: 1024 })).toBeNull()
    }
    expect(validateAttachmentFile({ name: 'fallback.webp', type: '', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'voice.m4a', type: '', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'clip.webm', type: '', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'demo.mp4', type: '', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'clip.mov', type: '', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'song.mid', type: '', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'song.midi', type: '', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'note.wav', type: '', size: 100 })).toBeNull()

    // MIME alias normalization
    expect(resolveAttachmentMimeType({ name: 'song.mid', type: 'audio/x-midi' })).toBe('audio/midi')
    expect(resolveAttachmentMimeType({ name: 'song.mid', type: 'audio/mid' })).toBe('audio/midi')
    expect(resolveAttachmentMimeType({ name: 'voice.wav', type: 'audio/x-wav' })).toBe('audio/wav')
    expect(resolveAttachmentMimeType({ name: 'voice.wav', type: 'audio/wave' })).toBe('audio/wav')
    expect(resolveAttachmentMimeType({ name: 'clip.m4v', type: 'video/x-m4v' })).toBe('video/mp4')
    expect(resolveAttachmentMimeType({ name: 'renamed.png', type: 'application/x-msdownload' })).toBe('application/x-msdownload')

    expect(validateAttachmentFile({ name: 'xss.svg', type: 'image/svg+xml', size: 100 })).toContain('보안상')
    expect(validateAttachmentFile({ name: 'page.html', type: 'text/html', size: 100 })).toContain('보안상')
    expect(validateAttachmentFile({ name: 'empty.png', type: 'image/png', size: 0 })).toContain('빈 파일')
  })

  it('takes every declared type the attachment store takes, under the name the store keeps', () => {
    for (const [declared, stored] of Object.entries(STORED_MIME_BY_DECLARED)) {
      expect(resolveAttachmentMimeType({ name: 'file', type: declared }), declared).toBe(stored)
      expect(validateAttachmentFile({ name: 'file', type: declared, size: 100 }), declared).toBeNull()
    }
  })

  it('accepts text files the attachment store takes as text and keeps refusing HTML', () => {
    expect(validateAttachmentFile({ name: 'scores.csv', type: 'text/csv', size: 100 })).toBeNull()
    expect(validateAttachmentFile({ name: 'notes.md', type: '', size: 100 })).toBeNull()
    expect(resolveAttachmentMimeType({ name: 'notes.md', type: '' })).toBe('text/markdown')
    expect(resolveAttachmentMimeType({ name: 'main.ml', type: 'application/octet-stream' })).toBe('text/plain')
    expect(resolveAttachmentMimeType({ name: 'ci.yml', type: 'application/x-yaml' })).toBe('text/yaml')
    expect(ATTACHMENT_INPUT_ACCEPT).toContain('.csv')
    expect(validateAttachmentFile({ name: 'data.csv', type: 'text/html', size: 100 })).toContain('보안상')
    expect(validateAttachmentFile({ name: 'page.txt', type: 'text/x-unlisted', size: 100 })).toContain('지원하지 않는 형식')
  })

  it('decodes canonical AttachmentRef and rejects external or protocol-relative URLs', () => {
    const decoded = decodeAttachmentRef({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      sha256: ATT_SHA_A,
      url: ATT_URL_A,
      mime_type: 'image/png',
      kind: 'image',
      bytes: 1234,
      width: 640,
      height: 480,
      filename: 'shot.png',
      origin: 'tool_capture',
    })
    expect(decoded).toMatchObject({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      url: ATT_URL_A,
      width: 640,
      height: 480,
      filename: 'shot.png',
    })

    expect(decodeAttachmentRef({ url: 'https://evil.example/img.png', mime_type: 'image/png' })).toBeNull()
    expect(decodeAttachmentRef({ url: `//evil.example${ATT_URL_A}`, mime_type: 'image/png' })).toBeNull()
    expect(decodeAttachmentRef({ url: '/api/v1/attachments/not-valid', mime_type: 'image/png' })).toBeNull()
  })

  it('deduplicates attachments by attachment_id while merging richer metadata', () => {
    const sparse = decodeAttachmentRef({ t: 'attachment', attachment_id: ATT_ID_A, url: ATT_URL_A, mime_type: 'image/png', kind: 'image' })!
    const rich = makeAttachmentRef()
    const merged = dedupeAttachments([sparse, rich])
    expect(merged).toHaveLength(1)
    expect(merged[0]).toMatchObject({ width: 1280, height: 720, filename: 'screenshot.png', bytes: 4096 })
  })

  it('rejects a shared-session upload without making a request', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    const fetchImpl = vi.fn<typeof fetch>()
    const file = new File([PNG_BYTES], 'capture.png', { type: 'image/png' })

    await expect(uploadAttachment(file, { fetchImpl })).resolves.toMatchObject({
      ok: false,
      error: { kind: 'forbidden', code: 'shared_workspace_read_only' },
    })
    expect(fetchImpl).not.toHaveBeenCalled()
  })

  it('uploads raw binary to POST /api/v1/attachments with Content-Type, encoded X-Filename, and cookie + CSRF auth', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'att-csrf-123' })
    const ref = makeAttachmentRef({ filename: '화면캡처.png' })
    const fetchMock = vi.fn<typeof fetch>(async (_input, init) =>
      init?.method === 'POST' ? storedUpload(init, ref) : new Response(null, { status: 404 }),
    )
    const file = new File([PNG_BYTES], '화면캡처.png', { type: 'image/png' })
    const res = await uploadAttachment(file, { fetchImpl: fetchMock })
    expect(res.ok).toBe(true)
    if (res.ok) expect(res.value.attachment_id).toBe(ATT_ID_A)
    const [url, init] = fetchMock.mock.calls.at(-1)!
    expect(String(url)).toBe('/api/v1/attachments')
    expect(init?.method).toBe('POST')
    expect(init?.credentials).toBe('same-origin')
    const headers = init?.headers as Record<string, string>
    expect(headers['Content-Type']).toBe('image/png')
    expect(headers['x-masc-csrf-token']).toBe('att-csrf-123')
    expect(headers.Authorization).toBeUndefined()
    expect(headers['X-Filename']).toBe(encodeURIComponent('화면캡처.png'))
  })

  it('sends a file the server takes and stops one over the limit it states', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const sent: string[] = []
    const fetchImpl = vi.fn<typeof fetch>(async (url, init) => {
      if (init?.method !== 'POST') {
        return Response.json({ ok: true, data: { max_bytes: 40, max_video_bytes: 60 } })
      }
      sent.push(String(url))
      const video = init.body instanceof Blob && init.body.type === 'video/mp4'
      return storedUpload(init, { attachment_id: ATT_ID_A,
        mime_type: video ? 'video/mp4' : 'application/pdf', kind: video ? 'video' : 'document' })
    })
    const upload = async (name: string, type: string, bytes: number) => {
      const result = await uploadAttachment(new File([new Uint8Array(bytes)], name, { type }), { fetchImpl })
      return result.ok ? 'sent' : result.error.code
    }

    expect(await upload('a.pdf', 'application/pdf', 40)).toBe('sent')
    expect(await upload('a.pdf', 'application/pdf', 41)).toBe('payload_too_large')
    // The Artifacts import and the HWP editor declare no type; the name says it is a document.
    expect(await upload('a.hwpx', 'application/octet-stream', 41)).toBe('payload_too_large')
    expect(await upload('a.mp4', 'video/mp4', 60)).toBe('sent')
    expect(await upload('a.mp4', 'video/mp4', 61)).toBe('payload_too_large')
    expect(sent).toHaveLength(2)
  })
})

describe('<AttachmentComposer>', () => {
  it.each([undefined, 0, 4096])('restores a queued file with size %s without uploading it again', (bytes) => {
    const ref = decodeAttachmentRef({ ...makeAttachmentRef(), bytes })
    if (!ref) throw new Error('Expected a stored attachment')
    const item = uploadedItem(ref)
    const upload = vi.fn()
    let items: readonly ComposerAttachmentItem[] = [item]
    const change = (update: (prev: readonly ComposerAttachmentItem[]) => readonly ComposerAttachmentItem[]) => {
      items = update(items)
    }
    const view = render(html`<${AttachmentComposer} items=${items} onChange=${change} uploadImpl=${upload} />`)
    const sent = readyAttachmentsOf(items).map(toAttachmentWirePayload)
    expect(sent).toMatchObject([{ attachment_id: ATT_ID_A }])
    if (bytes === undefined || bytes === 0) {
      expect(formatAttachmentBytes(item.bytes)).toBeNull()
      expect(sent[0]).not.toHaveProperty('bytes')
    } else {
      expect(item.bytes).toBe(bytes)
      expect(sent[0]).toHaveProperty('bytes', bytes)
    }
    fireEvent.click(within(view.getByTestId('attachment-chip')).getByRole('button'))
    expect(readyAttachmentsOf(items)).toEqual([])
    expect(upload).not.toHaveBeenCalled()
  })

  function Harness({
    uploadImpl,
    onError,
    disabled = false,
  }: {
    readonly uploadImpl: typeof uploadAttachment
    readonly onError?: (m: string) => void
    readonly disabled?: boolean
  }) {
    const [items, setItems] = useState<readonly ComposerAttachmentItem[]>([])
    return html`
      <div>
        <${AttachmentComposer}
          items=${items}
          onChange=${setItems}
          disabled=${disabled}
          uploadImpl=${uploadImpl}
          onError=${onError}
        >
          <textarea aria-label="입력창" />
        <//>
        <div data-testid="ready-count">${readyAttachmentsOf(items).length}</div>
      </div>
    `
  }

  it('lets the attachment button open the native picker without exposing a second control', async () => {
    const upload = vi.fn<typeof uploadAttachment>().mockResolvedValue(ok(makeAttachmentRef()))
    const view = render(html`<${Harness} uploadImpl=${upload} />`)
    const input = view.getByTestId('attachment-file-input')
    if (!(input instanceof HTMLInputElement)) throw new Error('Missing native attachment input')
    const trigger = () => within(view.getByTestId('attachment-composer')).getByRole('button', { name: /첨부$/ })
    const opened = vi.fn()
    input.addEventListener('click', opened)
    expect(isInaccessible(input)).toBe(true)
    expect(input.accept).toBe(ATTACHMENT_INPUT_ACCEPT)
    fireEvent.click(trigger())
    expect(opened).toHaveBeenCalledTimes(1)
    const screenshot = new File([PNG_BYTES], 'screenshot.png', { type: 'image/png' })
    fireEvent.change(input, { target: { files: [screenshot] } })
    await waitFor(() => expect(view.getByTestId('ready-count').textContent).toBe('1'))
    expect(upload.mock.calls[0]?.[0]).toBe(screenshot)
    view.rerender(html`<${Harness} uploadImpl=${upload} disabled />`)
    expect(input.disabled).toBe(true)
    fireEvent.click(trigger())
    expect(opened).toHaveBeenCalledTimes(1)
    expect(upload).toHaveBeenCalledTimes(1)
  })

  it('keeps a custom picker usable only while its composer is enabled and mounted', () => {
    const picker: { current: (() => void) | null } = { current: null }
    const composer = (disabled: boolean) => html`
      <${AttachmentComposer} items=${[]} onChange=${vi.fn()} showTrigger=${false}
        pickerRef=${picker} disabled=${disabled} />
    `
    const view = render(composer(false))
    const input = view.getByTestId('attachment-file-input')
    const opened = vi.fn()
    input.addEventListener('click', opened)
    expect(isInaccessible(input)).toBe(true)
    picker.current?.()
    expect(opened).toHaveBeenCalledTimes(1)
    view.rerender(composer(true))
    picker.current?.()
    expect(opened).toHaveBeenCalledTimes(1)
    view.unmount()
    expect(picker.current).toBeNull()
  })

  it('handles clipboard paste, drag-and-drop, retry, and remove', async () => {
    const refA = makeAttachmentRef({ id: ATT_ID_A, attachment_id: ATT_ID_A, url: ATT_URL_A, filename: 'pasted.png' })
    const refB = makeAttachmentRef({ id: ATT_ID_B, attachment_id: ATT_ID_B, url: ATT_URL_B, filename: 'dropped.pdf', kind: 'document', mime_type: 'application/pdf' })
    const uploadMock = vi.fn<typeof uploadAttachment>()
      .mockResolvedValueOnce(ok(refA))
      .mockResolvedValueOnce(err({ kind: 'server', status: 500, code: 'err', message: '서버 일시 오류', retryable: true }))
      .mockResolvedValueOnce(ok(refB))

    const onError = vi.fn()
    const view = render(html`<${Harness} uploadImpl=${uploadMock} onError=${onError} />`)

    // 1. Clipboard paste of an image uploads immediately and shows thumbnail chip
    const pastedFile = new File([PNG_BYTES], 'pasted.png', { type: 'image/png' })
    const composerZone = view.getByTestId('attachment-composer')
    fireEvent.paste(composerZone, {
      clipboardData: {
        items: [{ kind: 'file', getAsFile: () => pastedFile }],
        files: [pastedFile],
      },
    })

    await waitFor(() => {
      expect(view.getByTestId('ready-count').textContent).toBe('1')
    })
    expect(view.getByText('pasted.png')).toBeTruthy()

    // 2. Drag-and-drop highlights drop zone, surfaces upload error, and recovers via Retry button
    fireEvent.dragEnter(composerZone, { dataTransfer: { types: ['Files'] } })
    expect(composerZone.getAttribute('data-drag-over')).toBe('true')
    expect(view.getByTestId('attachment-drop-overlay')).toBeTruthy()

    const droppedPdf = new File([new Uint8Array([0x25, 0x50, 0x44, 0x46])], 'dropped.pdf', { type: 'application/pdf' })
    fireEvent.drop(composerZone, {
      dataTransfer: {
        items: [{ kind: 'file', getAsFile: () => droppedPdf }],
        files: [droppedPdf],
      },
    })
    expect(composerZone.getAttribute('data-drag-over')).toBe('false')

    const retryBtn = await view.findByRole('button', { name: 'dropped.pdf 재시도' })
    expect(view.getByRole('alert').textContent).toContain('서버 일시 오류')
    expect(onError).not.toHaveBeenCalled()
    fireEvent.click(retryBtn)

    await waitFor(() => {
      expect(view.getByTestId('ready-count').textContent).toBe('2')
    })
    expect(view.queryByRole('alert')).toBeNull()

    // 3. Remove chip decrements ready count
    fireEvent.click(view.getByRole('button', { name: 'pasted.png 첨부 제거' }))
    expect(view.getByTestId('ready-count').textContent).toBe('1')
  })

  it('retires just the failure of the file that was retried or removed', async () => {
    const failed = (message: string) =>
      err({ kind: 'server' as const, status: 500, code: 'err', message, retryable: true })
    const upload = vi.fn<typeof uploadAttachment>()
      .mockResolvedValueOnce(failed('first failure'))
      .mockResolvedValueOnce(failed('second failure'))
      .mockResolvedValueOnce(ok(makeAttachmentRef({ filename: 'a.png' })))
    const rejected = vi.fn()
    const view = render(html`<${Harness} uploadImpl=${upload} onError=${rejected} />`)
    const files = ['a.png', 'b.png'].map(name => new File([PNG_BYTES], name, { type: 'image/png' }))
    fireEvent.change(view.getByTestId('attachment-file-input'), { target: { files } })
    const retry = await view.findByRole('button', { name: 'a.png 재시도' })
    await view.findByRole('button', { name: 'b.png 재시도' })
    expect(view.getByRole('alert').textContent).toContain('first failure')
    fireEvent.click(retry)
    await waitFor(() => expect(view.getByTestId('ready-count').textContent).toBe('1'))
    expect(upload).toHaveBeenCalledTimes(3)
    expect(upload.mock.calls[2]?.[0]).toBe(files[0])
    expect(view.getByRole('alert').textContent).not.toContain('first failure')
    expect(view.getByRole('alert').textContent).toContain('second failure')
    fireEvent.click(view.getByRole('button', { name: 'b.png 첨부 제거' }))
    expect(view.queryByRole('alert')).toBeNull()
    expect(view.getByTestId('ready-count').textContent).toBe('1')
    expect(rejected).not.toHaveBeenCalled()
  })

  it('drops a file over the limit, names it, and keeps the others', async () => {
    const uploadMock = vi.fn<typeof uploadAttachment>(async (file) => file.size > 4
      ? err({ kind: 'validation', status: null, code: 'payload_too_large', message: '파일이 너무 큽니다.', retryable: false })
      : ok(makeAttachmentRef()))
    const onError = vi.fn()
    const view = render(html`<${Harness} uploadImpl=${uploadMock} onError=${onError} />`)

    fireEvent.drop(view.getByTestId('attachment-composer'), {
      dataTransfer: {
        files: [
          new File([new Uint8Array(5)], 'large.pdf', { type: 'application/pdf' }),
          new File([new Uint8Array(4)], 'small.pdf', { type: 'application/pdf' }),
        ],
      },
    })

    await waitFor(() => expect(view.getByTestId('ready-count').textContent).toBe('1'))
    expect(onError).toHaveBeenCalledWith(expect.stringContaining('large.pdf'))
    expect(view.queryByRole('button', { name: 'large.pdf 첨부 제거' })).toBeNull()
  })

  it('renders 9-format document format badges (DOCX, HWP, HWPX, PDF) on composer chips and 9-format drop copy', async () => {
    const cases = [
      {
        id: `att_${'1'.repeat(64)}`,
        filename: 'spec.docx',
        mime: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        badge: 'DOCX',
      },
      {
        id: `att_${'2'.repeat(64)}`,
        filename: 'draft.hwp',
        mime: 'application/x-hwp',
        badge: 'HWP',
      },
      {
        id: `att_${'3'.repeat(64)}`,
        filename: 'plan.hwpx',
        mime: 'application/hwp+zip',
        badge: 'HWPX',
      },
      {
        id: `att_${'4'.repeat(64)}`,
        filename: 'report.pdf',
        mime: 'application/pdf',
        badge: 'PDF',
      },
    ] as const

    const uploadMock = vi.fn<typeof uploadAttachment>()
    for (const c of cases) {
      uploadMock.mockResolvedValueOnce(
        ok(
          makeAttachmentRef({
            id: c.id,
            attachment_id: c.id,
            url: `/api/v1/attachments/${c.id}`,
            filename: c.filename,
            kind: 'document',
            mime_type: c.mime,
          }),
        ),
      )
    }

    const view = render(html`<${Harness} uploadImpl=${uploadMock} />`)
    const composerZone = view.getByTestId('attachment-composer')

    fireEvent.dragEnter(composerZone, { dataTransfer: { types: ['Files'] } })
    expect(view.getByTestId('attachment-drop-overlay').textContent).toContain('문서(PDF·HWP·Office)')

    const files = cases.map(
      (c) => new File([new Uint8Array([0x50, 0x4b, 0x03, 0x04])], c.filename, { type: c.mime }),
    )
    fireEvent.drop(composerZone, {
      dataTransfer: {
        items: files.map((f) => ({ kind: 'file', getAsFile: () => f })),
        files,
      },
    })

    await waitFor(() => {
      expect(view.getByTestId('ready-count').textContent).toBe('4')
    })

    const chips = view.getAllByTestId('attachment-chip')
    expect(chips).toHaveLength(4)
    const icons = chips.map((chip) => chip.querySelector('.att-chip-icon')?.textContent?.trim())
    expect(icons).toEqual(['DOCX', 'HWP', 'HWPX', 'PDF'])
  })

  it('cancels file dragenter/dragover with dropEffect=none when disabled so browser does not navigate to dropped files', () => {
    const uploadMock = vi.fn<typeof uploadAttachment>()
    const view = render(html`<${Harness} uploadImpl=${uploadMock} disabled=${true} />`)
    const composerZone = view.getByTestId('attachment-composer')

    const makeDragEvent = (type: string, dataTransfer: Record<string, unknown>) => {
      const ev = new Event(type, { bubbles: true, cancelable: true })
      Object.defineProperty(ev, 'dataTransfer', { value: dataTransfer, configurable: true })
      return ev
    }

    // File dragenter & dragover are canceled with dropEffect = 'none' and no active drop overlay
    const enterTransfer: { types: string[]; dropEffect: string } = { types: ['Files'], dropEffect: 'copy' }
    const enterEv = makeDragEvent('dragenter', enterTransfer)
    composerZone.dispatchEvent(enterEv)
    expect(enterEv.defaultPrevented).toBe(true)
    expect(enterTransfer.dropEffect).toBe('none')
    expect(composerZone.getAttribute('data-drag-over')).toBe('false')
    expect(view.queryByTestId('attachment-drop-overlay')).toBeNull()

    const overTransfer: { types: string[]; dropEffect: string } = { types: ['Files'], dropEffect: 'copy' }
    const overEv = makeDragEvent('dragover', overTransfer)
    composerZone.dispatchEvent(overEv)
    expect(overEv.defaultPrevented).toBe(true)
    expect(overTransfer.dropEffect).toBe('none')
    expect(composerZone.getAttribute('data-drag-over')).toBe('false')

    // Dropping a file while disabled is canceled and ignored without uploading
    const droppedPng = new File([PNG_BYTES], 'blocked.png', { type: 'image/png' })
    const dropEv = makeDragEvent('drop', {
      types: ['Files'],
      items: [{ kind: 'file', getAsFile: () => droppedPng }],
      files: [droppedPng],
    })
    composerZone.dispatchEvent(dropEv)
    expect(dropEv.defaultPrevented).toBe(true)
    expect(uploadMock).not.toHaveBeenCalled()
    expect(view.getByTestId('ready-count').textContent).toBe('0')

    // Non-file text dragover is NOT hijacked
    const textOverEv = makeDragEvent('dragover', { types: ['text/plain'], dropEffect: 'move' })
    composerZone.dispatchEvent(textOverEv)
    expect(textOverEv.defaultPrevented).toBe(false)

    // Mid-drag disable transition clears any active drop overlay cleanly
    view.rerender(html`<${Harness} uploadImpl=${uploadMock} disabled=${false} />`)
    fireEvent.dragEnter(composerZone, { dataTransfer: { types: ['Files'] } })
    expect(composerZone.getAttribute('data-drag-over')).toBe('true')
    view.rerender(html`<${Harness} uploadImpl=${uploadMock} disabled=${true} />`)
    expect(composerZone.getAttribute('data-drag-over')).toBe('false')
  })
})

describe('<WorkspaceChatImage>, <AttachmentGallery>, and Markdown hydration', () => {
  it('fetches ?max_px=640 thumbnail for /api/v1/attachments/*, upgrades in lightbox, downloads ?download=1, and copies ID/URL', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    authSession.value = makeSignedInSession({ role: 'admin' })
    const requestedUrls: string[] = []
    const requestedInits: Array<RequestInit | undefined> = []
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      requestedUrls.push(String(input))
      requestedInits.push(init)
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal('fetch', fetchMock)

    const createObjectURL = vi.fn(() => 'blob:mock-download')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))
    const writeText = vi.fn(async () => undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })

    const att = makeAttachmentRef()
    const view = render(html`
      <${WorkspaceChatImage}
        path=${att.url}
        caption="브라우저 캡처"
        attachment=${att}
        workspaceEpoch=${currentSessionEpoch()}
      />
    `)

    await view.findByRole('img', { name: '브라우저 캡처' })
    expect(requestedUrls[0]).toBe(`${window.location.origin}${ATT_URL_A}?max_px=640`)
    expect(requestedInits[0]?.credentials).toBe('same-origin')
    expect(new Headers(requestedInits[0]?.headers).get('Authorization')).toBeNull()

    // Open lightbox modal
    fireEvent.click(view.getByRole('button', { name: '브라우저 캡처 크게 보기' }))
    const dialog = await lightboxDialog()
    fireEvent.click(view.getByRole('button', { name: '파일 정보와 작업' }))
    expect(dialog?.textContent).toContain('1280×720')
    expect(dialog?.textContent).toContain('image/png')
    expect(dialog?.textContent).toContain('도구 캡처')

    // Full-res upgrade request fires without max_px
    await waitFor(() => {
      expect(requestedUrls).toContain(`${window.location.origin}${ATT_URL_A}`)
    })

    // Download button triggers authenticated ?download=1 fetch
    fireEvent.click(view.getByRole('button', { name: '다운로드' }))
    await waitFor(() => {
      expect(requestedUrls).toContain(`${window.location.origin}${ATT_URL_A}?download=1`)
    })

    // Copy ID button copies attachment_id
    fireEvent.click(view.getByRole('button', { name: 'ID 복사' }))
    await waitFor(() => {
      expect(writeText).toHaveBeenCalledWith(ATT_ID_A)
    })

    await downloadsLetGo(revokeObjectURL, ['blob:mock-download'])
  })

  it('auto-loads WAV audio player card, renders 9-format <DocumentPreviewCard> for PDF, and keeps download fallback for non-document binaries in <AttachmentGallery>', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.endsWith('/rendition')) {
        return new Response(
          JSON.stringify({
            ok: true,
            data: {
              status: 'unavailable',
              unavailable: { kind: 'image_missing', setup_command: 'masc document-renderer-setup' },
            },
          }),
          { status: 200, headers: { 'Content-Type': 'application/json' } },
        )
      }
      return new Response(new Uint8Array([1, 2, 3, 4]), { status: 200, headers: { 'Content-Type': 'audio/wav' } })
    })
    vi.stubGlobal('fetch', fetchMock)
    const createObjectURL = vi.fn(() => 'blob:mock-audio')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const audioAtt = makeAttachmentRef({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      url: ATT_URL_A,
      kind: 'audio',
      mime_type: 'audio/wav',
      filename: 'voice.wav',
      bytes: 8192,
      width: null,
      height: null,
    })
    const docAtt = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'document',
      mime_type: 'application/pdf',
      filename: 'spec.pdf',
      bytes: 16384,
      width: null,
      height: null,
    })
    const fallbackAtt = makeAttachmentRef({
      id: `att_${'c'.repeat(64)}`,
      attachment_id: `att_${'c'.repeat(64)}`,
      url: `/api/v1/attachments/att_${'c'.repeat(64)}`,
      kind: 'document',
      mime_type: 'application/octet-stream',
      filename: 'archive.bin',
      bytes: 2048,
      width: null,
      height: null,
    })

    const view = render(html`
      <${AttachmentGallery} attachments=${[audioAtt, docAtt, fallbackAtt]} workspaceEpoch=${currentSessionEpoch()} />
    `)

    const audioCard = view.getByTestId('attachment-audio-card')
    expect(audioCard).toBeTruthy()
    expect(audioCard.textContent).toContain('WAV')
    expect(view.getByTestId('document-preview-card')).toBeTruthy()
    expect(view.getByText('spec.pdf')).toBeTruthy()
    expect(view.getByTestId('attachment-document-card')).toBeTruthy()
    expect(view.getByText('archive.bin')).toBeTruthy()

    // Auto-loads immediately without needing an extra click
    await waitFor(() => {
      const audioEl = view.container.querySelector('audio')
      expect(audioEl).not.toBeNull()
      expect(audioEl?.getAttribute('src')).toBe('blob:mock-audio')
    })
  })

  it('renders MIDI attachments with <MidiScorePlayer> (never <audio>) and Video attachments with <video controls> + lightbox', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.includes(ATT_ID_A)) {
        return new Response(MINIMAL_MIDI_BYTES, { status: 200, headers: { 'Content-Type': 'audio/midi' } })
      }
      if (url.includes('format=png')) {
        return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
      }
      return new Response(new Uint8Array([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70]), {
        status: 200,
        headers: { 'Content-Type': 'video/mp4' },
      })
    })
    vi.stubGlobal('fetch', fetchMock)
    let blobSeq = 0
    const createObjectURL = vi.fn(() => `blob:mock-media-${++blobSeq}`)
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const midiAtt = makeAttachmentRef({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      url: ATT_URL_A,
      kind: 'audio',
      mime_type: 'audio/midi',
      filename: 'theme.mid',
      bytes: MINIMAL_MIDI_BYTES.byteLength,
      width: null,
      height: null,
    })
    const videoAtt = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'video',
      mime_type: 'video/mp4',
      filename: 'capture.mp4',
      bytes: 120_000,
      width: 1280,
      height: 720,
    })

    const view = render(html`
      <${AttachmentGallery} attachments=${[midiAtt, videoAtt]} workspaceEpoch=${currentSessionEpoch()} />
    `)

    // MIDI uses MidiScorePlayer, NEVER native <audio>
    const midiCard = view.getByTestId('attachment-midi-card')
    expect(midiCard.querySelector('audio')).toBeNull()
    await waitFor(() => {
      expect(midiCard.querySelector('[data-testid="midi-player"]')).not.toBeNull()
    }, { timeout: 10000 })

    // Video uses <video controls> with poster and opens zoom modal
    const videoCard = view.getByTestId('attachment-video-card')
    expect(videoCard.textContent).toContain('MP4')
    expect(videoCard.textContent).toContain('1280×720')
    await waitFor(() => {
      const videoEl = videoCard.querySelector('video')
      expect(videoEl).not.toBeNull()
      expect(videoEl?.getAttribute('src')).toMatch(/^blob:mock-media-/)
    })

    const trigger = view.getByRole('button', { name: 'capture.mp4 크게 보기' })
    fireEvent.click(trigger)
    const dialog = await lightboxDialog()
    expect(dialog.querySelector('video')).not.toBeNull()
    expect(within(dialog).getByRole('button', { name: '다운로드' })).toBeTruthy()
    fireEvent.click(within(dialog).getByRole('button', { name: '닫기' }))
    await waitFor(() => expect(document.activeElement).toBe(trigger))
    expect(fireEvent.keyDown(trigger, { key: 'Enter', repeat: true })).toBe(false)

    // A delayed decode error on the original player removes the zoom trigger.
    fireEvent.click(trigger)
    await lightboxDialog()
    fireEvent.error(videoCard.querySelector('video')!)
    await waitFor(() => expect(view.queryByRole('dialog')).toBeNull())
    expect(within(videoCard).getByRole('alert')).toBeTruthy()
    const retry = within(videoCard).getByRole('button', { name: '다시 불러오기' })
    await waitFor(() => expect(document.activeElement).toBe(retry))
    fireEvent.click(retry)
    await within(videoCard).findByRole('button', { name: 'capture.mp4 크게 보기' })
    expect(videoCard.contains(document.activeElement)).toBe(true)
    expect(view.queryByRole('dialog')).toBeNull()

    // A native range fetch can also fail inside the portal itself.
    fireEvent.click(within(videoCard).getByRole('button', { name: 'capture.mp4 크게 보기' }))
    const reopened = await lightboxDialog()
    fireEvent.error(reopened.querySelector('video')!)
    await waitFor(() => expect(view.queryByRole('dialog')).toBeNull())
    const retryModal = within(videoCard).getByRole('button', { name: '다시 불러오기' })
    await waitFor(() => expect(document.activeElement).toBe(retryModal))
    fireEvent.click(retryModal)
    await within(videoCard).findByRole('button', { name: 'capture.mp4 크게 보기' })
  })

  it('hydrates same-origin /api/v1/attachments/* images inside MarkdownContent under cookie auth', async () => {
    authSession.value = makeSignedInSession({ role: 'admin' })
    const fetchMock = vi.fn<typeof fetch>(async () =>
      new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } }),
    )
    vi.stubGlobal('fetch', fetchMock)
    const createObjectURL = vi.fn(() => 'blob:hydrated-md-img')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const view = render(html`<${MarkdownContent} text=${`![차트](${ATT_URL_A})`} />`)

    await waitFor(() => {
      const img = view.container.querySelector('img')
      expect(img?.getAttribute('src')).toBe('blob:hydrated-md-img')
    })
    expect(fetchMock).toHaveBeenCalledTimes(1)
    const [url, init] = fetchMock.mock.calls[0]!
    expect(String(url)).toBe(`${window.location.origin}${ATT_URL_A}?max_px=640`)
    expect(init?.credentials).toBe('same-origin')
    expect(new Headers(init?.headers).get('Authorization')).toBeNull()
  })

  it('surfaces download failure errors on both lightbox and audio attachment cards', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = new URL(String(input), window.location.origin)
      if (url.searchParams.get('download') === '1') {
        return new Response('download forbidden', { status: 403 })
      }
      return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
    })
    vi.stubGlobal('fetch', fetchMock)

    const imgAtt = makeAttachmentRef()
    const audioAtt = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'audio',
      mime_type: 'audio/mp4',
      filename: 'note.m4a',
      width: null,
      height: null,
    })

    const view = render(html`
      <${AttachmentGallery} attachments=${[imgAtt, audioAtt]} workspaceEpoch=${currentSessionEpoch()} />
    `)

    // 1. Lightbox image download failure surfaces alert inside preview modal
    await view.findByRole('img', { name: 'screenshot.png' })
    fireEvent.click(view.getByRole('button', { name: 'screenshot.png 크게 보기' }))
    const dialog = await lightboxDialog()
    expect(dialog).not.toBeNull()
    fireEvent.click(view.getByRole('button', { name: '파일 정보와 작업' }))
    const lightboxDownloadBtn = within(dialog).getByRole('button', { name: '다운로드' })
    fireEvent.click(lightboxDownloadBtn)

    await waitFor(() => {
      const errBanner = dialog.querySelector('[data-testid="lightbox-download-error"]')
      expect(errBanner?.getAttribute('role')).toBe('alert')
      expect(errBanner?.textContent).toContain('403')
    })

    // 2. Audio card download failure surfaces alert on the audio card
    const audioCard = view.getByTestId('attachment-audio-card')
    const audioDownloadBtn = Array.from(audioCard.querySelectorAll('button')).find(
      (b) => b.textContent?.trim() === '다운로드',
    ) as HTMLButtonElement
    fireEvent.click(audioDownloadBtn)

    await waitFor(() => {
      const audioAlert = audioCard.querySelector('[role="alert"]')
      expect(audioAlert).not.toBeNull()
      expect(audioAlert?.textContent).toContain('403')
    })
  })

  it('handles audio and video fetch failures with ap-error + retry, media decode onError, poster failure ignore, and pre-viewport idle state', async () => {
    vi.stubGlobal('performance', timing)
    vi.stubGlobal('IntersectionObserver', undefined)
    let audioCalls = 0
    let videoCalls = 0
    let blobSeq = 0
    const fetchMock = vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.includes(ATT_ID_A)) {
        audioCalls += 1
        if (audioCalls === 1) return new Response('upstream error', { status: 502 })
        return new Response(new Uint8Array([1, 2, 3, 4]), { status: 200, headers: { 'Content-Type': 'audio/wav' } })
      }
      if (url.includes('format=png')) {
        return Promise.reject(new Error('poster unavailable'))
      }
      videoCalls += 1
      if (videoCalls === 1) return new Response('video unavailable', { status: 503 })
      return new Response(new Uint8Array([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70]), {
        status: 200,
        headers: { 'Content-Type': 'video/mp4' },
      })
    })
    vi.stubGlobal('fetch', fetchMock)
    const createObjectURL = vi.fn(() => `blob:retry-media-${++blobSeq}`)
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', Object.assign(URL, { createObjectURL, revokeObjectURL }))

    const audioAtt = makeAttachmentRef({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      url: ATT_URL_A,
      kind: 'audio',
      mime_type: 'audio/wav',
      filename: 'retry.wav',
      width: null,
      height: null,
    })
    const videoAtt = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'video',
      mime_type: 'video/mp4',
      filename: 'retry.mp4',
      width: 640,
      height: 360,
    })

    const view = render(html`
      <${AttachmentGallery} attachments=${[audioAtt, videoAtt]} workspaceEpoch=${currentSessionEpoch()} />
    `)

    const audioCard = view.getByTestId('attachment-audio-card')
    const videoCard = view.getByTestId('attachment-video-card')

    // 1. Initial fetch failure shows ap-error (and does NOT duplicate '비디오를 표시할 수 없습니다.')
    await waitFor(() => {
      expect(audioCard.querySelector('[role="alert"]')).not.toBeNull()
      expect(videoCard.querySelector('[role="alert"]')).not.toBeNull()
    })
    expect(videoCard.textContent).not.toContain('비디오를 표시할 수 없습니다.')

    // 2. Retry succeeds for both audio & video (while poster rejection is silently ignored)
    const audioRetry = Array.from(audioCard.querySelectorAll('button')).find((b) => b.textContent?.trim() === '다시 불러오기')!
    const videoRetry = Array.from(videoCard.querySelectorAll('button')).find((b) => b.textContent?.trim() === '다시 불러오기')!
    fireEvent.click(audioRetry)
    fireEvent.click(videoRetry)

    await waitFor(() => {
      expect(audioCard.querySelector('audio')).not.toBeNull()
      expect(videoCard.querySelector('video')).not.toBeNull()
    })
    expect(videoCard.querySelector('[role="alert"]')).toBeNull()

    // 3. A media error alone does not identify a codec failure. The player
    // can recover even if the user downloads a copy before trying again.
    const audio = audioCard.querySelector('audio')!
    const failure = playbackEvents(emit => {
      emit(audio, 'play', 0)
      emit(audio, 'waiting', 2)
      emit(audio, 'error', 6)
    })
    const detail = { media: 'audio', source: 'blob', outcome: 'error' }
    expect(failure).toEqual([
      { ms: 6, detail: { ...detail, phase: 'start' } },
      { ms: 6, detail: { ...detail, phase: 'attempt' } },
    ])
    fireEvent.error(videoCard.querySelector('video')!)

    await waitFor(() => {
      expect(within(audioCard).getByRole('alert')).toBeTruthy()
      expect(within(videoCard).getByRole('alert')).toBeTruthy()
      expect(audioCard.querySelector('audio')).toBeNull()
      expect(videoCard.querySelector('video')).toBeNull()
    })
    const files: string[] = []
    const addresses: string[] = []
    const save = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      files.push(this.download)
      addresses.push(this.href)
    })
    try {
      for (const [card, item, element] of [[audioCard, audioAtt, 'audio'], [videoCard, videoAtt, 'video']] as const) {
        fireEvent.click(within(card).getByRole('button', { name: '다운로드' }))
        await waitFor(() => expect(files).toContain(item.filename))
        fireEvent.click(within(card).getByRole('button', { name: '다시 불러오기' }))
        await waitFor(() => expect(card.querySelector(element)?.hasAttribute('src')).toBe(true))
        expect(within(card).queryByRole('alert')).toBeNull()
      }
      expect(addresses).toHaveLength(2)
      await downloadsLetGo(revokeObjectURL, addresses)
    } finally {
      save.mockRestore()
    }

    // 4. Pre-viewport video (IntersectionObserver not yet intersecting) shows idle placeholder, not error
    cleanup()
    vi.stubGlobal('IntersectionObserver', class {
      observe() {}
      disconnect() {}
      unobserve() {}
    })
    const idleView = render(html`
      <${AttachmentGallery} attachments=${[videoAtt]} workspaceEpoch=${currentSessionEpoch()} />
    `)
    const idleVideoCard = idleView.getByTestId('attachment-video-card')
    expect(idleVideoCard.querySelector('[data-testid="video-idle-placeholder"]')).not.toBeNull()
    expect(idleVideoCard.querySelector('[role="alert"]')).toBeNull()
    expect(idleVideoCard.textContent).not.toContain('비디오를 표시할 수 없습니다.')
  })

  it('maps 9 Office/HWP/PDF document MIME types and extensions to closed badges and invokes renderPreview hook', () => {
    expect(documentFormatBadge('application/pdf', 'spec.pdf')).toBe('PDF')
    expect(documentFormatBadge('application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'a.docx')).toBe('DOCX')
    expect(documentFormatBadge('application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'a.xlsx')).toBe('XLSX')
    expect(documentFormatBadge('application/vnd.openxmlformats-officedocument.presentationml.presentation', 'a.pptx')).toBe('PPTX')
    expect(documentFormatBadge('application/vnd.hancom.hwp', 'a.hwp')).toBe('HWP')
    expect(documentFormatBadge('application/vnd.hancom.hwpx', 'a.hwpx')).toBe('HWPX')
    expect(documentFormatBadge('text/csv', 'a.csv')).toBe('CSV')
    expect(documentFormatBadge('text/plain', 'notes.txt')).toBe('TXT')
    expect(documentFormatBadge('application/octet-stream', 'report.hwpx')).toBe('HWPX')

    const docAtt = makeAttachmentRef({
      kind: 'document',
      mime_type: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      filename: 'design.docx',
      width: null,
      height: null,
    })
    const view = render(html`
      <${DocumentAttachmentCard}
        attachment=${docAtt}
        renderPreview=${(att: AttachmentRef) => html`<div data-testid="custom-doc-preview">Preview ${att.filename}</div>`}
      />
    `)
    expect(view.getByTestId('attachment-document-card').textContent).toContain('DOCX')
    expect(view.getByTestId('custom-doc-preview').textContent).toBe('Preview design.docx')
  })

  it('renders YoutubeEmbedCard with zero third-party iframes before click and sandboxed youtube-nocookie iframe after click', () => {
    const invalidView = render(html`<${YoutubeEmbedCard} videoId="bad-id" />`)
    expect(invalidView.container.innerHTML).toBe('')
    invalidView.unmount()

    const view = render(html`
      <${YoutubeEmbedCard} videoId="dQw4w9WgXcQ" startSec=${42} label="데모 영상" />
    `)
    const card = view.getByTestId('youtube-embed-card')
    expect(card.querySelector('iframe')).toBeNull()
    expect(card.textContent).toContain('데모 영상')
    expect(card.textContent).toContain('0:42부터')

    fireEvent.click(view.getByTestId('youtube-play-btn'))
    const iframe = card.querySelector('iframe')
    expect(iframe).not.toBeNull()
    expect(iframe?.getAttribute('src')).toBe('https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?autoplay=1&start=42')
    expect(iframe?.getAttribute('sandbox')).toBe('allow-scripts allow-same-origin allow-presentation')
    expect(iframe?.getAttribute('referrerpolicy')).toBe('strict-origin-when-cross-origin')
  })

  it.each(['known', 'unknown'] as const)('plays ranges with %s attachment sizes, defers waveform reads and unloads both players', async size => {
    authSession.value = makeSignedInSession()
    vi.stubGlobal('performance', timing)
    vi.stubGlobal('IntersectionObserver', undefined)
    const reset = vi.spyOn(HTMLMediaElement.prototype, 'load').mockImplementation(() => {})
    const pause = vi.spyOn(HTMLMediaElement.prototype, 'pause').mockImplementation(() => {})
    const original: { id: string; range: string | null; bytes: number }[] = []
    const session = currentSessionEpoch()
    // A chat row can omit the length even when the server has the full file.
    const soundBytes = 4096
    const videoBytes = 120_000
    const sound = makeAttachmentRef({ kind: 'audio', mime_type: 'audio/wav', filename: 'speech.wav',
      bytes: size === 'known' ? soundBytes : null })
    const clip = makeAttachmentRef({ id: ATT_ID_B, attachment_id: ATT_ID_B, sha256: ATT_SHA_B, url: ATT_URL_B,
      kind: 'video', mime_type: 'video/mp4', filename: 'meeting.mp4', bytes: size === 'known' ? videoBytes : null })
    const stored = new Map([
      [sound.url, { item: sound, total: soundBytes }],
      [clip.url, { item: clip, total: videoBytes }],
    ])
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (request, init) => {
      const url = new URL(String(request), location.origin)
      if (url.searchParams.has('max_px')) return new Response(null, { status: 404 })
      const file = stored.get(url.pathname)
      if (!file) throw new Error('Unexpected attachment path')
      const { item, total } = file
      const range = new Headers(init?.headers).get('range')
      const bytes = range ? 1 : total
      original.push({ id: item.id, range, bytes })
      return new Response(new Uint8Array(bytes), {
        status: range ? 206 : 200, headers: {
          'Content-Type': item.mime_type, ...(range ? { 'Content-Range': `bytes 0-0/${total}` } : {}),
        },
      })
    }))
    try {
      const view = render(html`<${AttachmentGallery} attachments=${[sound, clip]} workspaceEpoch=${session} />`)
      const zoom = await view.findByRole('button', { name: 'meeting.mp4 크게 보기' })
      const waveform = await view.findByRole('button', { name: '파형 보기' })
      const inline = view.container.querySelector('video')!
      const audio = view.container.querySelector('audio')!
      expect([audio.src, inline.src]).toEqual([sound, clip].map(item => new URL(item.url, location.origin).href))
      expect(original).toHaveLength(2)
      expect(original).toEqual(expect.arrayContaining([sound, clip].map(item => ({ id: item.id, range: 'bytes=0-0', bytes: 1 }))))
      fireEvent.click(waveform)
      await waitFor(() => expect(original.filter(row => row.id === sound.id)).toEqual([
        { id: sound.id, range: 'bytes=0-0', bytes: 1 },
        { id: sound.id, range: null, bytes: soundBytes },
      ]))
      fireEvent.click(zoom)
      const modal = (await lightboxDialog()).querySelector('video')!
      expect(modal.src).toBe(inline.src)
      const counters = vi.fn().mockReturnValueOnce({ totalVideoFrames: 18, droppedVideoFrames: 2 })
        .mockReturnValueOnce({ totalVideoFrames: 38, droppedVideoFrames: 5 })
        .mockImplementation(() => { throw new Error('no decoder counters') })
      Object.defineProperty(inline, 'getVideoPlaybackQuality', { value: counters })
      const samples = playbackEvents(emit => {
        emit(audio, 'play', 0)
        emit(audio, 'waiting', 1)
        emit(inline, 'play', 3)
        emit(modal, 'play', 5)
        emit(audio, 'playing', 8)
        emit(inline, 'playing', 9)
        emit(modal, 'playing', 10)
        emit(audio, 'waiting', 11)
        emit(audio, 'waiting', 13)
        emit(audio, 'playing', 17)
        emit(audio, 'playing', 18)
        emit(inline, 'seeking', 20)
        emit(inline, 'waiting', 22)
        emit(inline, 'seeked', 24)
        emit(inline, 'playing', 25)
        emit(inline, 'pause', 28)
        emit(inline, 'play', 30)
        emit(inline, 'playing', 31)
        Object.defineProperty(inline, 'ended', { value: true })
        emit(inline, 'pause', 32)
        emit(inline, 'ended', 33)
        emit(audio, 'waiting', 34)
      })
      const video = { media: 'video', source: 'native' }
      const soundSample = { media: 'audio', source: 'native' }
      expect(samples).toEqual([
        { ms: 8, detail: { ...soundSample, phase: 'start', outcome: 'playing' } },
        { ms: 6, detail: { ...video, phase: 'start', outcome: 'playing' } },
        { ms: 5, detail: { ...video, phase: 'start', outcome: 'playing' } },
        { ms: 6, detail: { ...soundSample, phase: 'rebuffer', outcome: 'playing' } },
        { ms: 4, detail: { ...video, phase: 'seek', outcome: 'seeked' } },
        { ms: 25, detail: { ...video, phase: 'attempt', outcome: 'pause', frames: { total: 20, dropped: 3 } } },
        { ms: 1, detail: { ...video, phase: 'resume', outcome: 'playing' } },
        { ms: 2, detail: { ...video, phase: 'attempt', outcome: 'ended' } },
      ])
      const playing = [audio, inline, modal]
      for (const element of playing) Object.defineProperty(element, 'paused', { configurable: true, value: false })
      pause.mockClear()
      reset.mockClear()
      act(() => { bumpSessionEpoch() })
      expect(playbackEvents(emit => {
        for (const el of playing) {
          emit(el, 'playing', 36)
          emit(el, 'pause', 37)
          emit(el, 'play', 39)
          emit(el, 'playing', 40)
        }
      })).toEqual([])
      for (const element of playing) {
        expect(element.hasAttribute('src')).toBe(false)
        expect(element.hasAttribute('poster')).toBe(false)
        expect(pause.mock.contexts).toContain(element)
        expect(reset.mock.contexts).toContain(element)
      }
      expect(original.filter(row => row.id === clip.id).map(row => row.bytes)).toEqual([1])
    } finally {
      cleanup()
      pause.mockRestore()
      reset.mockRestore()
    }
  })

  it('does not keep a previous audio source behind an updated title when the next read fails', async () => {
    authSession.value = makeSignedInSession()
    vi.stubGlobal('IntersectionObserver', undefined)
    const release = vi.fn()
    vi.stubGlobal('URL', class extends URL {
      static createObjectURL() { return 'blob:original-source' }
      static revokeObjectURL(url: string) { release(url) }
    })
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async input =>
      String(input).endsWith(ATT_URL_A)
        ? new Response(new Uint8Array([1, 2]), { headers: { 'Content-Type': 'audio/mpeg' } })
        : new Response(null, { status: 403 })))
    const player = (id: string, url: string, filename: string) => html`
      <${AudioAttachmentCard} attachment=${makeAttachmentRef({
        id, attachment_id: id, sha256: id.slice(4), url, filename, kind: 'audio', mime_type: 'audio/mpeg',
      })} />
    `
    const view = render(player(ATT_ID_A, ATT_URL_A, 'first.mp3'))
    await waitFor(() => expect(view.container.querySelector('audio')?.getAttribute('src')).toBe('blob:original-source'))
    view.rerender(player(ATT_ID_B, ATT_URL_B, 'second.mp3'))
    expect(view.getByText('second.mp3')).toBeTruthy()
    expect(view.container.querySelector('audio')).toBeNull()
    expect(await view.findByRole('alert')).toBeTruthy()
    expect(view.container.querySelector('audio')).toBeNull()
    expect(release.mock.calls).toEqual([['blob:original-source']])
  })

  it('cycles VideoAttachmentCard playback rate and renders AudioAttachmentCard waveform when OfflineAudioContext decodes PCM', async () => {
    vi.stubGlobal('IntersectionObserver', undefined)
    vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
      const url = String(input)
      if (url.includes(ATT_ID_A)) {
        return new Response(new Uint8Array([0x52, 0x49, 0x46, 0x46]), { status: 200, headers: { 'Content-Type': 'audio/wav' } })
      }
      if (url.includes('format=png')) {
        return new Response(PNG_BYTES, { status: 200, headers: { 'Content-Type': 'image/png' } })
      }
      return new Response(new Uint8Array([0, 0, 0, 0x18]), { status: 200, headers: { 'Content-Type': 'video/mp4' } })
    }))
    let seq = 0
    vi.stubGlobal('URL', Object.assign(URL, {
      createObjectURL: vi.fn(() => `blob:rich-${++seq}`),
      revokeObjectURL: vi.fn(),
    }))
    vi.stubGlobal('OfflineAudioContext', class {
      async decodeAudioData() {
        return {
          duration: 12,
          numberOfChannels: 1,
          getChannelData: () => new Float32Array([0.1, 0.5, 0.9, 0.3]),
        }
      }
    })

    const audioAtt = makeAttachmentRef({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      url: ATT_URL_A,
      kind: 'audio',
      mime_type: 'audio/wav',
      filename: 'wave.wav',
      width: null,
      height: null,
    })
    const videoAtt = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'video',
      mime_type: 'video/mp4',
      filename: 'rate.mp4',
      width: 640,
      height: 360,
    })

    const view = render(html`
      <div>
        <${AudioAttachmentCard} attachment=${audioAtt} workspaceEpoch=${currentSessionEpoch()} />
        <${VideoAttachmentCard} attachment=${videoAtt} workspaceEpoch=${currentSessionEpoch()} />
      </div>
    `)

    await waitFor(() => {
      expect(view.getByTestId('attachment-audio-waveform')).toBeTruthy()
      expect(view.getByTestId('video-rate-toggle')).toBeTruthy()
    })

    const rateBtn = view.getByTestId('video-rate-toggle')
    expect(rateBtn.textContent?.trim()).toBe('1x')
    fireEvent.click(rateBtn)
    expect(rateBtn.textContent?.trim()).toBe('1.25x')
    fireEvent.click(rateBtn)
    expect(rateBtn.textContent?.trim()).toBe('1.5x')
    fireEvent.click(rateBtn)
    expect(rateBtn.textContent?.trim()).toBe('2x')
    fireEvent.click(rateBtn)
    expect(rateBtn.textContent?.trim()).toBe('1x')
  })

  it('moves focus to the next attachment remove button and falls back to the trigger when the last chip is removed', () => {
    const first = uploadedItem(makeAttachmentRef({ id: ATT_ID_A, attachment_id: ATT_ID_A, url: ATT_URL_A, filename: 'first.png' }))
    const second = uploadedItem(makeAttachmentRef({ id: ATT_ID_B, attachment_id: ATT_ID_B, url: ATT_URL_B, filename: 'second.png' }))

    function Harness() {
      const [items, setItems] = useState<readonly ComposerAttachmentItem[]>([first, second])
      return html`<${AttachmentComposer} items=${items} onChange=${setItems} />`
    }

    const view = render(html`<${Harness} />`)
    const removeFirst = view.getByRole('button', { name: 'first.png 첨부 제거' })
    const removeSecond = view.getByRole('button', { name: 'second.png 첨부 제거' })

    removeFirst.focus()
    expect(document.activeElement).toBe(removeFirst)

    act(() => {
      fireEvent.click(removeFirst)
    })
    expect(view.queryByRole('button', { name: 'first.png 첨부 제거' })).toBeNull()
    expect(document.activeElement).toBe(removeSecond)
    expect(fireEvent.keyDown(removeSecond, { key: 'Enter', repeat: true })).toBe(false)

    act(() => {
      fireEvent.click(removeSecond)
    })
    expect(view.queryByTestId('attachment-chip-tray')).toBeNull()
    const triggerBtn = view.getByRole('button', { name: /첨부/ })
    expect(document.activeElement).toBe(triggerBtn)
  })

  it('sets title tooltips on truncated .att-card-title elements across attachment cards', () => {
    vi.stubGlobal('IntersectionObserver', class {
      observe() {}
      unobserve() {}
      disconnect() {}
    })
    const docAtt = makeAttachmentRef({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      url: ATT_URL_A,
      kind: 'document',
      mime_type: 'application/pdf',
      filename: 'quarterly-architecture-design-review-final-v3.pdf',
      width: null,
      height: null,
    })
    const audioAtt = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'audio',
      mime_type: 'audio/mpeg',
      filename: 'long-keeper-voice-recording-2026.mp3',
      width: null,
      height: null,
    })
    const videoAtt = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'video',
      mime_type: 'video/mp4',
      filename: 'keeper-demo-walkthrough-capture.mp4',
      width: 640,
      height: 360,
    })
    const view = render(html`
      <div>
        <${DocumentAttachmentCard} attachment=${docAtt} />
        <${AudioAttachmentCard} attachment=${audioAtt} workspaceEpoch=${currentSessionEpoch()} />
        <${VideoAttachmentCard} attachment=${videoAtt} workspaceEpoch=${currentSessionEpoch()} />
        <${YoutubeEmbedCard} videoId="dQw4w9WgXcQ" label="Long Architecture Walkthrough Recording" />
      </div>
    `)
    const docTitle = view.getByTestId('attachment-document-card').querySelector('.att-card-title')
    const audioTitle = view.getByTestId('attachment-audio-card').querySelector('.att-card-title')
    const videoTitle = view.getByTestId('attachment-video-card').querySelector('.att-card-title')
    const ytTitle = view.getByTestId('youtube-embed-card').querySelector('.att-card-title')
    expect(docTitle?.getAttribute('title')).toBe('quarterly-architecture-design-review-final-v3.pdf')
    expect(audioTitle?.getAttribute('title')).toBe('long-keeper-voice-recording-2026.mp3')
    expect(videoTitle?.getAttribute('title')).toBe('keeper-demo-walkthrough-capture.mp4')
    expect(ytTitle?.getAttribute('title')).toBe('Long Architecture Walkthrough Recording')
  })

  it('finishes DocumentAttachmentCard downloads after a switch or unmount, and ignores same-tick re-entry', async () => {
    const docA = makeAttachmentRef({
      id: ATT_ID_A,
      attachment_id: ATT_ID_A,
      url: ATT_URL_A,
      kind: 'document',
      mime_type: 'application/pdf',
      filename: 'first.pdf',
      width: null,
      height: null,
    })
    const docB = makeAttachmentRef({
      id: ATT_ID_B,
      attachment_id: ATT_ID_B,
      url: ATT_URL_B,
      kind: 'document',
      mime_type: 'application/pdf',
      filename: 'second.pdf',
      width: null,
      height: null,
    })

    const calls: Array<{ readonly signal: AbortSignal | null | undefined; readonly resolve: (res: Response) => void }> = []
    vi.stubGlobal('fetch', vi.fn<typeof fetch>((_input, init) => new Promise<Response>((resolve) => {
      calls.push({ signal: init?.signal, resolve })
    })))
    const anchorClick = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
    const createObjectURL = vi.fn(() => 'blob:doc-card')
    const revokeObjectURL = vi.fn()
    vi.stubGlobal('URL', class extends URL {
      static override createObjectURL = createObjectURL
      static override revokeObjectURL = revokeObjectURL
    })

    const view = render(html`<${DocumentAttachmentCard} attachment=${docA} />`)
    const btn = view.getByRole('button', { name: '다운로드' }) as HTMLButtonElement

    act(() => {
      btn.click()
      btn.click()
    })
    await waitFor(() => expect(calls).toHaveLength(1))

    // Switch attachment while Doc A is still pending.
    view.rerender(html`<${DocumentAttachmentCard} attachment=${docB} />`)
    expect(calls[0]!.signal?.aborted).toBe(false)
    expect((view.getByRole('button', { name: '다운로드' }) as HTMLButtonElement).disabled).toBe(false)

    await act(async () => {
      calls[0]!.resolve(new Response('error', { status: 500 }))
      await Promise.resolve()
    })
    expect(view.queryByRole('alert')).toBeNull()

    // Start Doc B download and unmount before settlement.
    fireEvent.click(view.getByRole('button', { name: '다운로드' }))
    await waitFor(() => expect(calls).toHaveLength(2))
    view.unmount()
    expect(calls[1]!.signal?.aborted).toBe(false)
    expect(anchorClick).not.toHaveBeenCalled()

    calls[1]!.resolve(new Response('pdf bytes', { status: 200, headers: { 'Content-Type': 'application/pdf' } }))
    await waitFor(() => expect(anchorClick).toHaveBeenCalledTimes(1))
    expect(createObjectURL).toHaveBeenCalledTimes(1)
    await downloadsLetGo(revokeObjectURL, ['blob:doc-card'])
  })
})
