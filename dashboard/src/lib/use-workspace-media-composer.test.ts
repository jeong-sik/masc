import { storedUpload } from '../test-support/attachment-upload'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from './html'
import { act, render, renderHook } from '@testing-library/react'
import { useState, type SyntheticEvent } from 'react'
import { authSession, resetAuthStateForTests, wipeTransientSecrets } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import { RoutedScreen } from '../test-support/routed-screen'
import { resourceCache } from '../core/resource-cache'
import { TasksTab } from '../workspaces/work/tasks-tab'
import { useWorkspaceMediaComposer } from './use-workspace-media-composer'

const VALID_SHA = 'c'.repeat(64)
const VALID_ATT_ID = `att_${VALID_SHA}`
const VALID_ATT_URL = `/api/v1/attachments/${VALID_ATT_ID}`
const PNG_BYTES = new Uint8Array([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
])

function makeAttachmentUploadResponse(init: RequestInit, sha: string, filename: string) {
  return storedUpload(init, {
    attachment_id: `att_${sha}`, mime_type: 'image/png', kind: 'image', width: 64, height: 64, filename,
  })
}

function serveUploads(reply: (request: RequestInit) => Response) {
  const upload = vi.fn(reply)
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    if (String(input) === '/api/v1/attachments/limits' && init?.method === 'GET') {
      return Response.json({ data: { max_bytes: 4096, max_video_bytes: 4096 } })
    }
    if (String(input) === '/api/v1/attachments' && init?.method === 'POST') return upload(init)
    return new Response(null, { status: 404 })
  }))
  return upload
}

function TestComposer({
  draftKey,
  initialValue = '',
}: {
  draftKey: string
  initialValue?: string
}) {
  const [value, setValue] = useState(initialValue)
  const media = useWorkspaceMediaComposer({
    value,
    onChange: setValue,
    draftKey,
  })
  return html`
    <div
      data-testid="dropzone"
      onDragEnter=${media.handleDragEnter}
      onDragOver=${media.handleDragOver}
      onDragLeave=${media.handleDragLeave}
      onDrop=${media.handleDrop}
    >
      <textarea
        ref=${media.textareaRef}
        data-testid="ta"
        value=${value}
        onInput=${(e: SyntheticEvent) => {
          media.syncSelection()
          setValue((e.target as HTMLTextAreaElement).value)
        }}
        onPaste=${media.handlePaste}
        onSelect=${media.syncSelection}
      />
      ${media.uploading && html`<span data-testid="uploading">uploading</span>`}
    </div>
  `
}

describe('useWorkspaceMediaComposer', () => {
  let container: HTMLDivElement

  beforeEach(() => {
    container = document.createElement('div')
    document.body.appendChild(container)
    resourceCache.clearAll()
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin', csrfToken: 'csrf-composer-1' })
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    resourceCache.clearAll()
    wipeTransientSecrets()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('retries only visible transport failures and never resends an already stored file', async () => {
    const old = new File([PNG_BYTES], 'old.png', { type: 'image/png' })
    const fresh = new File([PNG_BYTES], 'fresh.png', { type: 'image/png' })
    let failures = 2
    const upload = serveUploads(init => {
      if (failures-- > 0) return new Response(null, { status: 503 })
      return makeAttachmentUploadResponse(init, VALID_SHA, fresh.name)
    })
    const insert = vi.fn(async (): Promise<never> => { throw new Error('connection lost') })
    const { result, unmount } = renderHook(() => useWorkspaceMediaComposer({
      value: '', onChange: vi.fn(), draftKey: 'draft', onUploadedAttachment: insert,
    }))
    await act(() => result.current.handleUploadFiles([old]))
    await act(() => result.current.handleUploadFiles([fresh]))
    expect(result.current.uploadQueue.map(item => item.status)).toEqual(['error'])
    await act(() => result.current.retryFailedUploads())
    expect(result.current.uploadQueue).toMatchObject([{
      status: 'insertion_unknown', attachment: { id: VALID_ATT_ID },
    }])
    await act(() => result.current.retryFailedUploads())
    expect(insert).toHaveBeenCalledTimes(1)
    const requests = upload.mock.calls.map(([request]) => request.body)
    expect(requests).toHaveLength(3)
    expect(requests[0]).toBe(old)
    expect(requests[1]).toBe(fresh)
    expect(requests[2]).toBe(fresh)
    unmount()
  })

  it('never retries an unreadable success, a lost reply or a rejected file', async () => {
    const file = new File([PNG_BYTES], 'photo.png', { type: 'image/png' })
    const insert = vi.fn(async () => 'saved' as const)
    const upload = serveUploads(() => new Response(null, { status: 413 }))
    upload.mockReturnValueOnce(Response.json({ ok: true }, { status: 201 }))
    upload.mockImplementationOnce(() => { throw new Error('connection lost') })
    const { result, unmount } = renderHook(() => useWorkspaceMediaComposer({
      value: '', onChange: vi.fn(), draftKey: 'draft', onUploadedAttachment: insert,
    }))
    await act(() => result.current.handleUploadFiles([file, file, file]))
    expect(result.current.uploadQueue.map(item => item.status)).toEqual(['storage_unknown', 'storage_unknown', 'rejected'])
    await act(() => result.current.retryFailedUploads())
    expect(upload).toHaveBeenCalledTimes(3)
    expect(insert).not.toHaveBeenCalled()
    unmount()
  })

  it('stops the next send when canceled during a successful insertion', async () => {
    const file = new File([PNG_BYTES], 'first.png', { type: 'image/png' })
    const upload = serveUploads(init => makeAttachmentUploadResponse(init, VALID_SHA, file.name))
    let cancel: () => void
    const { result, unmount } = renderHook(() => useWorkspaceMediaComposer({
      value: '', onChange: vi.fn(), draftKey: 'draft',
      onUploadedAttachment: async () => {
        cancel()
        return 'saved'
      },
    }))
    cancel = result.current.cancelUpload
    await act(() => result.current.handleUploadFiles([file, file]))
    expect(result.current.uploadQueue.map(item => item.status)).toEqual(['done', 'not_sent'])
    expect(upload).toHaveBeenCalledTimes(1)
    unmount()
  })

  it('aborts in-flight uploads and prevents stale insertion when draftKey changes', async () => {
    let capturedSignal: AbortSignal | undefined
    let resolveUpload!: () => void
    globalThis.fetch = vi.fn<typeof fetch>((_input, init) => {
      if (init?.method !== 'POST') return Promise.resolve(new Response(null, { status: 404 }))
      capturedSignal = init.signal ?? undefined
      return new Promise<Response>(resolve => {
        resolveUpload = () => resolve(makeAttachmentUploadResponse(init, VALID_SHA, 'late.png'))
      })
    })

    render(html`<${TestComposer} draftKey="wiki:edit:page-1" initialValue="Draft 1 " />`, { container })
    const ta = container.querySelector<HTMLTextAreaElement>('[data-testid="ta"]')!
    const file = new File([PNG_BYTES], 'late.png', { type: 'image/png' })
    const paste = new Event('paste', { bubbles: true, cancelable: true })
    Object.defineProperty(paste, 'clipboardData', {
      value: { files: [file], items: [], types: ['Files'] },
    })
    ta.dispatchEvent(paste)

    await vi.waitFor(() => {
      expect(capturedSignal).toBeDefined()
      expect(container.querySelector('[data-testid="uploading"]')).not.toBeNull()
    })

    // Switch draft target while upload is still in flight
    render(html`<${TestComposer} draftKey="wiki:edit:page-2" initialValue="Draft 1 " />`, { container })

    await vi.waitFor(() => {
      expect(capturedSignal?.aborted).toBe(true)
      expect(container.querySelector('[data-testid="uploading"]')).toBeNull()
    })

    // Even if the mock resolves late, the new draft must stay untouched
    resolveUpload()
    await new Promise((r) => setTimeout(r, 20))

    expect(ta.value).toBe('Draft 1 ')
  })

  it('wires image paste upload via POST /api/v1/attachments into live TasksTab new-task composer', async () => {
    const fetchMock = vi.fn<typeof fetch>(async (input, init) => {
      const url = String(input)
      if (url === '/api/v1/attachments' && init?.method === 'POST') {
        return makeAttachmentUploadResponse(init, VALID_SHA, 'task-shot.png')
      }
      return new Response(JSON.stringify({ goals: [], count: 0 }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    })
    globalThis.fetch = fetchMock

    render(html`<${RoutedScreen} screen=${TasksTab} subroute="tasks" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
    const openBtn = await vi.waitFor(() => {
      const btn = [...container.querySelectorAll<HTMLButtonElement>('button')].find((b) =>
        b.textContent?.includes('+ 새 Task'),
      )
      expect(btn).toBeDefined()
      return btn!
    })
    openBtn.click()

    const ta = await vi.waitFor(() => {
      const el = container.querySelector<HTMLTextAreaElement>('#new-task-desc')
      expect(el).not.toBeNull()
      return el!
    })
    const file = new File([PNG_BYTES], 'task-shot.png', { type: 'image/png' })
    const paste = new Event('paste', { bubbles: true, cancelable: true })
    Object.defineProperty(paste, 'clipboardData', {
      value: { files: [file], items: [], types: ['Files'] },
    })
    ta.dispatchEvent(paste)

    await vi.waitFor(() => {
      expect(ta.value).toContain(`![task-shot](${VALID_ATT_URL})`)
    }, { timeout: 5000 })
  })
})
