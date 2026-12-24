/**
 * Unified Attachment Store API client (`/api/v1/attachments`).
 *
 * - Upload-first binary transport (`POST /api/v1/attachments`) with same-origin
 *   session-cookie + CSRF retry authentication and strict session-epoch fencing.
 * - Authenticated binary fetch (`GET /api/v1/attachments/<id>?max_px=...&download=1`)
 *   for thumbnails, full-resolution lightbox images, audio playback, document downloads,
 *   and inline Markdown attachment hydration.
 * - Strict boundary decoders for `AttachmentRef` across uploads, chat history rows,
 *   live `masc.KEEPER_ATTACHMENT` events, and Board posts/comments.
 */

import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  getActiveCsrfToken,
  isEpochCurrent,
  isSharedWorkspaceReadOnly,
  refreshSessionCsrf,
  resolveWorkspaceUrl,
  sessionEpoch,
} from '../core/auth'
import type { ApiError } from '../core/transport'
import {
  appendAttachmentQuery,
  attachmentUrlForId,
  extractAttachmentIdFromPath,
  isWorkspaceAttachmentId,
  isWorkspaceAttachmentPath,
  isWorkspaceMediaPath,
  isWorkspaceRasterMime,
} from '../lib/keeper-media'
import { parseUrl } from '../lib/parse-url'
import { err, ok, type Result } from '../lib/result'
import { formatBytes } from '../workspaces/settings/settings-number-format'

export type AttachmentKind = 'image' | 'audio' | 'video' | 'document'

/** Closed 9-format document union mirroring OCaml `Document_format.t`. */
export const DOCUMENT_FORMATS = [
  'pdf',
  'hwp',
  'hwpx',
  'doc',
  'docx',
  'xls',
  'xlsx',
  'ppt',
  'pptx',
] as const

export type DocumentFormat = (typeof DOCUMENT_FORMATS)[number]

export const DOCUMENT_FORMAT_WIRE_MIME: Readonly<Record<DocumentFormat, string>> = {
  pdf: 'application/pdf',
  hwp: 'application/x-hwp',
  hwpx: 'application/hwp+zip',
  doc: 'application/msword',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xls: 'application/vnd.ms-excel',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  ppt: 'application/vnd.ms-powerpoint',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
}

export const DOCUMENT_FORMAT_EXTENSIONS: Readonly<Record<DocumentFormat, string>> = {
  pdf: '.pdf',
  hwp: '.hwp',
  hwpx: '.hwpx',
  doc: '.doc',
  docx: '.docx',
  xls: '.xls',
  xlsx: '.xlsx',
  ppt: '.ppt',
  pptx: '.pptx',
}

export const DOCUMENT_FORMAT_LABELS: Readonly<Record<DocumentFormat, string>> = {
  pdf: 'PDF',
  hwp: 'HWP',
  hwpx: 'HWPX',
  doc: 'DOC',
  docx: 'DOCX',
  xls: 'XLS',
  xlsx: 'XLSX',
  ppt: 'PPT',
  pptx: 'PPTX',
}

const DOCUMENT_MIME_TO_FORMAT: Readonly<Record<string, DocumentFormat>> = {
  'application/pdf': 'pdf',
  'application/x-hwp': 'hwp',
  'application/vnd.haansoft-hwp': 'hwp',
  'application/x-hwp-v5': 'hwp',
  'application/hwp+zip': 'hwpx',
  'application/x-hwpx': 'hwpx',
  'application/vnd.hancom.hwpx': 'hwpx',
  'application/x-hwp+zip': 'hwpx',
  'application/msword': 'doc',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'docx',
  'application/vnd.ms-excel': 'xls',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'xlsx',
  'application/vnd.ms-powerpoint': 'ppt',
  'application/vnd.openxmlformats-officedocument.presentationml.presentation': 'pptx',
}

const DOCUMENT_EXT_TO_FORMAT: Readonly<Record<string, DocumentFormat>> = {
  '.pdf': 'pdf',
  '.hwp': 'hwp',
  '.hwpx': 'hwpx',
  '.doc': 'doc',
  '.docx': 'docx',
  '.xls': 'xls',
  '.xlsx': 'xlsx',
  '.ppt': 'ppt',
  '.pptx': 'pptx',
}

export function parseDocumentFormat(value: unknown): DocumentFormat | null {
  if (typeof value !== 'string') return null
  const lower = value.trim().toLowerCase()
  for (const fmt of DOCUMENT_FORMATS) {
    if (fmt === lower) return fmt
  }
  return null
}

export function documentFormatOfMime(mimeType: string | null | undefined): DocumentFormat | null {
  if (!mimeType) return null
  const normalized = mimeType.toLowerCase().split(';', 1)[0]?.trim() ?? ''
  return DOCUMENT_MIME_TO_FORMAT[normalized] ?? null
}

export function documentFormatOfFilename(filename: string | null | undefined): DocumentFormat | null {
  if (!filename) return null
  const lower = filename.trim().toLowerCase()
  const dot = lower.lastIndexOf('.')
  if (dot < 0) return null
  return DOCUMENT_EXT_TO_FORMAT[lower.slice(dot)] ?? null
}

export type AttachmentOrigin =
  | 'user_upload'
  | 'tool_capture'
  | 'model_generated'
  | 'connector_inbound'
  | string

export interface AttachmentRef {
  readonly id: string
  readonly attachment_id: string
  readonly sha256: string
  readonly url: string
  readonly mime_type: string
  readonly kind: AttachmentKind
  readonly bytes: number
  readonly width?: number | null
  readonly height?: number | null
  readonly filename?: string | null
  readonly origin?: AttachmentOrigin
  readonly created_at_unix?: number
  readonly retention?: string
  readonly caption?: string | null
  readonly tool_call_id?: string | null
}

function isRecord(v: unknown): v is Record<string, unknown> {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

function asNonEmptyStr(v: unknown): string | null {
  if (typeof v !== 'string') return null
  const t = v.trim()
  return t.length > 0 ? t : null
}

function asFiniteNum(v: unknown): number | null {
  return typeof v === 'number' && Number.isFinite(v) ? v : null
}

function asPositiveInt(v: unknown): number | null {
  return typeof v === 'number' && Number.isInteger(v) && v > 0 ? v : null
}

export function inferAttachmentKind(mimeType: string | null | undefined, declaredKind?: unknown): AttachmentKind {
  if (declaredKind === 'image' || declaredKind === 'audio' || declaredKind === 'video' || declaredKind === 'document') {
    return declaredKind
  }
  const normalized = (mimeType ?? '').toLowerCase().split(';', 1)[0]?.trim() ?? ''
  if (normalized.startsWith('image/')) return 'image'
  if (normalized.startsWith('audio/')) return 'audio'
  if (normalized.startsWith('video/')) return 'video'
  return 'document'
}

/**
 * Decodes a server wire `AttachmentRef`, a history `blocks[]` attachment/image
 * item, or a live `masc.KEEPER_ATTACHMENT` payload. Rejects external or protocol-relative
 * URLs to keep attachment fetching strictly same-origin.
 */
export function decodeAttachmentRef(raw: unknown): AttachmentRef | null {
  if (!isRecord(raw)) return null

  const explicitAttId = asNonEmptyStr(raw.attachment_id)
  const explicitId = asNonEmptyStr(raw.id)
  const rawUrl = asNonEmptyStr(raw.url) ?? asNonEmptyStr(raw.src) ?? asNonEmptyStr(raw.media_ref)

  let url: string | null = null
  let id: string | null = null

  if (rawUrl) {
    if (!isWorkspaceMediaPath(rawUrl)) return null
    url = rawUrl
    id = explicitAttId ?? explicitId ?? extractAttachmentIdFromPath(rawUrl) ?? rawUrl
  } else {
    const candidateId = explicitAttId ?? explicitId
    if (!candidateId || !isWorkspaceAttachmentId(candidateId)) return null
    id = candidateId
    url = attachmentUrlForId(candidateId)
  }

  const attachmentId = explicitAttId ?? (isWorkspaceAttachmentId(id) ? id : extractAttachmentIdFromPath(url) ?? id)
  const sha256FromId = attachmentId.startsWith('att_') ? attachmentId.slice(4) : ''
  const sha256 = asNonEmptyStr(raw.sha256) ?? sha256FromId
  const rawMime = asNonEmptyStr(raw.mime_type) ?? asNonEmptyStr(raw.media_type)
  const mimeType = rawMime ?? (raw.t === 'image' ? 'image/png' : 'application/octet-stream')
  const kind = inferAttachmentKind(mimeType, raw.kind ?? (raw.t === 'image' ? 'image' : undefined))
  const bytes = Math.max(0, Math.trunc(asFiniteNum(raw.bytes) ?? asFiniteNum(raw.size) ?? 0))
  const width = asPositiveInt(raw.width)
  const height = asPositiveInt(raw.height)
  const filename = asNonEmptyStr(raw.filename) ?? asNonEmptyStr(raw.name)
  const origin = asNonEmptyStr(raw.origin) ?? undefined
  const createdAtUnix = asFiniteNum(raw.created_at_unix) ?? undefined
  const retention = asNonEmptyStr(raw.retention) ?? undefined
  const caption = asNonEmptyStr(raw.caption) ?? asNonEmptyStr(raw.cap) ?? asNonEmptyStr(raw.alt)
  const toolCallId = asNonEmptyStr(raw.tool_call_id) ?? asNonEmptyStr(raw.toolCallId)

  return {
    id: explicitId ?? attachmentId,
    attachment_id: attachmentId,
    sha256,
    url,
    mime_type: mimeType,
    kind,
    bytes,
    ...(width !== null ? { width } : {}),
    ...(height !== null ? { height } : {}),
    ...(filename !== null ? { filename } : {}),
    ...(origin !== undefined ? { origin } : {}),
    ...(createdAtUnix !== undefined ? { created_at_unix: createdAtUnix } : {}),
    ...(retention !== undefined ? { retention } : {}),
    ...(caption !== null ? { caption } : {}),
    ...(toolCallId !== null ? { tool_call_id: toolCallId } : {}),
  }
}

export function attachmentDedupeKey(att: Pick<AttachmentRef, 'attachment_id' | 'id' | 'url'>): string {
  if (isWorkspaceAttachmentId(att.attachment_id)) return att.attachment_id
  if (isWorkspaceAttachmentId(att.id)) return att.id
  const extracted = extractAttachmentIdFromPath(att.url)
  if (extracted) return extracted
  return att.url || att.attachment_id || att.id
}

function mergeAttachmentMetadata(a: AttachmentRef, b: AttachmentRef): AttachmentRef {
  return {
    id: isWorkspaceAttachmentId(a.id) ? a.id : b.id,
    attachment_id: isWorkspaceAttachmentId(a.attachment_id) ? a.attachment_id : b.attachment_id,
    sha256: a.sha256 || b.sha256,
    url: isWorkspaceAttachmentPath(a.url) ? a.url : b.url,
    mime_type: a.mime_type !== 'application/octet-stream' ? a.mime_type : b.mime_type,
    kind: a.kind === 'document' && b.kind !== 'document' ? b.kind : a.kind,
    bytes: a.bytes > 0 ? a.bytes : b.bytes,
    width: a.width ?? b.width,
    height: a.height ?? b.height,
    filename: a.filename ?? b.filename,
    origin: a.origin ?? b.origin,
    created_at_unix: a.created_at_unix ?? b.created_at_unix,
    retention: a.retention ?? b.retention,
    caption: a.caption ?? b.caption,
    tool_call_id: a.tool_call_id ?? b.tool_call_id,
  }
}

export function dedupeAttachments(list: readonly AttachmentRef[]): readonly AttachmentRef[] {
  if (list.length <= 1) return list
  const order: string[] = []
  const byKey = new Map<string, AttachmentRef>()
  for (const item of list) {
    const key = attachmentDedupeKey(item)
    const prev = byKey.get(key)
    if (!prev) {
      order.push(key)
      byKey.set(key, item)
    } else {
      byKey.set(key, mergeAttachmentMetadata(prev, item))
    }
  }
  return order.map((key) => byKey.get(key)!)
}

/**
 * Lightweight wire metadata object sent in chat/board JSON payloads after uploading
 * bytes via `POST /api/v1/attachments` (strictly zero inline base64 data).
 */
export function toAttachmentWirePayload(ref: AttachmentRef): Record<string, unknown> {
  const id = ref.attachment_id || ref.id
  return {
    attachment_id: id,
    id,
    url: ref.url,
    mime_type: ref.mime_type,
    kind: ref.kind,
    bytes: ref.bytes,
    ...(ref.width != null ? { width: ref.width } : {}),
    ...(ref.height != null ? { height: ref.height } : {}),
    ...(ref.filename != null ? { filename: ref.filename } : {}),
  }
}

function encodeFilenameHeader(filename: string): string {
  // Fetch header values must be ISO-8859-1 ByteStrings without CR/LF.
  const cleaned = filename.replace(/[\r\n]/g, ' ').trim()
  if (/^[\x20-\x7e]+$/.test(cleaned)) return cleaned
  return encodeURIComponent(cleaned)
}

export function buildAttachmentAuthHeaders(
  method: 'GET' | 'POST',
  extra?: Record<string, string>,
): Record<string, string> {
  const headers: Record<string, string> = { ...extra }
  if (method === 'POST') {
    const csrf = getActiveCsrfToken()
    if (csrf) headers['x-masc-csrf-token'] = csrf
  }
  return headers
}

function classifyUploadFailure(status: number, body: unknown): ApiError {
  let code: string | null = null
  let message = `HTTP ${status}`
  if (isRecord(body)) {
    if (isRecord(body.error)) {
      if (typeof body.error.code === 'string') code = body.error.code
      if (typeof body.error.message === 'string') message = body.error.message
    } else if (typeof body.error === 'string') {
      message = body.error
      if (typeof body.code === 'string') code = body.code
    } else if (typeof body.message === 'string') {
      message = body.message
    }
  } else if (typeof body === 'string' && body.trim()) {
    message = body.trim()
  }
  if (code === 'payload_too_large' && isRecord(body) && typeof body.maximum_bytes === 'number') {
    message = tooLargeMessage(body.maximum_bytes)
  }
  if (code === 'encrypted_document') {
    message = '암호가 걸린 문서는 처리할 수 없습니다. 암호를 푼 뒤 다시 올려 주세요.'
  }
  if (status === 401) return { kind: 'unauthorized', status, code, message, retryable: false }
  if (status === 403) {
    const isCsrf = code === 'csrf_invalid' || code === 'csrf_missing' || /\bcsrf\b/i.test(message)
    return { kind: isCsrf ? 'csrf_rejected' : 'forbidden', status, code, message, retryable: false }
  }
  if (status === 404) return { kind: 'not_found', status, code, message, retryable: false }
  if (status >= 400 && status < 500) return { kind: 'validation', status, code, message, retryable: false }
  return { kind: 'server', status, code, message, retryable: status >= 500 }
}

interface AttachmentLimits {
  readonly maxBytes: number
  readonly maxVideoBytes: number
}

/**
 * The largest file the server takes now (`[attachments]` in runtime.toml), or
 * `null` when it did not say; the upload then goes out and the server decides.
 */
async function fetchAttachmentLimits(
  fetchImpl: typeof fetch,
  signal: AbortSignal,
): Promise<AttachmentLimits | null> {
  try {
    const response = await fetchImpl(resolveWorkspaceUrl('/api/v1/attachments/limits'), {
      method: 'GET',
      credentials: 'same-origin',
      headers: buildAttachmentAuthHeaders('GET', { Accept: 'application/json' }),
      signal,
    })
    if (!response.ok) return null
    const body: unknown = await response.json()
    const data = isRecord(body) ? body.data : null
    if (!isRecord(data) || typeof data.max_bytes !== 'number' || typeof data.max_video_bytes !== 'number') return null
    return { maxBytes: data.max_bytes, maxVideoBytes: data.max_video_bytes }
  } catch {
    return null
  }
}

/** The limit for an upload with this `Content-Type`. A file of no named type can turn out to be a video. */
function uploadLimitOf(limits: AttachmentLimits, contentType: string, isDocument: boolean): number {
  if (isDocument) return limits.maxBytes
  if (contentType === 'application/octet-stream') return Math.max(limits.maxBytes, limits.maxVideoBytes)
  return contentType.startsWith('video/') ? limits.maxVideoBytes : limits.maxBytes
}

function tooLargeMessage(limit: number): string {
  return `파일이 너무 큽니다. ${formatBytes(limit)}까지 올릴 수 있습니다.`
}

export interface UploadAttachmentOptions {
  readonly filename?: string
  readonly mimeType?: string
  readonly retention?: 'durable' | 'ephemeral'
  readonly signal?: AbortSignal
  readonly onProgress?: (percent: number) => void
  readonly fetchImpl?: typeof fetch
}

/**
 * Uploads a single File/Blob to `POST /api/v1/attachments` as raw binary with
 * verified `Content-Type` and optional `X-Filename` header. A file over the
 * server's limit is refused before its bytes are sent.
 */
export async function uploadAttachment(
  file: File | Blob,
  opts: UploadAttachmentOptions = {},
): Promise<Result<AttachmentRef, ApiError>> {
  if (isSharedWorkspaceReadOnly(authSession.peek())) {
    return err({
      kind: 'forbidden',
      status: null,
      code: 'shared_workspace_read_only',
      message: '공유 콘텐츠의 첨부는 읽기 전용입니다.',
      retryable: false,
    })
  }
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (opts.signal?.aborted) {
    return err({ kind: 'aborted', status: null, code: null, message: '업로드가 취소되었습니다.', retryable: false })
  }

  const controller = new AbortController()
  const onCallerAbort = () => controller.abort(opts.signal?.reason)
  opts.signal?.addEventListener('abort', onCallerAbort, { once: true })
  const unsubEpoch = sessionEpoch.subscribe((ep) => {
    if (ep !== startEpoch && !controller.signal.aborted) {
      controller.abort('epoch_stale')
    }
  })

  const rawMime = (opts.mimeType ?? file.type ?? '').trim()
  const filename = opts.filename ?? (file instanceof File ? file.name : undefined)
  // RFC workspace-documents-arrive-as-pages-and-text §3.1: upload all 9 document
  // formats as `application/octet-stream` so server structural detection decides
  // format without browser-supplied MIME mismatches.
  const isDocumentUpload =
    documentFormatOfMime(rawMime) !== null || documentFormatOfFilename(filename) !== null
  const resolvedMime = isDocumentUpload
    ? 'application/octet-stream'
    : rawMime || 'application/octet-stream'

  const executeOnce = async (): Promise<Result<AttachmentRef, ApiError>> => {
    if (!isEpochCurrent(startEpoch)) {
      return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
    }
    const extra: Record<string, string> = {
      Accept: 'application/json',
      'Content-Type': resolvedMime,
    }
    if (filename && filename.trim()) {
      extra['X-Filename'] = encodeFilenameHeader(filename)
    }
    if (opts.retention) {
      extra['X-Retention'] = opts.retention
    }

    opts.onProgress?.(15)
    let response: Response
    try {
      response = await fetchImpl(resolveWorkspaceUrl('/api/v1/attachments'), {
        method: 'POST',
        credentials: 'same-origin',
        headers: buildAttachmentAuthHeaders('POST', extra),
        body: file,
        signal: controller.signal,
      })
    } catch (cause) {
      if (!isEpochCurrent(startEpoch)) {
        return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false, cause })
      }
      if (controller.signal.aborted) {
        return err({ kind: 'aborted', status: null, code: null, message: '업로드가 취소되었습니다.', retryable: false, cause })
      }
      return err({
        kind: 'network',
        status: null,
        code: 'network_error',
        message: cause instanceof Error ? cause.message : '네트워크 오류로 업로드에 실패했습니다.',
        retryable: true,
        cause,
      })
    }

    if (!isEpochCurrent(startEpoch)) {
      return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
    }

    let parsedBody: unknown = null
    const ct = response.headers.get('content-type') ?? ''
    try {
      parsedBody = ct.includes('application/json') || ct === ''
        ? await response.json()
        : await response.text()
    } catch {
      parsedBody = null
    }

    if (!response.ok) {
      return err(classifyUploadFailure(response.status, parsedBody))
    }

    const payload = isRecord(parsedBody) && parsedBody.ok === true && isRecord(parsedBody.data)
      ? parsedBody.data
      : isRecord(parsedBody) && isRecord(parsedBody.data)
        ? parsedBody.data
        : parsedBody

    const decoded = decodeAttachmentRef(payload)
    if (!decoded) {
      return err({
        kind: 'decode',
        status: response.status,
        code: 'invalid_attachment_ref',
        message: '서버가 올바른 첨부 참조(AttachmentRef)를 반환하지 않았습니다.',
        retryable: false,
      })
    }
    opts.onProgress?.(100)
    return ok(decoded)
  }

  try {
    const limits = await fetchAttachmentLimits(fetchImpl, controller.signal)
    if (limits !== null) {
      const limit = uploadLimitOf(limits, resolvedMime.toLowerCase(), isDocumentUpload)
      if (file.size > limit) {
        return err({ kind: 'validation', status: null, code: 'payload_too_large', message: tooLargeMessage(limit), retryable: false })
      }
    }
    const prevCsrf = getActiveCsrfToken()
    const first = await executeOnce()
    if (
      !first.ok
      && first.error.kind === 'csrf_rejected'
      && canAccessMemberWorkspace(authSession.peek())
      && 'accountId' in authSession.peek()
      && isEpochCurrent(startEpoch)
    ) {
      const refreshed = await refreshSessionCsrf(fetchImpl)
      if (refreshed && refreshed !== prevCsrf && isEpochCurrent(startEpoch)) {
        return await executeOnce()
      }
    }
    return first
  } finally {
    unsubEpoch()
    opts.signal?.removeEventListener('abort', onCallerAbort)
  }
}

export interface FetchAttachmentBlobOptions {
  readonly maxPx?: number | null
  readonly format?: string | null
  readonly download?: boolean
  readonly signal?: AbortSignal
  readonly requireRasterImage?: boolean
  readonly fetchImpl?: typeof fetch
}

/** The whole body, or `null` when it is empty. */
async function readBlob(response: Response, contentType: string): Promise<Blob | null> {
  const body = await response.arrayBuffer()
  return body.byteLength > 0 ? new Blob([body], { type: contentType }) : null
}

/**
 * Fetches attachment bytes from a verified same-origin `/api/v1/attachments/<id>`
 * or legacy `/api/v1/media/<64hex>` path with Bearer/cookie auth.
 */
export async function fetchAttachmentBlob(
  path: string,
  opts: FetchAttachmentBlobOptions = {},
): Promise<Result<{ readonly blob: Blob; readonly contentType: string; readonly disposition: string | null }, ApiError>> {
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  if (!isWorkspaceMediaPath(path)) {
    return err({ kind: 'validation', status: null, code: 'invalid_path', message: '허용되지 않은 첨부 경로입니다.', retryable: false })
  }

  const queryParams: Record<string, string | number | undefined> = {}
  if (isWorkspaceAttachmentPath(path)) {
    if (typeof opts.maxPx === 'number' && opts.maxPx > 0) queryParams.max_px = Math.trunc(opts.maxPx)
    if (opts.format) queryParams.format = opts.format
    if (opts.download) queryParams.download = 1
  } else if (opts.download) {
    queryParams.download = 1
  }
  const requestPath = appendAttachmentQuery(path, queryParams)
  const destination = parseUrl(resolveWorkspaceUrl(requestPath), window.location.origin)
  if (!destination || destination.origin !== window.location.origin) {
    return err({ kind: 'validation', status: null, code: 'cross_origin', message: '외부 출처 첨부는 불러올 수 없습니다.', retryable: false })
  }

  let response: Response
  try {
    response = await fetchImpl(destination.href, {
      method: 'GET',
      credentials: 'same-origin',
      mode: 'same-origin',
      redirect: 'error',
      headers: buildAttachmentAuthHeaders('GET'),
      signal: opts.signal,
    })
  } catch (cause) {
    if (opts.signal?.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: '요청이 취소되었습니다.', retryable: false, cause })
    }
    return err({
      kind: 'network',
      status: null,
      code: 'network_error',
      message: cause instanceof Error ? cause.message : '첨부 조회에 실패했습니다.',
      retryable: true,
      cause,
    })
  }

  if (!isEpochCurrent(startEpoch)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }

  if (!response.ok) {
    await response.body?.cancel().catch(() => {})
    return err(classifyUploadFailure(response.status, null))
  }

  const contentType = response.headers.get('content-type')?.split(';', 1)[0]?.trim() || 'application/octet-stream'
  if (opts.requireRasterImage && !isWorkspaceRasterMime(contentType)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'validation', status: response.status, code: 'non_raster_mime', message: `지원하지 않는 이미지 형식: ${contentType}`, retryable: false })
  }

  const blob = await readBlob(response, contentType)
  if (!blob) {
    return err({ kind: 'decode', status: response.status, code: 'empty_body', message: '첨부 데이터를 읽을 수 없습니다.', retryable: false })
  }
  return ok({ blob, contentType, disposition: response.headers.get('content-disposition') })
}

function defaultFilenameForMime(id: string, mimeType: string): string {
  const shortId = id.slice(0, 16)
  const docFmt = documentFormatOfMime(mimeType)
  if (docFmt !== null) {
    return `${shortId}${DOCUMENT_FORMAT_EXTENSIONS[docFmt]}`
  }
  const extMap: Record<string, string> = {
    'image/png': 'png',
    'image/jpeg': 'jpg',
    'image/webp': 'webp',
    'image/gif': 'gif',
    'audio/mpeg': 'mp3',
    'audio/wav': 'wav',
    'audio/ogg': 'ogg',
    'audio/midi': 'mid',
    'audio/mp4': 'm4a',
    'audio/webm': 'webm',
    'video/mp4': 'mp4',
    'video/webm': 'webm',
    'video/quicktime': 'mov',
  }
  const ext = extMap[mimeType.toLowerCase()] ?? 'bin'
  return `${shortId}.${ext}`
}

// The workspace byte route emits a quoted filename and, for non-ASCII names,
// a UTF-8 filename*. Shared readers can fetch the bytes without reading /meta.
function dispositionFilename(disposition: string | null): string | null {
  if (!disposition) return null
  const encoded = /;\s*filename\*=UTF-8''([^;\s]+)/i.exec(disposition)?.[1]
  const quoted = /;\s*filename="([^"]+)"/i.exec(disposition)?.[1]
  const safeName = (value?: string) =>
    value && value !== '.' && value !== '..' && !/[\/\\\x00-\x1f\x7f]/.test(value) ? value : null
  if (encoded) {
    try {
      const name = safeName(decodeURIComponent(encoded))
      if (name) return name
    } catch {
      // The quoted fallback still identifies the downloadable file.
    }
  }
  return safeName(quoted)
}

/**
 * Triggers an authenticated browser file download using `?download=1` so Bearer
 * token sessions download cleanly without hitting HTTP 401 on raw `<a href>`.
 */
export async function downloadAttachment(
  att: Pick<AttachmentRef, 'url' | 'id' | 'mime_type' | 'filename'>,
  opts: { readonly fetchImpl?: typeof fetch; readonly signal?: AbortSignal } = {},
): Promise<Result<void, ApiError>> {
  const res = await fetchAttachmentBlob(att.url, {
    download: true,
    signal: opts.signal,
    fetchImpl: opts.fetchImpl,
  })
  if (!res.ok) return res
  triggerBlobDownload(
    res.value.blob,
    att.filename?.trim() || dispositionFilename(res.value.disposition)
      || defaultFilenameForMime(att.id, res.value.contentType || att.mime_type),
  )
  return ok(undefined)
}

function triggerBlobDownload(blob: Blob, filename: string): void {
  const objectUrl = URL.createObjectURL(blob)
  try {
    const link = document.createElement('a')
    link.href = objectUrl
    link.download = filename
    link.rel = 'noopener noreferrer'
    document.body.appendChild(link)
    link.click()
    link.remove()
  } finally {
    setTimeout(() => URL.revokeObjectURL(objectUrl), 1000)
  }
}

/* -------------------------------------------------------------------------- */
/* Document Rendition API (RFC workspace-documents-arrive-as-pages-and-text)  */
/* -------------------------------------------------------------------------- */

export interface DocumentRendererInfo {
  readonly runtime: 'docker' | 'apple_container'
  readonly image_digest: string
  readonly revision: string
}

export interface DocumentPageBox {
  readonly index: number
  readonly width_pt: number
  readonly height_pt: number
}

export interface DocumentPageImage {
  readonly index: number
  readonly png_sha256: string
  readonly width_px: number
  readonly height_px: number
}

export type DocumentTextSource =
  | { readonly kind: 'extracted'; readonly sha256: string }
  | { readonly kind: 'builtin_pdf_reader' }

export type DocumentPages =
  | { readonly kind: 'from_pdf'; readonly boxes: readonly DocumentPageBox[]; readonly first: DocumentPageImage }
  | { readonly kind: 'prerendered'; readonly images: readonly DocumentPageImage[] }

export type DocumentPdfStatus =
  | { readonly kind: 'ready'; readonly sha256: string }
  | { readonly kind: 'on_request' }

export interface DocumentRendition {
  readonly source_sha256: string
  readonly renderer: DocumentRendererInfo
  readonly format: DocumentFormat
  readonly page_count: number
  readonly pages: DocumentPages
  readonly pdf: DocumentPdfStatus
  readonly text: DocumentTextSource
}

export type DocumentRefusal =
  | { readonly kind: 'corrupt'; readonly evidence: string }
  | { readonly kind: 'empty_document' }
  | { readonly kind: 'output_too_large'; readonly bytes: number }

export type DocumentUnavailable =
  | { readonly kind: 'engine_unreachable'; readonly fault: 'unreachable' | 'identity_unreadable'; readonly detail: string }
  | { readonly kind: 'image_missing'; readonly setup_command: string }
  | { readonly kind: 'spawn_failed'; readonly detail: string }
  | { readonly kind: 'timed_out' }
  | { readonly kind: 'output_invalid'; readonly detail: string }
  | { readonly kind: 'cancelled' }

export type DocumentRenditionOutcome =
  | { readonly status: 'rendered'; readonly rendition: DocumentRendition }
  | { readonly status: 'refused'; readonly refusal: DocumentRefusal }
  | { readonly status: 'unavailable'; readonly unavailable: DocumentUnavailable }

export const DOCUMENT_RENDERER_SETUP_COMMAND = 'masc document-renderer-setup'
export const DOCUMENT_RENDERER_MISSING_MESSAGE = '문서 변환기가 설치되지 않았습니다'

function decodePageBox(raw: unknown): DocumentPageBox | null {
  if (!isRecord(raw)) return null
  const index = asPositiveInt(raw.index)
  const widthPt = asFiniteNum(raw.width_pt)
  const heightPt = asFiniteNum(raw.height_pt)
  if (index === null || widthPt === null || heightPt === null || widthPt <= 0 || heightPt <= 0) {
    return null
  }
  return { index, width_pt: widthPt, height_pt: heightPt }
}

function decodePageImage(raw: unknown): DocumentPageImage | null {
  if (!isRecord(raw)) return null
  const index = asPositiveInt(raw.index)
  const pngSha256 = asNonEmptyStr(raw.png_sha256)
  const widthPx = asPositiveInt(raw.width_px)
  const heightPx = asPositiveInt(raw.height_px)
  if (index === null || pngSha256 === null || widthPx === null || heightPx === null) {
    return null
  }
  return { index, png_sha256: pngSha256, width_px: widthPx, height_px: heightPx }
}

function decodeRendererInfo(raw: unknown): DocumentRendererInfo | null {
  if (!isRecord(raw)) return null
  const runtime = raw.runtime === 'docker' || raw.runtime === 'apple_container' ? raw.runtime : null
  const imageDigest = asNonEmptyStr(raw.image_digest)
  const revision = asNonEmptyStr(raw.revision)
  if (!runtime || !imageDigest || !revision) return null
  return { runtime, image_digest: imageDigest, revision }
}

function decodeDocumentPages(raw: unknown): DocumentPages | null {
  if (!isRecord(raw)) return null
  if (raw.kind === 'from_pdf') {
    if (!Array.isArray(raw.boxes) || raw.boxes.length === 0) return null
    const boxes: DocumentPageBox[] = []
    for (const item of raw.boxes) {
      const decoded = decodePageBox(item)
      if (!decoded) return null
      boxes.push(decoded)
    }
    const first = decodePageImage(raw.first)
    if (!first) return null
    return { kind: 'from_pdf', boxes, first }
  }
  if (raw.kind === 'prerendered') {
    if (!Array.isArray(raw.images) || raw.images.length === 0) return null
    const images: DocumentPageImage[] = []
    for (const item of raw.images) {
      const decoded = decodePageImage(item)
      if (!decoded) return null
      images.push(decoded)
    }
    return { kind: 'prerendered', images }
  }
  return null
}

function decodeDocumentPdfStatus(raw: unknown): DocumentPdfStatus | null {
  if (!isRecord(raw)) return null
  if (raw.kind === 'ready') {
    const sha256 = asNonEmptyStr(raw.sha256)
    return sha256 ? { kind: 'ready', sha256 } : null
  }
  if (raw.kind === 'on_request') return { kind: 'on_request' }
  return null
}

function decodeDocumentTextSource(raw: unknown): DocumentTextSource | null {
  if (!isRecord(raw)) return null
  if (raw.kind === 'extracted') {
    const sha256 = asNonEmptyStr(raw.sha256)
    return sha256 ? { kind: 'extracted', sha256 } : null
  }
  if (raw.kind === 'builtin_pdf_reader') return { kind: 'builtin_pdf_reader' }
  return null
}

function decodeDocumentRendition(raw: unknown): DocumentRendition | null {
  if (!isRecord(raw)) return null
  const sourceSha256 = asNonEmptyStr(raw.source_sha256)
  const renderer = decodeRendererInfo(raw.renderer)
  const format = parseDocumentFormat(raw.format)
  const pageCount = asPositiveInt(raw.page_count)
  const pages = decodeDocumentPages(raw.pages)
  const pdf = decodeDocumentPdfStatus(raw.pdf)
  const text = decodeDocumentTextSource(raw.text)
  if (!sourceSha256 || !renderer || !format || pageCount === null || !pages || !pdf || !text) {
    return null
  }
  const actualPages = pages.kind === 'from_pdf' ? pages.boxes.length : pages.images.length
  if (pageCount !== actualPages) {
    return null
  }
  return {
    source_sha256: sourceSha256,
    renderer,
    format,
    page_count: pageCount,
    pages,
    pdf,
    text,
  }
}

function decodeDocumentRefusal(raw: unknown): DocumentRefusal | null {
  if (!isRecord(raw)) return null
  switch (raw.kind) {
    case 'corrupt':
      return typeof raw.evidence === 'string' ? { kind: 'corrupt', evidence: raw.evidence } : null
    case 'empty_document':
      return { kind: 'empty_document' }
    case 'output_too_large': {
      const bytes = asFiniteNum(raw.bytes)
      return bytes !== null && bytes >= 0 ? { kind: 'output_too_large', bytes: Math.trunc(bytes) } : null
    }
    default:
      return null
  }
}

function decodeDocumentUnavailable(raw: unknown): DocumentUnavailable | null {
  if (!isRecord(raw)) return null
  switch (raw.kind) {
    case 'engine_unreachable': {
      const fault = raw.fault === 'unreachable' || raw.fault === 'identity_unreadable' ? raw.fault : null
      return fault && typeof raw.detail === 'string'
        ? { kind: 'engine_unreachable', fault, detail: raw.detail }
        : null
    }
    case 'image_missing': {
      const setupCommand = asNonEmptyStr(raw.setup_command)
      return setupCommand ? { kind: 'image_missing', setup_command: setupCommand } : null
    }
    case 'spawn_failed':
      return typeof raw.detail === 'string' ? { kind: 'spawn_failed', detail: raw.detail } : null
    case 'timed_out':
      return { kind: 'timed_out' }
    case 'output_invalid':
      return typeof raw.detail === 'string' ? { kind: 'output_invalid', detail: raw.detail } : null
    case 'cancelled':
      return { kind: 'cancelled' }
    default:
      return null
  }
}

/**
 * Strict boundary decoder for `GET /api/v1/attachments/<id>/rendition` responses.
 * Accepts either the envelope `{ ok: true, data: outcome }` or the bare `outcome`.
 */
export function decodeDocumentRenditionOutcome(raw: unknown): DocumentRenditionOutcome | null {
  if (!isRecord(raw)) return null
  const inner = raw.ok === true && isRecord(raw.data) ? raw.data : raw
  if (inner.status === 'rendered') {
    const rendition = decodeDocumentRendition(inner.rendition)
    return rendition ? { status: 'rendered', rendition } : null
  }
  if (inner.status === 'refused') {
    const refusal = decodeDocumentRefusal(inner.refusal)
    return refusal ? { status: 'refused', refusal } : null
  }
  if (inner.status === 'unavailable') {
    const unavailable = decodeDocumentUnavailable(inner.unavailable)
    return unavailable ? { status: 'unavailable', unavailable } : null
  }
  return null
}

function resolveCanonicalAttachmentId(
  attOrId: string | Pick<AttachmentRef, 'attachment_id' | 'id' | 'url'>,
): string | null {
  if (typeof attOrId === 'string') {
    if (isWorkspaceAttachmentId(attOrId)) return attOrId
    return extractAttachmentIdFromPath(attOrId)
  }
  if (isWorkspaceAttachmentId(attOrId.attachment_id)) return attOrId.attachment_id
  if (isWorkspaceAttachmentId(attOrId.id)) return attOrId.id
  return extractAttachmentIdFromPath(attOrId.url)
}

export function documentRenditionPath(attachmentId: string): string | null {
  const id = resolveCanonicalAttachmentId(attachmentId)
  return id ? `${attachmentUrlForId(id)}/rendition` : null
}

export function documentPagePath(attachmentId: string, page: number, maxPx?: number | null): string | null {
  const id = resolveCanonicalAttachmentId(attachmentId)
  if (!id || !Number.isInteger(page) || page < 1) return null
  const base = `${attachmentUrlForId(id)}/pages/${page}`
  if (typeof maxPx === 'number' && Number.isFinite(maxPx) && maxPx > 0) {
    return appendAttachmentQuery(base, { max_px: Math.trunc(maxPx) })
  }
  return base
}

export function documentRenditionPdfPath(attachmentId: string, download = false): string | null {
  const id = resolveCanonicalAttachmentId(attachmentId)
  if (!id) return null
  const base = `${attachmentUrlForId(id)}/rendition.pdf`
  return download ? appendAttachmentQuery(base, { download: 1 }) : base
}

export function documentTextPath(attachmentId: string): string | null {
  const id = resolveCanonicalAttachmentId(attachmentId)
  return id ? `${attachmentUrlForId(id)}/text` : null
}

export interface DocumentFetchOptions {
  readonly signal?: AbortSignal
  readonly fetchImpl?: typeof fetch
}

export async function fetchDocumentRendition(
  attOrId: string | Pick<AttachmentRef, 'attachment_id' | 'id' | 'url'>,
  opts: DocumentFetchOptions = {},
): Promise<Result<DocumentRenditionOutcome, ApiError>> {
  const id = resolveCanonicalAttachmentId(attOrId)
  const path = id ? documentRenditionPath(id) : null
  if (!path) {
    return err({ kind: 'validation', status: null, code: 'invalid_id', message: '올바르지 않은 첨부 ID입니다.', retryable: false })
  }
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  const destination = parseUrl(resolveWorkspaceUrl(path), window.location.origin)
  if (!destination || destination.origin !== window.location.origin) {
    return err({ kind: 'validation', status: null, code: 'cross_origin', message: '외부 출처 문서는 불러올 수 없습니다.', retryable: false })
  }

  let response: Response
  try {
    response = await fetchImpl(destination.href, {
      method: 'GET',
      credentials: 'same-origin',
      mode: 'same-origin',
      redirect: 'error',
      headers: buildAttachmentAuthHeaders('GET', { Accept: 'application/json' }),
      signal: opts.signal,
    })
  } catch (cause) {
    if (opts.signal?.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: '요청이 취소되었습니다.', retryable: false, cause })
    }
    return err({
      kind: 'network',
      status: null,
      code: 'network_error',
      message: cause instanceof Error ? cause.message : '문서 변환 정보를 불러오지 못했습니다.',
      retryable: true,
      cause,
    })
  }

  if (!isEpochCurrent(startEpoch)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }

  let parsed: unknown = null
  try {
    parsed = await response.json()
  } catch {
    parsed = null
  }

  if (!isEpochCurrent(startEpoch)) {
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }

  if (!response.ok) {
    return err(classifyUploadFailure(response.status, parsed))
  }

  const decoded = decodeDocumentRenditionOutcome(parsed)
  if (!decoded) {
    return err({
      kind: 'decode',
      status: response.status,
      code: 'invalid_rendition_outcome',
      message: '서버가 올바른 문서 변환 응답을 반환하지 않았습니다.',
      retryable: false,
    })
  }
  return ok(decoded)
}

export async function fetchDocumentPageBlob(
  attOrId: string | Pick<AttachmentRef, 'attachment_id' | 'id' | 'url'>,
  page: number,
  opts: DocumentFetchOptions & { readonly maxPx?: number | null } = {},
): Promise<Result<{ readonly blob: Blob; readonly contentType: string }, ApiError>> {
  const id = resolveCanonicalAttachmentId(attOrId)
  const path = id ? documentPagePath(id, page, opts.maxPx) : null
  if (!path) {
    return err({ kind: 'validation', status: null, code: 'invalid_page', message: '올바르지 않은 페이지 요청입니다.', retryable: false })
  }
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  const destination = parseUrl(resolveWorkspaceUrl(path), window.location.origin)
  if (!destination || destination.origin !== window.location.origin) {
    return err({ kind: 'validation', status: null, code: 'cross_origin', message: '외부 출처 페이지는 불러올 수 없습니다.', retryable: false })
  }

  let response: Response
  try {
    response = await fetchImpl(destination.href, {
      method: 'GET',
      credentials: 'same-origin',
      mode: 'same-origin',
      redirect: 'error',
      headers: buildAttachmentAuthHeaders('GET'),
      signal: opts.signal,
    })
  } catch (cause) {
    if (opts.signal?.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: '요청이 취소되었습니다.', retryable: false, cause })
    }
    return err({
      kind: 'network',
      status: null,
      code: 'network_error',
      message: cause instanceof Error ? cause.message : '문서 페이지를 불러오지 못했습니다.',
      retryable: true,
      cause,
    })
  }

  if (!isEpochCurrent(startEpoch)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }

  if (!response.ok) {
    let body: unknown = null
    try {
      body = await response.json()
    } catch {
      body = null
    }
    return err(classifyUploadFailure(response.status, body))
  }

  const contentType = response.headers.get('content-type')?.split(';', 1)[0]?.trim() || 'application/octet-stream'
  if (!isWorkspaceRasterMime(contentType)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'validation', status: response.status, code: 'non_raster_mime', message: `지원하지 않는 페이지 이미지 형식: ${contentType}`, retryable: false })
  }

  const blob = await readBlob(response, contentType)
  if (!isEpochCurrent(startEpoch)) {
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }
  if (!blob) {
    return err({ kind: 'decode', status: response.status, code: 'empty_body', message: '페이지 이미지를 읽을 수 없습니다.', retryable: false })
  }
  return ok({ blob, contentType })
}

export async function downloadDocumentRenditionPdf(
  att: Pick<AttachmentRef, 'attachment_id' | 'id' | 'url' | 'filename' | 'mime_type'>,
  opts: DocumentFetchOptions = {},
): Promise<Result<void, ApiError>> {
  const id = resolveCanonicalAttachmentId(att)
  const path = id ? documentRenditionPdfPath(id, true) : null
  if (!path) {
    return err({ kind: 'validation', status: null, code: 'invalid_id', message: '올바르지 않은 첨부 ID입니다.', retryable: false })
  }
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  const destination = parseUrl(resolveWorkspaceUrl(path), window.location.origin)
  if (!destination || destination.origin !== window.location.origin) {
    return err({ kind: 'validation', status: null, code: 'cross_origin', message: '외부 출처 문서는 내려받을 수 없습니다.', retryable: false })
  }

  let response: Response
  try {
    response = await fetchImpl(destination.href, {
      method: 'GET',
      credentials: 'same-origin',
      mode: 'same-origin',
      redirect: 'error',
      headers: buildAttachmentAuthHeaders('GET'),
      signal: opts.signal,
    })
  } catch (cause) {
    if (opts.signal?.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: '다운로드가 취소되었습니다.', retryable: false, cause })
    }
    return err({
      kind: 'network',
      status: null,
      code: 'network_error',
      message: cause instanceof Error ? cause.message : 'PDF 변환 다운로드에 실패했습니다.',
      retryable: true,
      cause,
    })
  }

  if (!isEpochCurrent(startEpoch)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }

  if (!response.ok) {
    let body: unknown = null
    try {
      body = await response.json()
    } catch {
      body = null
    }
    return err(classifyUploadFailure(response.status, body))
  }

  const blob = await readBlob(response, 'application/pdf')
  if (!isEpochCurrent(startEpoch)) {
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }
  if (!blob) {
    return err({ kind: 'decode', status: response.status, code: 'empty_body', message: 'PDF 데이터를 읽을 수 없습니다.', retryable: false })
  }

  const baseName = att.filename?.trim() || defaultFilenameForMime(att.id, att.mime_type)
  const pdfFilename = baseName.toLowerCase().endsWith('.pdf') ? baseName : `${baseName}.pdf`
  triggerBlobDownload(blob, pdfFilename)
  return ok(undefined)
}

export async function fetchDocumentText(
  attOrId: string | Pick<AttachmentRef, 'attachment_id' | 'id' | 'url'>,
  opts: DocumentFetchOptions = {},
): Promise<Result<string, ApiError>> {
  const id = resolveCanonicalAttachmentId(attOrId)
  const path = id ? documentTextPath(id) : null
  if (!path) {
    return err({ kind: 'validation', status: null, code: 'invalid_id', message: '올바르지 않은 첨부 ID입니다.', retryable: false })
  }
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch
  const startEpoch = currentSessionEpoch()
  const destination = parseUrl(resolveWorkspaceUrl(path), window.location.origin)
  if (!destination || destination.origin !== window.location.origin) {
    return err({ kind: 'validation', status: null, code: 'cross_origin', message: '외부 출처 문서는 불러올 수 없습니다.', retryable: false })
  }

  let response: Response
  try {
    response = await fetchImpl(destination.href, {
      method: 'GET',
      credentials: 'same-origin',
      mode: 'same-origin',
      redirect: 'error',
      headers: buildAttachmentAuthHeaders('GET', { Accept: 'text/markdown, text/plain' }),
      signal: opts.signal,
    })
  } catch (cause) {
    if (opts.signal?.aborted) {
      return err({ kind: 'aborted', status: null, code: null, message: '요청이 취소되었습니다.', retryable: false, cause })
    }
    return err({
      kind: 'network',
      status: null,
      code: 'network_error',
      message: cause instanceof Error ? cause.message : '추출 텍스트를 불러오지 못했습니다.',
      retryable: true,
      cause,
    })
  }

  if (!isEpochCurrent(startEpoch)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }

  if (!response.ok) {
    let body: unknown = null
    try {
      body = await response.json()
    } catch {
      body = null
    }
    return err(classifyUploadFailure(response.status, body))
  }

  const text = await response.text()
  if (!isEpochCurrent(startEpoch)) {
    return err({ kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false })
  }
  return ok(text)
}
