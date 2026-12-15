import { describe, expect, it } from 'vitest'
import { DEFAULT_MAX_ATTACHMENT_BYTES } from '../../components/attachments/validation'
import { decodeToolPresentation, presentationForExecution, mayHaveToolImages } from './tool-result-presentation'
import { applyToolResultPage } from './tool-result-state'
import type { KeeperToolResultResponse } from './types'

const bodySha256 = 'a'.repeat(64)
const sourceId = 'b'.repeat(64)
const image = { sha256: 'c'.repeat(64), mime_type: 'image/png', bytes: 68 }
const page = { ok: true, sha256: bodySha256, offset: 0, next_offset: 3,
  content: '첫', encoding: 'utf-8', total_bytes: 6, eof: false }
const body = { keeper: 'studio', execution_id: 'capture', state: 'page', page,
  source_id: sourceId, body_sha256: bodySha256, is_error: false, recorded_bytes: 6, mcp_images: [image] }
const decode = (overrides: Record<string, unknown> = {}) =>
  decodeToolPresentation({ ...body, ...overrides }, 'studio', 'capture', 2, 0)

describe('original result gallery', () => {
  it('uses only an exact first page and canonical, bounded raster references', () => {
    expect(decode()?.images).toEqual([{ sha256: image.sha256, mime: image.mime_type, bytes: 68 }])
    for (const bad of [
      { keeper: 'other' }, { execution_id: 'other' }, { is_error: true }, { is_error: undefined },
      { state: 'pending' }, { source_id: 'bad' }, { body_sha256: image.sha256 },
      { page: { ...page, offset: 1 } }, { page: { ...page, next_offset: 1 } },
      { page: { ...page, encoding: 'base64' } }, { page: { ...page, ok: false } },
      { page: { ...page, eof: true } }, { mcp_images: undefined, artifact_refs: [image] },
    ]) expect(decode(bad)).toBeUndefined()
    for (const bad of [
      null, [], [null], [image, image], [{ ...image, sha256: '../private' }],
      [{ ...image, url: 'https://example.org/untrusted.png' }], [{ ...image, mime_type: 'image/svg+xml' }],
      [{ ...image, bytes: 0 }], [{ ...image, bytes: 3.5 }],
      [image, { ...image, sha256: bodySha256, bytes: DEFAULT_MAX_ATTACHMENT_BYTES }],
      Array.from({ length: 9 }, (_, i) => ({ ...image, sha256: String(i).repeat(64) })),
    ]) expect(decode({ mcp_images: bad })).toBeUndefined()
  })

  it('retains the initial gallery only for the same source, execution, body, user and Keeper', () => {
    const initial: KeeperToolResultResponse = {
      state: 'page', executionId: 'capture', offset: 0, nextOffset: 3, totalBytes: 6, eof: false, content: '첫',
      encoding: 'utf-8', isError: false, recordedBytes: 6, sourceId, bodySha256, presentationPage: decode(),
    }
    const state = applyToolResultPage(undefined, initial)
    const nextPage = { ...page, offset: 3, next_offset: 6, content: '장', eof: true }
    const continuation = decodeToolPresentation({ ...body, mcp_images: undefined, page: nextPage }, 'studio', 'capture', 2, 3)!
    const next = { ...initial, content: '장', offset: 3, nextOffset: 6, eof: true, presentationPage: continuation }
    const append = (presentationPage: typeof continuation = continuation) => applyToolResultPage(state, { ...next, presentationPage }, { append: true })
    expect(append().rawContent).toBe('첫장')
    expect(append().presentation).toBe(state.presentation)
    for (const update of [
      { keeper: 'other' }, { executionId: 'new' }, { sourceId: image.sha256 }, { bodySha256: image.sha256 },
      { epoch: 3 }, { images: state.presentation!.images },
    ]) expect(append({ ...continuation, ...update }).presentation).toBeUndefined()
    expect(presentationForExecution(state.presentation, 'studio', 'capture', 2)).toBe(state.presentation)
    expect(presentationForExecution(state.presentation, 'other', 'capture', 2)).toBeUndefined()
    expect(presentationForExecution(state.presentation, 'studio', 'capture', 3)).toBeUndefined()
    expect(presentationForExecution(state.presentation, 'studio', 'later', 2)).toBeUndefined()
    expect(decodeToolPresentation({ ...body, page: nextPage }, 'studio', 'capture', 2, 3)).toBeUndefined()
  })

  it('recognizes the projection of either model capability without extracting a digest', () => {
    expect(mayHaveToolImages('[MCP image: image/png, 68 bytes]')).toBe(true)
    expect(mayHaveToolImages('[masc:blob sha256=… mime=application/vnd.masc.tool-result-manifest+json preview=""]')).toBe(true)
    expect(mayHaveToolImages(JSON.stringify({ mcp_images: [image] }))).toBe(false)
  })
})
