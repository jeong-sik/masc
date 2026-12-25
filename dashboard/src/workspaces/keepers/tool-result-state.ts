/**
 * Shared Paginated `/api/v1/keepers/:name/tool-result` State & Continuation Helper.
 *
 * Used identically by both `KeeperChatTab` inline tool cards and
 * `KeeperToolCallInspector` inside the shell `QuickPeekDrawer`.
 *
 * - Accumulates raw page chunks (`rawContent`) across continuation requests
 *   (`offset=<next_offset>&source_id=<source_id>`) and formats with
 *   `prettyFormatPayload` once `eof === true`, avoiding mangled JSON across
 *   16KB page boundaries.
 * - Bounds burst "끝까지 불러오기" loops (`TOOL_RESULT_MAX_PAGES_PER_BURST`)
 *   and aborts cleanly on unmount, keeper switch, or `sessionEpoch` changes.
 * - Detects `409 Conflict` / `source_id` drift without discarding already-loaded
 *   pages, offering a clean "처음부터 다시 불러오기" recovery path.
 */

import type { ApiError } from '../../core/transport'
import { asRecord } from '../../lib/json-coerce'
import { isWorkspaceMediaSha256 } from '../../lib/keeper-media'
import { parseToolBlobMarker } from '../../lib/tool-blob-marker'
import { prettyFormatPayload } from './chat-blocks'
import type { Result } from '../../lib/result'
import { fetchKeeperToolResultApi, type FetchKeeperToolResultOptions } from './keeper-tool-result-read'
import type { KeeperToolResultResponse, ToolResultUnavailable } from './types'
import { continuedPresentation, type ToolPresentationPage } from './tool-result-presentation'

export const TOOL_RESULT_PAGE_BYTES = 16_384
export const TOOL_RESULT_MAX_PAGES_PER_BURST = 16
export const LONG_OUTPUT_CHAR_THRESHOLD = 600
export const LONG_OUTPUT_LINE_THRESHOLD = 14

export interface ToolResultState {
  readonly status: 'loading' | 'loaded' | 'pending' | 'unavailable' | 'error'
  readonly rawContent?: string
  readonly displayContent?: string
  readonly isError?: boolean
  readonly detail?: string
  readonly sourceChanged?: boolean
  readonly sourceId?: string
  readonly presentation?: ToolPresentationPage | null
  readonly offset?: number
  readonly nextOffset?: number
  readonly recordedBytes?: number
  readonly totalBytes?: number
  readonly eof?: boolean
  readonly encoding?: string
  readonly isBinary?: boolean
  readonly pagesLoaded?: number
  readonly loadingMore?: boolean
  readonly loadMoreError?: string | null
  readonly loadMoreConflict?: boolean
  /** The pages come from the operator route for the artifact a stored
   *  reference names; continuations must use the same route. */
  readonly original?: 'artifact'
  /** The label of the stored reference whose artifact `original` pages come
   *  from. Those pages are the stored bytes, so the stored size is known only
   *  from the marker. */
  readonly storedLabel?: string
  /** The recorded page is a stored reference whose artifact could not be read. */
  readonly storedError?: string
  /** With `storedError`: the stored original is gone for good, so asking
   *  again gives the same answer. Absent when another request may read it. */
  readonly storedFinal?: boolean
}

export function formatByteSize(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '0 B'
  if (bytes < 1024) return `${Math.round(bytes)} B`
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`
  return `${(bytes / (1024 * 1024)).toFixed(2)} MB`
}

/** Recognize the whole model marker or the log's normalized envelope.
 *  This is a display hint only. A digest in a tool response grants no read. */
export function storedResultLabel(value: unknown): string | undefined {
  let bytes: unknown
  if (typeof value === 'string') {
    bytes = parseToolBlobMarker(value)?.bytes
  } else {
    const envelope = asRecord(value)
    const ref = asRecord(envelope?._blob)
    if (!envelope || Object.keys(envelope).length !== 1 || !ref || Object.keys(ref).length !== 4
      || !isWorkspaceMediaSha256(ref.sha256) || typeof ref.preview !== 'string'
      || typeof ref.mime !== 'string' || !ref.mime || /\s/.test(ref.mime)) return undefined
    bytes = ref.bytes
  }
  return typeof bytes === 'number' && Number.isSafeInteger(bytes) && bytes >= 0
    ? '저장 참조 · ' + formatByteSize(bytes) : undefined
}

/** One first-page read. The timeline's reader and the plain fetch both fit. */
export type ToolResultRead = (
  keeper: string, execution: string, bytes: number, signal: AbortSignal, opts?: FetchKeeperToolResultOptions,
) => Promise<Result<KeeperToolResultResponse, ApiError>>

/** A recorded original that is exactly one stored-result reference stands for
 *  the artifact it names. Ask the operator route for it through `read`, so a
 *  timeline's limiter and cache apply. The request names the execution only:
 *  a digest inside a result grants no read. Any other recorded page, and any
 *  failure, leaves the recorded page in place, with the reason when the
 *  artifact could not be read. The artifact's pages carry no marker, so the
 *  resolved state keeps the reference's label. */
export async function readStoredOriginal(params: {
  readonly read: ToolResultRead
  readonly keeperName: string
  readonly executionId: string
  readonly recorded: ToolResultState
  readonly signal: AbortSignal
}): Promise<ToolResultState> {
  const { read, keeperName, executionId, recorded, signal } = params
  const storedLabel = storedResultLabel(recorded.rawContent)
  if (recorded.status !== 'loaded' || recorded.eof !== true || recorded.original !== undefined
    || storedLabel === undefined) return recorded
  const res = await read(keeperName, executionId, TOOL_RESULT_PAGE_BYTES, signal, { original: 'artifact' })
  if (!res.ok) {
    if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') return recorded
    return { ...recorded, storedError: `저장된 원본을 불러오지 못했습니다 (${res.error.message})` }
  }
  const next = applyToolResultPage(undefined, res.value, { original: 'artifact' })
  if (next.status === 'pending') {
    return { ...recorded, storedError: '이 호출이 속한 턴이 끝나면 저장된 원본을 읽을 수 있습니다.' }
  }
  if (next.status === 'unavailable') return { ...recorded, storedError: next.detail, storedFinal: true }
  if (next.status !== 'loaded') {
    return { ...recorded, storedError: `저장된 원본을 읽을 수 없습니다 (${next.detail ?? next.status})` }
  }
  // A page that is still a reference means the server did not resolve it.
  if (storedResultLabel(next.rawContent) !== undefined) {
    return { ...recorded, storedError: '서버가 저장 참조를 풀지 못했습니다.' }
  }
  return { ...next, storedLabel }
}

export function formatToolResultProgress(state: ToolResultState | undefined): string | null {
  if (!state || state.status !== 'loaded') return null
  const total = state.totalBytes ?? state.recordedBytes
  if (total === undefined) return null
  if (state.eof === false) {
    const loaded = Math.min(total, Math.max(0, state.nextOffset ?? 0))
    return `${formatByteSize(loaded)} / ${formatByteSize(total)}`
  }
  return formatByteSize(total)
}

export function isLongToolOutput(text: string | undefined): boolean {
  if (!text) return false
  if (text.length >= LONG_OUTPUT_CHAR_THRESHOLD) return true
  let lines = 1
  for (let i = 0; i < text.length; i += 1) {
    if (text.charCodeAt(i) === 10) {
      lines += 1
      if (lines >= LONG_OUTPUT_LINE_THRESHOLD) return true
    }
  }
  return false
}

// Both reasons are final: asking the server again gives the same answer.
export const unavailableText: Readonly<Record<ToolResultUnavailable, string>> = {
  turn_untraced: '이 호출이 든 턴이 원본 기록 없이 끝나서 원본이 없습니다.',
  original_not_retained: '저장소에 이 원본이 더 이상 없습니다.',
}

export function applyToolResultPage(
  prev: ToolResultState | undefined,
  response: KeeperToolResultResponse,
  opts?: { readonly append?: boolean; readonly original?: 'artifact' },
): ToolResultState {
  const append = opts?.append === true

  if (response.state === 'pending') {
    if (append && prev?.status === 'loaded') {
      return {
        ...prev,
        loadingMore: false,
        loadMoreConflict: false,
        loadMoreError: '도구 실행 중 — 결과 준비 대기 중입니다.',
      }
    }
    return { status: 'pending' }
  }

  if (response.state === 'unavailable') {
    if (append && prev?.status === 'loaded') {
      return {
        ...prev,
        loadingMore: false,
        loadMoreConflict: false,
        loadMoreError: unavailableText[response.reason],
      }
    }
    return { status: 'unavailable', detail: unavailableText[response.reason] }
  }

  const isBinary = response.encoding === 'base64'

  if (append && prev?.status === 'loaded' && !prev.isBinary) {
    if (prev.sourceId && prev.sourceId !== response.sourceId) {
      return {
        ...prev,
        loadingMore: false,
        loadMoreConflict: true,
        loadMoreError: '원본 결과가 변경되었습니다. 처음부터 다시 불러오세요.',
      }
    }
    if (prev.nextOffset !== undefined && response.offset !== prev.nextOffset) {
      return {
        ...prev,
        loadingMore: false,
        loadMoreConflict: true,
        loadMoreError: '페이지 오프셋이 일치하지 않습니다. 처음부터 다시 불러오세요.',
      }
    }
    if (!response.eof && response.nextOffset <= response.offset) {
      return {
        ...prev,
        loadingMore: false,
        loadMoreConflict: false,
        loadMoreError: '추가 페이지 진행이 멈췄습니다.',
      }
    }
    if (isBinary) {
      const priorRaw = prev.rawContent ?? ''
      const priorDisplay = prev.displayContent ?? priorRaw
      const displayContent = priorDisplay
        ? `${priorDisplay}\n\n${response.content}`
        : response.content
      return {
        status: 'loaded',
        rawContent: priorRaw,
        displayContent,
        isError: response.isError,
        sourceId: response.sourceId ?? prev.sourceId,
        offset: response.offset,
        nextOffset: response.nextOffset,
        recordedBytes: response.recordedBytes,
        totalBytes: response.totalBytes,
        eof: response.eof,
        encoding: response.encoding,
        isBinary: true,
        original: prev.original,
        storedLabel: prev.storedLabel,
        pagesLoaded: (prev.pagesLoaded ?? 1) + 1,
        loadingMore: false,
        loadMoreError: null,
        loadMoreConflict: false,
      }
    }
    const rawContent = (prev.rawContent ?? '') + response.content
    const displayContent = response.eof
      ? prettyFormatPayload(rawContent)
      : rawContent
    return {
      status: 'loaded',
      rawContent,
      displayContent,
      isError: response.isError,
      sourceId: response.sourceId ?? prev.sourceId,
      presentation: response.totalBytes === prev.totalBytes && response.recordedBytes === prev.recordedBytes
        ? continuedPresentation(prev.presentation, response.presentationPage)
        : prev.presentation?.view || prev.presentation === null ? null : undefined,
      offset: response.offset,
      nextOffset: response.nextOffset,
      recordedBytes: response.recordedBytes,
      totalBytes: response.totalBytes,
      eof: response.eof,
      encoding: response.encoding,
      isBinary: false,
      original: prev.original,
      storedLabel: prev.storedLabel,
      pagesLoaded: (prev.pagesLoaded ?? 1) + 1,
      loadingMore: false,
      loadMoreError: null,
      loadMoreConflict: false,
    }
  }

  const rawContent = response.content
  const displayContent = isBinary
    ? response.content
    : response.eof
      ? prettyFormatPayload(rawContent)
      : rawContent
  return {
    status: 'loaded',
    rawContent,
    displayContent,
    isError: response.isError,
    sourceId: response.sourceId,
    presentation: !isBinary && !response.isError && response.offset === 0 ? response.presentationPage : undefined,
    offset: response.offset,
    nextOffset: response.nextOffset,
    recordedBytes: response.recordedBytes,
    totalBytes: response.totalBytes,
    eof: response.eof,
    encoding: response.encoding,
    isBinary,
    original: opts?.original,
    pagesLoaded: 1,
    loadingMore: false,
    loadMoreError: null,
    loadMoreConflict: false,
  }
}

export function applyToolResultError(
  prev: ToolResultState | undefined,
  error: ApiError,
  opts?: { readonly append?: boolean },
): ToolResultState {
  const isConflict = error.status === 409 || error.kind === 'conflict_cas' || (opts?.append && error.kind === 'decode')
  if (opts?.append && prev?.status === 'loaded') {
    return {
      ...prev,
      loadingMore: false,
      loadMoreConflict: isConflict,
      loadMoreError: isConflict
        ? '원본 결과가 변경되었습니다. 처음부터 다시 불러오세요.'
        : error.message,
    }
  }
  return {
    status: 'error',
    detail: error.message,
    sourceChanged: isConflict,
  }
}

export async function copyTextToClipboard(text: string): Promise<boolean> {
  if (typeof navigator !== 'undefined' && navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
    try {
      await navigator.clipboard.writeText(text)
      return true
    } catch {
      // Fall through to execCommand fallback on permission/non-HTTPS failures.
    }
  }
  if (typeof document === 'undefined' || !document.body || typeof document.execCommand !== 'function') {
    return false
  }
  const ta = document.createElement('textarea')
  ta.value = text
  ta.setAttribute('readonly', '')
  ta.className = 'kp-sr-copy-buffer'
  document.body.appendChild(ta)
  try {
    ta.select()
    return document.execCommand('copy')
  } catch {
    return false
  } finally {
    ta.remove()
  }
}

export async function fetchToolResultContinuation(params: {
  readonly keeperName: string
  readonly executionId: string
  readonly initialState: ToolResultState
  readonly maxPages: number
  readonly signal: AbortSignal
  readonly isCurrent: () => boolean
  readonly onUpdate: (next: ToolResultState) => void
}): Promise<ToolResultState> {
  const { keeperName, executionId, maxPages, signal, isCurrent, onUpdate } = params
  let state: ToolResultState = params.initialState
  if (state.status !== 'loaded' || state.eof || state.isBinary) return state

  const cappedMaxPages = Math.max(1, Math.min(TOOL_RESULT_MAX_PAGES_PER_BURST, Math.trunc(maxPages)))

  if (!state.sourceId) {
    const conflictState: ToolResultState = {
      ...state,
      loadingMore: false,
      loadMoreConflict: true,
      loadMoreError: '원본 결과 식별자(source_id)가 없어 이어 읽을 수 없습니다. 처음부터 다시 불러오세요.',
    }
    onUpdate(conflictState)
    return conflictState
  }

  state = {
    ...state,
    loadingMore: true,
    loadMoreError: null,
    loadMoreConflict: false,
  }
  onUpdate(state)

  for (let pageIdx = 0; pageIdx < cappedMaxPages; pageIdx += 1) {
    if (signal.aborted || !isCurrent()) return state
    const nextOffset = state.nextOffset ?? 0
    const res = await fetchKeeperToolResultApi(
      keeperName,
      executionId,
      TOOL_RESULT_PAGE_BYTES,
      signal,
      { offset: nextOffset, sourceId: state.sourceId, original: state.original },
    )
    if (signal.aborted || !isCurrent()) return state
    if (!res.ok) {
      if (res.error.kind === 'aborted' || res.error.kind === 'epoch_stale') {
        return state
      }
      state = applyToolResultError(state, res.error, { append: true })
      onUpdate(state)
      return state
    }
    const merged = applyToolResultPage(state, res.value, { append: true })
    const hasMoreToFetch =
      pageIdx + 1 < cappedMaxPages
      && merged.status === 'loaded'
      && !merged.eof
      && !merged.isBinary
      && !merged.loadMoreError
      && !merged.loadMoreConflict
    state = hasMoreToFetch ? { ...merged, loadingMore: true } : merged
    onUpdate(state)
    if (!hasMoreToFetch) return state
  }

  if (state.loadingMore) {
    state = { ...state, loadingMore: false }
    onUpdate(state)
  }
  return state
}
