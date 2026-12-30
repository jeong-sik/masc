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
import { classifyHttpError, readWriteJson, type ApiError } from '../core/transport'
import {
  appendAttachmentQuery,
  attachmentUrlForId,
  extractAttachmentIdFromPath,
  isWorkspaceAttachmentId,
  isWorkspaceAttachmentPath,
  isWorkspaceMediaPath,
  isWorkspaceMediaSha256,
  isWorkspaceRasterMime,
} from '../lib/keeper-media'
import { parseUrl } from '../lib/parse-url'
import { err, ok, type Result } from '../lib/result'
import { formatBytes } from '../workspaces/settings/settings-number-format'
import { isNonBlank, isRecord } from '../lib/type-guards'
import { uuidV7 } from '../lib/uuid'
import { ALLOWED_AUDIO_TYPES, ALLOWED_IMAGE_TYPES, ALLOWED_TEXT_TYPES, ALLOWED_VIDEO_TYPES } from '../lib/attachment-mimes'
import { asFiniteNumber, asNonEmptyString } from '../lib/json-coerce'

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
  /** `null` when the size is not known. The store keeps no empty file, so a 0 on the wire says the same. */
  readonly bytes: number | null
  readonly width?: number | null
  readonly height?: number | null
  readonly filename?: string | null
  readonly origin?: AttachmentOrigin
  readonly created_at_unix?: number
  readonly retention?: string
  readonly caption?: string | null
  readonly tool_call_id?: string | null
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

  const explicitAttId = asNonEmptyString(raw.attachment_id)
  const explicitId = asNonEmptyString(raw.id)
  const rawUrl = asNonEmptyString(raw.url) ?? asNonEmptyString(raw.src) ?? asNonEmptyString(raw.media_ref)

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
  const sha256 = asNonEmptyString(raw.sha256) ?? sha256FromId
  const rawMime = asNonEmptyString(raw.mime_type) ?? asNonEmptyString(raw.media_type)
  const mimeType = rawMime ?? (raw.t === 'image' ? 'image/png' : 'application/octet-stream')
  const kind = inferAttachmentKind(mimeType, raw.kind ?? (raw.t === 'image' ? 'image' : undefined))
  const bytes = asPositiveInt(raw.bytes) ?? asPositiveInt(raw.size)
  const width = asPositiveInt(raw.width)
  const height = asPositiveInt(raw.height)
  const filename = asNonEmptyString(raw.filename) ?? asNonEmptyString(raw.name)
  const origin = asNonEmptyString(raw.origin) ?? undefined
  const createdAtUnix = asFiniteNumber(raw.created_at_unix) ?? undefined
  const retention = asNonEmptyString(raw.retention) ?? undefined
  const caption = asNonEmptyString(raw.caption) ?? asNonEmptyString(raw.cap) ?? asNonEmptyString(raw.alt)
  const toolCallId = asNonEmptyString(raw.tool_call_id) ?? asNonEmptyString(raw.toolCallId)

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
    bytes: a.bytes ?? b.bytes,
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
    ...(ref.bytes !== null ? { bytes: ref.bytes } : {}),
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
  const failure = classifyHttpError(status, body)
  const { code, retryable } = failure
  let message = typeof body === 'string' && body.trim() ? body.trim() : failure.message
  if (code === 'payload_too_large' && isRecord(body) && typeof body.maximum_bytes === 'number') {
    message = tooLargeMessage(body.maximum_bytes)
  }
  if (code === 'encrypted_document') {
    message = '암호가 걸린 문서는 처리할 수 없습니다. 암호를 푼 뒤 다시 올려 주세요.'
  }
  // An upload does not use compare-and-swap or return raw failure bodies.
  const kind = failure.kind === 'conflict_cas' ? 'validation' : failure.kind
  return { kind, status, code, message, retryable }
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
  readonly signal?: AbortSignal
  /** Fetch exposes no upload progress. Only a confirmed save reports completion. */
  readonly onProgress?: (percent: 100) => void
  readonly fetchImpl?: typeof fetch
}

function storedKind(mime: string): AttachmentKind | null {
  // A new public upload cannot create an opaque file, but a previous
  // internal capture of the same bytes keeps its stored format.
  if (mime === 'application/octet-stream') return 'document'
  if (ALLOWED_IMAGE_TYPES.includes(mime)) return 'image'
  if (ALLOWED_AUDIO_TYPES.includes(mime)) return 'audio'
  if (ALLOWED_VIDEO_TYPES.includes(mime)) return 'video'
  if (ALLOWED_TEXT_TYPES.includes(mime)
    || DOCUMENT_FORMATS.some(fmt => DOCUMENT_FORMAT_WIRE_MIME[fmt] === mime)) return 'document'
  return null
}

function dimension(value: unknown): value is number | null {
  return value === null || (typeof value === 'number' && Number.isSafeInteger(value) && value > 0)
}

function uploadReceipt(body: unknown, uploadId: string, size: number): AttachmentRef | null {
  if (!isRecord(body) || body.ok !== true || body.upload_id !== uploadId || 'error' in body
    || 'error_code' in body || 'success' in body) return null
  const stored = decodeStoredAttachment(body.data)
  return stored && stored.bytes === size ? stored : null
}

/** Unlike a history reference, a new receipt needs a complete stored record.
 * Deduplication can preserve a previous name and origin for these bytes. */
export function decodeStoredAttachment(data: unknown): AttachmentRef | null {
  if (!isRecord(data)) return null
  const size = data.bytes
  if (!isWorkspaceAttachmentId(data.id) || !isWorkspaceMediaSha256(data.sha256) || data.id !== `att_${data.sha256}`
    || data.attachment_id !== data.id || data.url !== attachmentUrlForId(data.id)
    || typeof size !== 'number' || !Number.isSafeInteger(size) || size < 1
    || data.retention !== 'durable' || !isNonBlank(data.mime_type)
    || !dimension(data.width) || !dimension(data.height)
    || !(data.filename === null || isNonBlank(data.filename))
    || !(data.origin === 'user_upload' || data.origin === 'connector_inbound'
      || data.origin === 'tool_capture' || data.origin === 'model_generated')
    || typeof data.created_at_unix !== 'number' || !Number.isFinite(data.created_at_unix)
    || data.created_at_unix < 0) return null
  const kind = storedKind(data.mime_type)
  if (kind === null || data.kind !== kind) return null
  return {
    id: data.id, attachment_id: data.attachment_id, sha256: data.sha256, url: data.url,
    mime_type: data.mime_type, kind, bytes: size, retention: 'durable', origin: data.origin,
    created_at_unix: data.created_at_unix, filename: data.filename, width: data.width, height: data.height,
  }
}

function interrupted(epoch: number, signal: AbortSignal | undefined, action: 'upload' | 'read'): ApiError | null {
  if (!isEpochCurrent(epoch)) {
    return { kind: 'epoch_stale', status: null, code: 'epoch_stale', message: '세션이 변경되었습니다.', retryable: false }
  }
  if (!signal?.aborted) return null
  const message = action === 'upload' ? '업로드가 취소되었습니다.' : '요청이 취소되었습니다.'
  return { kind: 'aborted', status: null, code: null, message, retryable: false }
}

// Keep the subscription until the body has been read, not just until
// headers arrive. A cached response can finish even after cancel().
function attachmentTransfer(caller: AbortSignal | undefined, action: 'upload' | 'read') {
  const epoch = currentSessionEpoch()
  const controller = new AbortController()
  const abort = () => controller.abort(caller?.reason)
  if (caller?.aborted) abort()
  else caller?.addEventListener('abort', abort, { once: true })
  const unsubscribe = sessionEpoch.subscribe((next) => {
    if (next !== epoch) controller.abort('epoch_stale')
  })
  return {
    signal: controller.signal,
    interruption: () => interrupted(epoch, controller.signal, action),
    release: () => {
      unsubscribe()
      caller?.removeEventListener('abort', abort)
    },
  }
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

  const transfer = attachmentTransfer(opts.signal, 'upload')
  const executeOnce = async (): Promise<Result<AttachmentRef, ApiError>> => {
    let uploadId: string
    try {
      uploadId = uuidV7()
    } catch {
      return err({ kind: 'validation', status: null, code: 'upload_id_unavailable',
        message: '업로드 요청을 식별할 수 없어 파일을 보내지 않았습니다.', retryable: false })
    }
    const extra: Record<string, string> = {
      'X-Masc-Upload-Id': uploadId,
      Accept: 'application/json',
      'Content-Type': resolvedMime,
    }
    if (filename && filename.trim()) {
      extra['X-Filename'] = encodeFilenameHeader(filename)
    }
    const beforeSend = transfer.interruption()
    if (beforeSend) return err(beforeSend)
    let response: Response
    try {
      response = await fetchImpl(resolveWorkspaceUrl('/api/v1/attachments'), {
        method: 'POST',
        credentials: 'same-origin',
        headers: buildAttachmentAuthHeaders('POST', extra),
        body: file,
        signal: transfer.signal,
      })
    } catch (cause) {
      const stopped = transfer.interruption()
      if (stopped) return err({ ...stopped, cause })
      return err({
        kind: 'network',
        status: null,
        code: 'network_error',
        message: '연결이 끊겨 파일 저장 여부를 확인하지 못했습니다.',
        retryable: false,
        cause,
      })
    }

    const afterHeaders = transfer.interruption()
    if (afterHeaders) {
      await response.body?.cancel().catch(() => {})
      return err(afterHeaders)
    }

    let parsedBody: unknown = null
    const ct = response.headers.get('content-type') ?? ''
    try {
      parsedBody = ct.includes('application/json') || ct === ''
        ? await readWriteJson(response)
        : await response.text()
    } catch {
      parsedBody = null
    }

    const afterBody = transfer.interruption()
    if (afterBody) return err(afterBody)
    if (!response.ok) {
      return err(classifyUploadFailure(response.status, parsedBody))
    }

    const decoded = response.status === 201 && !response.redirected
      ? uploadReceipt(parsedBody, uploadId, file.size) : null
    if (!decoded) {
      return err({
        kind: 'decode',
        status: response.status,
        code: 'invalid_attachment_ref',
        message: '이 파일의 저장 결과를 확인하지 못했습니다. 첨부하지 않았습니다.',
        retryable: false,
      })
    }
    opts.onProgress?.(100)
    return ok(decoded)
  }

  try {
    const cancelled = transfer.interruption()
    if (cancelled) return err(cancelled)
    const limits = await fetchAttachmentLimits(fetchImpl, transfer.signal)
    const afterLimits = transfer.interruption()
    if (afterLimits) return err(afterLimits)
    if (limits !== null) {
      const limit = uploadLimitOf(limits, resolvedMime.toLowerCase(), isDocumentUpload)
      if (file.size > limit) {
        return err({ kind: 'validation', status: null, code: 'payload_too_large', message: tooLargeMessage(limit), retryable: false })
      }
    }
    const prevCsrf = getActiveCsrfToken()
    const first = await executeOnce()
    const afterUpload = transfer.interruption()
    if (afterUpload) return err(afterUpload)
    if (
      !first.ok
      && first.error.kind === 'csrf_rejected'
      && canAccessMemberWorkspace(authSession.peek())
      && 'accountId' in authSession.peek()
    ) {
      const refreshed = await refreshSessionCsrf(fetchImpl)
      const afterRefresh = transfer.interruption()
      if (afterRefresh) return err(afterRefresh)
      if (refreshed && refreshed !== prevCsrf) {
        const retry = await executeOnce()
        const afterRetry = transfer.interruption()
        return afterRetry ? err(afterRetry) : retry
      }
    }
    return first
  } finally {
    transfer.release()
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

type AttachmentBytes = { readonly blob: Blob; readonly contentType: string; readonly disposition: string | null }
type AttachmentByteKind = 'file' | 'thumbnail' | 'page' | 'pdf' | 'export'
type Playable = 'audio' | 'video'
type AttachmentPlayback = AttachmentBytes | { readonly playbackUrl: string; readonly totalBytes: number }

// Keep the session subscription until the decoder finishes. A buffered
// response can still complete after its fetch signal was cancelled.
// The browser gives no reason for a lost connection, only a few words of its
// own language, so the message says how far the read came.
async function readAttachment<T>(
  path: string,
  kind: AttachmentByteKind | 'text' | Playable,
  opts: DocumentFetchOptions,
  readBody: (response: Response, probeUrl: string | null) => Promise<Result<T, ApiError>>,
): Promise<Result<T, ApiError>> {
  const destination = parseUrl(resolveWorkspaceUrl(path), window.location.origin)
  if (!destination || destination.origin !== window.location.origin) {
    return err({ kind: 'validation', status: null, code: 'cross_origin', message: '외부 출처 첨부는 불러올 수 없습니다.', retryable: false })
  }
  const transfer = attachmentTransfer(opts.signal, 'read')
  let answered = false
  try {
    const cancelled = transfer.interruption()
    if (cancelled) return err(cancelled)
    const fetchImpl = opts.fetchImpl ?? globalThis.fetch
    const headers = buildAttachmentAuthHeaders('GET', kind === 'text' ? { Accept: 'text/markdown, text/plain' } : undefined)
    // A native player can send same-origin cookies but cannot reproduce
    // custom request headers. Never put credentials in a media URL.
    const probe = (kind === 'audio' || kind === 'video') && Object.keys(headers).length === 0
    const response = await fetchImpl(destination.href, {
      method: 'GET',
      credentials: 'same-origin',
      mode: 'same-origin',
      redirect: 'error',
      headers: probe ? { Range: 'bytes=0-0' } : headers,
      ...(probe ? { cache: 'no-store' as const } : {}),
      signal: transfer.signal,
    })
    answered = true
    const afterHeaders = transfer.interruption()
    if (afterHeaders) {
      await response.body?.cancel().catch(() => {})
      return err(afterHeaders)
    }
    if (!response.ok) {
      let detail: unknown = null
      if (kind === 'page' || kind === 'pdf' || kind === 'text' || kind === 'export') {
        try { detail = await response.json() } catch { /* No readable error body. */ }
      } else {
        await response.body?.cancel().catch(() => {})
      }
      return err(transfer.interruption() ?? classifyUploadFailure(response.status, detail))
    }
    const result = await readBody(response, probe ? destination.href : null)
    const afterBody = transfer.interruption()
    return afterBody ? err(afterBody) : result
  } catch (cause) {
    const stopped = transfer.interruption()
    if (stopped) return err({ ...stopped, cause })
    return err({
      kind: 'network', status: null, code: 'network_error', retryable: true, cause,
      message: answered ? '파일을 끝까지 받지 못했습니다.' : '서버에 닿지 못했습니다.',
    })
  } finally {
    transfer.release()
  }
}

function readAttachmentBytes(
  path: string,
  kind: AttachmentByteKind,
  opts: DocumentFetchOptions,
): Promise<Result<AttachmentBytes, ApiError>> {
  return readAttachment(path, kind, opts, response => decodeAttachmentBytes(response, kind))
}

async function decodeAttachmentBytes(
  response: Response,
  kind: AttachmentByteKind,
): Promise<Result<AttachmentBytes, ApiError>> {
  const contentType = kind === 'pdf'
    ? 'application/pdf'
    : response.headers.get('content-type')?.split(';', 1)[0]?.trim() || 'application/octet-stream'
  if ((kind === 'thumbnail' || kind === 'page') && !isWorkspaceRasterMime(contentType)) {
    await response.body?.cancel().catch(() => {})
    return err({ kind: 'validation', status: response.status, code: 'non_raster_mime', message: `지원하지 않는 이미지 형식: ${contentType}`, retryable: false })
  }
  const bytes = await response.arrayBuffer()
  if (bytes.byteLength === 0) {
    return err({ kind: 'decode', status: response.status, code: 'empty_body', message: '첨부 데이터를 읽을 수 없습니다.', retryable: false })
  }
  return ok({
    blob: new Blob([bytes], { type: contentType }),
    contentType,
    disposition: response.headers.get('content-disposition'),
  })
}

/**
 * Fetches attachment bytes from a verified same-origin `/api/v1/attachments/<id>`
 * or legacy `/api/v1/media/<64hex>` path with the session cookie.
 */
export async function fetchAttachmentBlob(
  path: string,
  opts: FetchAttachmentBlobOptions = {},
): Promise<Result<AttachmentBytes, ApiError>> {
  if (!isWorkspaceMediaPath(path)) {
    return err({ kind: 'validation', status: null, code: 'invalid_path', message: '허용되지 않은 첨부 경로입니다.', retryable: false })
  }
  const queryParams: Record<string, string | number | undefined> = {}
  if (isWorkspaceAttachmentPath(path)) {
    if (typeof opts.maxPx === 'number' && opts.maxPx > 0) queryParams.max_px = Math.trunc(opts.maxPx)
    if (opts.format) queryParams.format = opts.format
  }
  if (opts.download) queryParams.download = 1
  return readAttachmentBytes(appendAttachmentQuery(path, queryParams), opts.requireRasterImage ? 'thumbnail' : 'file', opts)
}

/** Probe only raw attachment paths. A server that ignores Range returns
 *  the full file once, which the existing blob player can use directly. */
export function fetchAttachmentPlayback(
  path: string, kind: Playable, opts: DocumentFetchOptions = {},
): Promise<Result<AttachmentPlayback, ApiError>> {
  if (!isWorkspaceAttachmentPath(path) || path.includes('?') || path.includes('#')) {
    return fetchAttachmentBlob(path, opts)
  }
  return readAttachment<AttachmentPlayback>(path, kind, opts, async (response, probeUrl) => {
    if (response.status === 200) return decodeAttachmentBytes(response, 'file')
    await response.body?.cancel().catch(() => {})
    const range = /^bytes 0-0\/([1-9]\d*)$/i.exec(response.headers.get('content-range') ?? '')
    const totalBytes = Number(range?.[1])
    if (probeUrl === null || response.status !== 206 || response.redirected
      || !Number.isSafeInteger(totalBytes)
      || inferAttachmentKind(response.headers.get('content-type')) !== kind) {
      return err({ kind: 'decode', status: response.status, code: 'invalid_playback_range',
        message: '첨부 파일의 종류나 재생 구간을 확인할 수 없습니다.', retryable: false })
    }
    return ok({ playbackUrl: probeUrl, totalBytes })
  })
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
 * Triggers an authenticated browser file download using `?download=1`, so a
 * refusal is reported here instead of replacing the page of a raw `<a href>`.
 */
export async function downloadAttachment(
  att: Pick<AttachmentRef, 'url' | 'id' | 'mime_type' | 'filename'>,
  opts: { readonly fetchImpl?: typeof fetch; readonly signal?: AbortSignal } = {},
): Promise<Result<void, ApiError>> {
  const epoch = currentSessionEpoch()
  const res = await fetchAttachmentBlob(att.url, {
    download: true,
    signal: opts.signal,
    fetchImpl: opts.fetchImpl,
  })
  if (!res.ok) return res
  const stopped = interrupted(epoch, opts.signal, 'read')
  if (stopped) return err(stopped)
  triggerBlobDownload(
    res.value.blob,
    att.filename?.trim() || dispositionFilename(res.value.disposition)
      || defaultFilenameForMime(att.id, res.value.contentType || att.mime_type),
  )
  return ok(undefined)
}

/** Saves a file the server makes for this request. A refusal keeps its code. */
export async function downloadExport(
  path: string,
  fallbackName: string,
  opts: DocumentFetchOptions = {},
): Promise<Result<void, ApiError>> {
  const epoch = currentSessionEpoch()
  const res = await readAttachmentBytes(path, 'export', opts)
  if (!res.ok) return res
  const stopped = interrupted(epoch, opts.signal, 'read')
  if (stopped) return err(stopped)
  triggerBlobDownload(res.value.blob, dispositionFilename(res.value.disposition) ?? fallbackName)
  return ok(undefined)
}

export function triggerBlobDownload(blob: Blob, filename: string): void {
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
  const widthPt = asFiniteNumber(raw.width_pt)
  const heightPt = asFiniteNumber(raw.height_pt)
  if (index === null || widthPt === null || heightPt === null || widthPt <= 0 || heightPt <= 0) {
    return null
  }
  return { index, width_pt: widthPt, height_pt: heightPt }
}

function decodePageImage(raw: unknown): DocumentPageImage | null {
  if (!isRecord(raw)) return null
  const index = asPositiveInt(raw.index)
  const pngSha256 = asNonEmptyString(raw.png_sha256)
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
  const imageDigest = asNonEmptyString(raw.image_digest)
  const revision = asNonEmptyString(raw.revision)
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
    const sha256 = asNonEmptyString(raw.sha256)
    return sha256 ? { kind: 'ready', sha256 } : null
  }
  if (raw.kind === 'on_request') return { kind: 'on_request' }
  return null
}

function decodeDocumentTextSource(raw: unknown): DocumentTextSource | null {
  if (!isRecord(raw)) return null
  if (raw.kind === 'extracted') {
    const sha256 = asNonEmptyString(raw.sha256)
    return sha256 ? { kind: 'extracted', sha256 } : null
  }
  if (raw.kind === 'builtin_pdf_reader') return { kind: 'builtin_pdf_reader' }
  return null
}

function decodeDocumentRendition(raw: unknown): DocumentRendition | null {
  if (!isRecord(raw)) return null
  const sourceSha256 = asNonEmptyString(raw.source_sha256)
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
      const bytes = asFiniteNumber(raw.bytes)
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
      const setupCommand = asNonEmptyString(raw.setup_command)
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
      message: '문서 변환 정보를 불러오지 못했습니다.',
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
  const result = await readAttachmentBytes(path, 'page', opts)
  if (!result.ok) return result
  const { blob, contentType } = result.value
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
  const epoch = currentSessionEpoch()
  const result = await readAttachmentBytes(path, 'pdf', opts)
  if (!result.ok) return result
  const stopped = interrupted(epoch, opts.signal, 'read')
  if (stopped) return err(stopped)
  const { blob } = result.value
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
  return readAttachment<string>(path, 'text', opts, async response => ok(await response.text()))
}
