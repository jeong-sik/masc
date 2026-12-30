// @vitest-environment jsdom
import { storedUpload } from '../test-support/attachment-upload'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, workspaceTargets } from '../core/auth'
import { makeSignedInSession } from '../test-support/auth-session'
import {
  downloadAttachment, downloadDocumentRenditionPdf, fetchAttachmentBlob, fetchAttachmentPlayback,
  fetchDocumentPageBlob, fetchDocumentText, uploadAttachment,
} from './attachments'

const id = 'att_' + 'a'.repeat(64)
const file = { id, attachment_id: id, url: '/api/v1/attachments/' + id, filename: 'scan.pdf', mime_type: 'application/pdf' }
const bytes = new Uint8Array([1, 2, 3])

beforeEach(() => {
  resetAuthStateForTests()
  authSession.value = makeSignedInSession()
})
afterEach(() => {
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('Attachment session ownership', () => {
  it('binds playback only after a one-byte same-origin read and does not buffer the probe', async () => {
    workspaceTargets.value = [{ id: 'default', label: 'Default', baseUrl: '/ws/studio' }]
    const cancelled = vi.fn()
    const body = new ReadableStream<Uint8Array>({
      start(controller) { controller.enqueue(bytes.slice(0, 1)) }, cancel: cancelled,
    })
    const response = new Response(body, {
      status: 206, headers: { 'Content-Type': 'audio/mpeg', 'Content-Range': 'bytes 0-0/9372214' },
    })
    const buffer = vi.spyOn(response, 'arrayBuffer')
    const fetchImpl = vi.fn<typeof fetch>(async () => response)
    const result = await fetchAttachmentPlayback(file.url, 'audio', { fetchImpl })
    const [url, init] = fetchImpl.mock.calls[0]!
    expect(String(url)).toBe(new URL('/ws/studio' + file.url, location.origin).href)
    expect(init).toMatchObject({ credentials: 'same-origin', mode: 'same-origin', redirect: 'error', cache: 'no-store' })
    expect(new Headers(init?.headers).get('range')).toBe('bytes=0-0')
    expect(cancelled).toHaveBeenCalledOnce()
    expect(buffer).not.toHaveBeenCalled()
    expect(result).toEqual({ ok: true, value: { playbackUrl: url, totalBytes: 9372214 } })
  })

  it('uses a full response to a range request once on a server without range support', async () => {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response(bytes, { headers: { 'Content-Type': 'video/webm' } }))
    const result = await fetchAttachmentPlayback(file.url, 'video', { fetchImpl })
    expect(result).toMatchObject({ ok: true, value: { blob: { size: bytes.length, type: 'video/webm' } } })
    expect(fetchImpl).toHaveBeenCalledOnce()
  })

  it('drops an accepted job response without playing its body or requesting it again', async () => {
    const response = Response.json({ state: 'queued' }, { status: 202 })
    const read = vi.spyOn(response, 'arrayBuffer')
    const fetchImpl = vi.fn<typeof fetch>(async () => response)
    expect(await fetchAttachmentPlayback(file.url, 'audio', { fetchImpl }))
      .toMatchObject({ ok: false, error: { status: 202, code: 'invalid_playback_range' } })
    expect(read).not.toHaveBeenCalled()
    expect(response.bodyUsed).toBe(true)
    expect(fetchImpl).toHaveBeenCalledOnce()
  })

  it('rejects an empty playback body even when the server omits the length', async () => {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response(null, { headers: { 'Content-Type': 'video/webm' } }))
    expect(await fetchAttachmentPlayback(file.url, 'video', { fetchImpl }))
      .toMatchObject({ ok: false, error: { kind: 'decode', code: 'empty_body', retryable: false } })
    expect(fetchImpl).toHaveBeenCalledOnce()
  })

  it.each([
    [206, 'bytes 0-0/12', 'text/html'], [206, 'bytes 0-0/10', 'audio/mp4'],
    [206, 'bytes 2-2/10', 'video/mp4'], [206, 'bytes 0-0/*', 'video/mp4'],
    [206, 'bytes 0-0/0', 'video/webm'], [403, '', 'application/json'], [416, 'bytes */0', 'text/plain'],
  ] as const)('rejects an unusable media response %s %s %s without a second read', async (status, range, type) => {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response(bytes, {
      status, headers: { 'Content-Type': type, 'Content-Range': range },
    }))
    expect((await fetchAttachmentPlayback(file.url, 'video', { fetchImpl })).ok).toBe(false)
    expect(fetchImpl).toHaveBeenCalledOnce()
  })

  it('checks the session again while releasing a successful probe', async () => {
    const fetchImpl = async () => new Response(new ReadableStream<Uint8Array>({
      cancel() { bumpSessionEpoch() },
    }), { status: 206, headers: { 'Content-Type': 'video/webm', 'Content-Range': 'bytes 0-0/23' } })
    expect(await fetchAttachmentPlayback(file.url, 'video', { fetchImpl }))
      .toMatchObject({ ok: false, error: { kind: 'epoch_stale' } })
  })

  it('never hands a legacy, derived or off-site path directly to a player', async () => {
    const fetchImpl = vi.fn<typeof fetch>(async () => new Response(bytes))
    for (const path of [file.url + '?download=1', '/api/v1/media/' + id.slice(4)]) {
      expect(await fetchAttachmentPlayback(path, 'audio', { fetchImpl }))
        .toMatchObject({ ok: true, value: { blob: { size: bytes.length } } })
    }
    const rejected = await fetchAttachmentPlayback('https://external.invalid' + file.url, 'audio', { fetchImpl })
    expect(rejected.ok).toBe(false)
    expect(fetchImpl.mock.calls.map(([, init]) => new Headers(init?.headers).get('range'))).toEqual([null, null])
  })

  it.each(['preview', 'thumbnail', 'download', 'page', 'pdf', 'playback'] as const)(
    'stops a %s when the session changes while reading a successful body', async kind => {
      const mime = kind === 'playback' ? 'audio/mpeg' : 'image/png'
      const response = new Response(bytes, { headers: { 'Content-Type': mime } })
      const read = vi.spyOn(response, 'arrayBuffer').mockImplementation(async () => {
        bumpSessionEpoch()
        // A transport may already have buffered the complete response.
        return bytes.slice().buffer
      })
      const fetchImpl = vi.fn<typeof fetch>(async () => response)
      const click = vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => {})
      const create = vi.fn(() => 'blob:discarded')
      vi.stubGlobal('URL', class extends URL { static createObjectURL = create })

      const options = { fetchImpl }
      const run = () => {
        switch (kind) {
          case 'preview': return fetchAttachmentBlob(file.url, options)
          case 'thumbnail': return fetchAttachmentBlob(file.url, { ...options, maxPx: 320, requireRasterImage: true })
          case 'download': return downloadAttachment(file, options)
          case 'page': return fetchDocumentPageBlob(file, 1, options)
          case 'pdf': return downloadDocumentRenditionPdf(file, options)
          case 'playback': return fetchAttachmentPlayback(file.url, 'audio', options)
        }
      }
      expect(await run()).toMatchObject({ ok: false, error: { kind: 'epoch_stale', retryable: false } })
      expect(read).toHaveBeenCalledOnce()
      expect(fetchImpl).toHaveBeenCalledOnce()
      expect(fetchImpl.mock.calls[0]![1]?.signal?.aborted).toBe(true)
      expect(click).not.toHaveBeenCalled()
      expect(create).not.toHaveBeenCalled()
    },
  )

  it.each(['success', 'body failure', 'document error'] as const)(
    'discards text from a previous session on %s', async outcome => {
      const response = new Response(null, { status: outcome === 'document error' ? 422 : 200 })
      if (outcome === 'document error') {
        vi.spyOn(response, 'json').mockImplementation(async () => {
          bumpSessionEpoch()
          return { error: { code: 'encrypted_document' } }
        })
      } else {
        vi.spyOn(response, 'text').mockImplementation(async () => {
          bumpSessionEpoch()
          if (outcome === 'body failure') throw new TypeError('connection closed')
          return 'earlier session'
        })
      }
      const fetchImpl = vi.fn<typeof fetch>(async () => response)
      expect(await fetchDocumentText(file, { fetchImpl })).toMatchObject({
        ok: false, error: { kind: 'epoch_stale', retryable: false },
      })
      const request = fetchImpl.mock.calls[0]![1]!
      expect(request.signal?.aborted).toBe(true)
      expect(new Headers(request.headers).get('Accept')).toBe('text/markdown, text/plain')
    },
  )

  it('discards buffered text on caller cancellation and releases the next read', async () => {
    const controller = new AbortController()
    const response = new Response()
    vi.spyOn(response, 'text').mockImplementation(async () => {
      controller.abort()
      return 'cancelled'
    })
    const fetchImpl = vi.fn<typeof fetch>().mockResolvedValueOnce(response).mockResolvedValueOnce(new Response('current'))
    expect(await fetchDocumentText(file, { signal: controller.signal, fetchImpl })).toMatchObject({
      ok: false, error: { kind: 'aborted', retryable: false },
    })
    expect(await fetchDocumentText(file, { fetchImpl })).toEqual({ ok: true, value: 'current' })
    const finished = fetchImpl.mock.calls[1]![1]!.signal!
    bumpSessionEpoch()
    expect(finished.aborted).toBe(false)
  })

  it('cancels a caller separately from a failed stream and releases the subscription', async () => {
    const controller = new AbortController()
    const fetchImpl = vi.fn<typeof fetch>(async () => {
      const response = new Response(bytes)
      vi.spyOn(response, 'arrayBuffer').mockImplementation(async () => {
        controller.abort()
        throw new Error('stream closed')
      })
      return response
    })
    const signal = controller.signal
    expect(await fetchAttachmentBlob(file.url, { fetchImpl, signal })).toMatchObject({ error: { kind: 'aborted' } })
    expect(await fetchAttachmentBlob(file.url, { fetchImpl, signal })).toMatchObject({ error: { kind: 'aborted' } })
    expect(fetchImpl).toHaveBeenCalledOnce()
    expect(await fetchAttachmentBlob(file.url, { fetchImpl })).toMatchObject({
      ok: false, error: { kind: 'network', retryable: true },
    })
    const finished = fetchImpl.mock.calls[1]![1]!.signal!
    bumpSessionEpoch()
    expect(finished.aborted).toBe(false)
  })

  it('keeps the raster restriction and the document error without starting a player', async () => {
    const nonImage = async () => new Response(bytes, { headers: { 'Content-Type': 'audio/mpeg' } })
    expect(await fetchDocumentPageBlob(file, 1, { fetchImpl: nonImage })).toMatchObject({
      ok: false, error: { kind: 'validation', code: 'non_raster_mime' },
    })
    expect(await fetchAttachmentBlob(file.url, { requireRasterImage: true, fetchImpl: nonImage })).toMatchObject({
      ok: false, error: { kind: 'validation', code: 'non_raster_mime' },
    })
    const blocked = async () => Response.json({ error: { code: 'encrypted_document' } }, { status: 422 })
    expect(await downloadDocumentRenditionPdf(file, { fetchImpl: blocked })).toMatchObject({
      ok: false, error: { status: 422, code: 'encrypted_document' },
    })
  })

  it.each([
    { label: 'repeated code', body: '{"code":"forbidden","code":"csrf_invalid"}', retry: false },
    { label: 'plain text', body: { error: 'CSRF settings are unavailable' }, retry: false },
    { label: 'permission', body: { error: { code: 'forbidden', message: 'CSRF settings require an admin' } }, retry: false },
    { label: 'conflict', body: { code: 'forbidden', error: { code: 'csrf_missing' } }, retry: false },
    { label: 'flat code', body: { error: '값을 확인하세요.', code: 'csrf_missing' }, retry: true },
    { label: 'nested code', body: { error: { code: 'csrf_invalid', message: 'stale token' } }, retry: true },
  ])('retries uploads only after a token refusal with a fresh token ($label)', async ({ body, retry }) => {
    authSession.value = makeSignedInSession({ accountId: 'acct-1', csrfToken: 'old' })
    const writes: Array<string | null> = []
    let refreshes = 0
    const fetchImpl = vi.fn<typeof fetch>(async (input, init) => {
      if (String(input).endsWith('/auth/session')) {
        refreshes++
        return Response.json({ user_id: 'acct-1', expires_at_ms: 1_800_000_000_000, csrf_token: 'fresh' })
      }
      if (String(input).endsWith('/api/v1/auth/whoami')) {
        return Response.json({ principal: { kind: 'human', id: 'acct-1' }, role: 'admin' })
      }
      if (init?.method !== 'POST') return Response.json({ data: { max_bytes: 8, max_video_bytes: 8 } })
      writes.push(new Headers(init.headers).get('x-masc-csrf-token'))
      return typeof body === 'string'
        ? new Response(body, { status: 403, headers: { 'Content-Type': 'application/json' } })
        : Response.json(body, { status: 403 })
    })
    const result = await uploadAttachment(new File([bytes], file.filename, { type: file.mime_type }), { fetchImpl })
    expect(result).toMatchObject({ ok: false, error: { kind: retry ? 'csrf_rejected' : 'forbidden' } })
    expect(writes).toEqual(retry ? ['old', 'fresh'] : ['old'])
    expect(refreshes).toBe(retry ? 1 : 0)
  })

  it('keeps a reused opaque file as a document without guessing from the local MIME', async () => {
    const fetchImpl = vi.fn<typeof fetch>(async (_url, init) => init?.method !== 'POST'
      ? new Response(null, { status: 404 })
      : storedUpload(init, { ...file, origin: 'model_generated', filename: 'stored.bin',
          mime_type: 'application/octet-stream', kind: 'document' }))
    const result = await uploadAttachment(new File(['plain bytes'], 'note.txt', { type: 'text/plain' }), { fetchImpl })
    expect(result).toMatchObject({ ok: true, value: {
      attachment_id: id, mime_type: 'application/octet-stream', kind: 'document', filename: 'stored.bin',
    } })
  })

  it('binds equal-size uploads to their attempts, even when a stored name belongs to the first upload', async () => {
    const ids: string[] = []
    const firstBody: { value?: string } = {}
    const fetchImpl = vi.fn<typeof fetch>(async (_url, init) => {
      if (init?.method !== 'POST') return new Response(null, { status: 404 })
      const response = storedUpload(init, { ...file, filename: 'old.pdf', origin: 'tool_capture', kind: 'document' })
      ids.push(new Headers(init.headers).get('X-Masc-Upload-Id')!)
      if (!firstBody.value) firstBody.value = await response.text()
      return new Response(firstBody.value, { status: 201, headers: { 'Content-Type': 'application/json' } })
    })
    const onProgress = vi.fn()
    const upload = (name: string) => uploadAttachment(new File([bytes], name, { type: file.mime_type }), { fetchImpl, onProgress })
    expect(await upload('first.pdf')).toMatchObject({ ok: true, value: {
      attachment_id: id, filename: 'old.pdf', origin: 'tool_capture', bytes: bytes.length,
    } })
    expect(await upload('second.pdf')).toMatchObject({ ok: false, error: { retryable: false } })
    expect(ids).toHaveLength(2)
    expect(new Set(ids).size).toBe(2)
    expect(onProgress.mock.calls).toEqual([[100]])
  })

  it.each([
    'false success', 'conflicting error', 'bare', 'not created', 'missing receipt', 'duplicate',
    'identity', 'digest', 'external path', 'length', 'missing size', 'type', 'kind', 'temporary',
  ])('never attaches a file or reports completion for %s', async reason => {
    const onProgress = vi.fn()
    let writes = 0
    const fetchImpl = vi.fn<typeof fetch>(async (_url, init) => {
      if (init?.method !== 'POST') return new Response(null, { status: 404 })
      writes++
      const response = storedUpload(init, { ...file, kind: 'document' })
      const original = await response.text()
      const envelope: { data: Record<string, unknown>; ok: boolean; upload_id?: string; error?: string } = JSON.parse(original)
      const data = envelope.data
      switch (reason) {
        case 'false success': envelope.ok = false; break
        case 'conflicting error': envelope.error = 'refused'; break
        case 'bare': return Response.json(data, { status: 201 })
        case 'not created': return Response.json(envelope, { status: 202 })
        case 'missing receipt': delete envelope.upload_id; break
        case 'duplicate': return new Response('{"ok":false,' + original.slice(1), { status: 201, headers: { 'Content-Type': 'application/json' } })
        case 'identity': data.id = 'att_' + 'b'.repeat(64); break
        case 'digest': data.sha256 = 'b'.repeat(64); break
        case 'external path': data.url = 'https://example.org/' + id; break
        case 'length': data.bytes = bytes.length + 1; break
        case 'missing size': delete data.bytes; break
        case 'type': data.mime_type = 'application/unknown'; break
        case 'kind': data.kind = 'image'; break
        case 'temporary': data.retention = 'ephemeral'; break
        default: throw new Error('Unspecified upload case')
      }
      return Response.json(envelope, { status: 201 })
    })
    const result = await uploadAttachment(new File([bytes], file.filename, { type: file.mime_type }), { fetchImpl, onProgress })
    expect(result).toMatchObject({ ok: false, error: { kind: 'decode', retryable: false } })
    expect(onProgress).not.toHaveBeenCalled()
    expect(writes).toBe(1)
  })

  it('does not adopt a previous session’s upload receipt or report that it finished', async () => {
    const response = Response.json({ ok: true, data: {
      ...file, sha256: id.slice(4), kind: 'document', bytes: bytes.length,
    } })
    const readText = response.text.bind(response)
    const read = vi.spyOn(response, 'text').mockImplementation(async () => {
      bumpSessionEpoch()
      return readText()
    })
    const fetchImpl = vi.fn<typeof fetch>(async (_, init) =>
      init?.method === 'POST' ? response : Response.json({ data: { max_bytes: 8, max_video_bytes: 8 } }))
    const onProgress = vi.fn()
    const uploaded = await uploadAttachment(new File([bytes], file.filename, { type: file.mime_type }), { fetchImpl, onProgress })
    expect(read).toHaveBeenCalledOnce()
    expect(uploaded).toMatchObject({ ok: false, error: { kind: 'epoch_stale', retryable: false } })
    expect(fetchImpl.mock.calls.filter(([, init]) => init?.method === 'POST')).toHaveLength(1)
    expect(onProgress).not.toHaveBeenCalledWith(100)
  })
})
