/**
 * Client-side attachment MIME / size validation and local preview helpers.
 *
 * Shared by `<AttachmentComposer>` (Keeper Chat + Board) and `<AttachmentGallery>`.
 */

import {
  DOCUMENT_FORMATS,
  DOCUMENT_FORMAT_EXTENSIONS,
  DOCUMENT_FORMAT_LABELS,
  DOCUMENT_FORMAT_WIRE_MIME,
  documentFormatOfFilename,
  documentFormatOfMime,
  type AttachmentKind,
} from '../../api/attachments'

export const ALLOWED_IMAGE_TYPES: readonly string[] = [
  'image/png',
  'image/jpeg',
  'image/webp',
  'image/gif',
]

export const ALLOWED_DOCUMENT_TYPES: readonly string[] = DOCUMENT_FORMATS.map(
  (fmt) => DOCUMENT_FORMAT_WIRE_MIME[fmt],
)

export const ALLOWED_DOCUMENT_EXTENSIONS: readonly string[] = DOCUMENT_FORMATS.map(
  (fmt) => DOCUMENT_FORMAT_EXTENSIONS[fmt],
)

export const ALLOWED_AUDIO_TYPES: readonly string[] = [
  'audio/mpeg',
  'audio/wav',
  'audio/ogg',
  'audio/midi',
  'audio/mp4',
  'audio/webm',
]

export const ALLOWED_VIDEO_TYPES: readonly string[] = [
  'video/mp4',
  'video/webm',
  'video/quicktime',
]

/**
 * The declared MIME types the attachment store takes as text
 * (`Text_format.of_mime` in `lib/media_format/text_format.ml`). There is no
 * `text/*` wildcard; the server checks the bytes as UTF-8 text again.
 */
export const ALLOWED_TEXT_TYPES: readonly string[] = [
  'text/plain',
  'text/csv',
  'text/tab-separated-values',
  'text/markdown',
  'application/json',
  'text/yaml',
  'application/yaml',
  'application/toml',
  'text/x-python',
  'text/x-c',
  'text/x-csrc',
  'text/x-chdr',
  'text/x-c++src',
  'text/x-c++hdr',
  'text/x-java',
  'text/x-go',
  'text/rust',
  'text/x-ocaml',
  'text/x-ruby',
  'text/x-shellscript',
  'application/x-shellscript',
  'application/x-sh',
  'application/sql',
]

/** The MIME type sent for a text file the browser declares no type for. */
const TEXT_EXTENSION_MIME_MAP: Readonly<Record<string, string>> = {
  '.txt': 'text/plain',
  '.csv': 'text/csv',
  '.tsv': 'text/tab-separated-values',
  '.md': 'text/markdown',
  '.markdown': 'text/markdown',
  '.json': 'application/json',
  '.yaml': 'text/yaml',
  '.yml': 'text/yaml',
  '.toml': 'application/toml',
  '.py': 'text/plain',
  '.c': 'text/plain',
  '.h': 'text/plain',
  '.cpp': 'text/plain',
  '.hpp': 'text/plain',
  '.java': 'text/plain',
  '.go': 'text/plain',
  '.rs': 'text/plain',
  '.ml': 'text/plain',
  '.mli': 'text/plain',
  '.rb': 'text/plain',
  '.sh': 'text/plain',
  '.sql': 'text/plain',
}

export const ALLOWED_TEXT_EXTENSIONS: readonly string[] = Object.keys(TEXT_EXTENSION_MIME_MAP)

export const ALLOWED_ATTACHMENT_TYPES: readonly string[] = [
  ...ALLOWED_IMAGE_TYPES,
  ...ALLOWED_DOCUMENT_TYPES,
  ...ALLOWED_TEXT_TYPES,
  ...ALLOWED_AUDIO_TYPES,
  ...ALLOWED_VIDEO_TYPES,
]

export const ATTACHMENT_INPUT_ACCEPT = [
  'image/*',
  ...ALLOWED_DOCUMENT_EXTENSIONS,
  ...ALLOWED_DOCUMENT_TYPES,
  ...ALLOWED_TEXT_EXTENSIONS,
  ...ALLOWED_TEXT_TYPES,
  'audio/*',
  'video/mp4',
  'video/webm',
  'video/quicktime',
].join(',')

/** Default per-file limit for images/documents/audio: 20 MiB. */
export const DEFAULT_MAX_ATTACHMENT_BYTES = 20 * 1024 * 1024

/** Default per-file limit for video clips: 50 MiB. */
export const DEFAULT_MAX_VIDEO_BYTES = 50 * 1024 * 1024

/** Max attachments per single message or post. */
export const MAX_COMPOSER_ATTACHMENTS = 8

const MIME_ALIAS_MAP: Readonly<Record<string, string>> = {
  'audio/x-midi': 'audio/midi',
  'audio/mid': 'audio/midi',
  'audio/x-wav': 'audio/wav',
  'audio/wave': 'audio/wav',
  'audio/x-m4a': 'audio/mp4',
  'audio/mp3': 'audio/mpeg',
  'video/x-m4v': 'video/mp4',
  'image/jpg': 'image/jpeg',
  'application/vnd.haansoft-hwp': DOCUMENT_FORMAT_WIRE_MIME.hwp,
  'application/x-hwp-v5': DOCUMENT_FORMAT_WIRE_MIME.hwp,
  'application/x-hwpx': DOCUMENT_FORMAT_WIRE_MIME.hwpx,
  'application/vnd.hancom.hwpx': DOCUMENT_FORMAT_WIRE_MIME.hwpx,
  'application/x-hwp+zip': DOCUMENT_FORMAT_WIRE_MIME.hwpx,
  'application/x-yaml': 'text/yaml',
  'text/x-yaml': 'text/yaml',
  'text/x-markdown': 'text/markdown',
  'text/x-python-script': 'text/x-python',
}

const EXTENSION_MIME_MAP: Readonly<Record<string, string>> = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.pdf': DOCUMENT_FORMAT_WIRE_MIME.pdf,
  '.hwp': DOCUMENT_FORMAT_WIRE_MIME.hwp,
  '.hwpx': DOCUMENT_FORMAT_WIRE_MIME.hwpx,
  '.doc': DOCUMENT_FORMAT_WIRE_MIME.doc,
  '.docx': DOCUMENT_FORMAT_WIRE_MIME.docx,
  '.xls': DOCUMENT_FORMAT_WIRE_MIME.xls,
  '.xlsx': DOCUMENT_FORMAT_WIRE_MIME.xlsx,
  '.ppt': DOCUMENT_FORMAT_WIRE_MIME.ppt,
  '.pptx': DOCUMENT_FORMAT_WIRE_MIME.pptx,
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.wave': 'audio/wav',
  '.ogg': 'audio/ogg',
  '.oga': 'audio/ogg',
  '.mid': 'audio/midi',
  '.midi': 'audio/midi',
  '.m4a': 'audio/mp4',
  '.mp4': 'video/mp4',
  '.m4v': 'video/mp4',
  '.mov': 'video/quicktime',
  '.webm': 'video/webm',
  ...TEXT_EXTENSION_MIME_MAP,
}

const BLOCKED_EXECUTABLE_TYPES = new Set([
  'image/svg+xml',
  'text/html',
  'application/xhtml+xml',
  'application/javascript',
  'text/javascript',
])

const BLOCKED_EXTENSIONS = new Set([
  '.svg',
  '.html',
  '.htm',
  '.xhtml',
  '.js',
  '.mjs',
])

export function fileExtensionOf(name: string): string {
  const lower = name.trim().toLowerCase()
  const dot = lower.lastIndexOf('.')
  return dot >= 0 ? lower.slice(dot) : ''
}

export function normalizeAttachmentMimeType(rawMime: string): string {
  const base = rawMime.trim().toLowerCase().split(';')[0]?.trim() ?? ''
  if (!base) return ''
  return MIME_ALIAS_MAP[base] ?? base
}

const ZIP_CONTAINER_MIMES = new Set(['application/zip', 'application/x-zip-compressed'])
const ZIP_DOCUMENT_EXTENSIONS = new Set(['.hwpx', '.docx', '.xlsx', '.pptx'])

/**
 * Resolve the effective MIME type for a browser `File`, normalizing aliases
 * (`audio/x-midi` -> `audio/midi`, `audio/x-wav` -> `audio/wav`, `video/x-m4v` -> `video/mp4`)
 * and falling back to filename extension when the browser supplies empty,
 * `application/octet-stream`, or generic ZIP MIME types for OOXML/HWPX packages.
 */
export function resolveAttachmentMimeType(file: Pick<File, 'name' | 'type'>): string {
  const raw = normalizeAttachmentMimeType(file.type)
  const ext = fileExtensionOf(file.name)
  const genericContainer =
    !raw
    || raw === 'application/octet-stream'
    || (ZIP_CONTAINER_MIMES.has(raw) && ZIP_DOCUMENT_EXTENSIONS.has(ext))
  if (!genericContainer) return raw
  if (ext && EXTENSION_MIME_MAP[ext]) return EXTENSION_MIME_MAP[ext]
  return raw || 'application/octet-stream'
}

export function classifyAttachmentKind(mimeType: string): AttachmentKind {
  const lower = normalizeAttachmentMimeType(mimeType)
  if (lower.startsWith('image/')) return 'image'
  if (lower.startsWith('audio/')) return 'audio'
  if (lower.startsWith('video/')) return 'video'
  return 'document'
}

export function isMidiMimeType(mimeType: string, filename?: string | null): boolean {
  const normalized = normalizeAttachmentMimeType(mimeType)
  if (normalized === 'audio/midi') return true
  if (filename) {
    const ext = fileExtensionOf(filename)
    if (ext === '.mid' || ext === '.midi') return true
  }
  return false
}

export function audioFormatBadge(mimeType: string, filename?: string | null): string {
  if (isMidiMimeType(mimeType, filename)) return 'MIDI'
  const normalized = normalizeAttachmentMimeType(mimeType)
  switch (normalized) {
    case 'audio/wav':
      return 'WAV'
    case 'audio/mpeg':
      return 'MP3'
    case 'audio/ogg':
      return 'OGG'
    case 'audio/mp4':
      return 'M4A'
    case 'audio/webm':
      return 'WEBM'
    default: {
      const ext = filename ? fileExtensionOf(filename).replace(/^\./, '').toUpperCase() : ''
      return ext || 'AUDIO'
    }
  }
}

export function videoFormatBadge(mimeType: string, filename?: string | null): string {
  const normalized = normalizeAttachmentMimeType(mimeType)
  switch (normalized) {
    case 'video/mp4':
      return 'MP4'
    case 'video/webm':
      return 'WEBM'
    case 'video/quicktime':
      return 'MOV'
    default: {
      const ext = filename ? fileExtensionOf(filename).replace(/^\./, '').toUpperCase() : ''
      return ext || 'VIDEO'
    }
  }
}

export function documentFormatBadge(mimeType: string, filename?: string | null): string {
  const fromMime = documentFormatOfMime(mimeType)
  if (fromMime !== null) return DOCUMENT_FORMAT_LABELS[fromMime]
  const fromName = documentFormatOfFilename(filename)
  if (fromName !== null) return DOCUMENT_FORMAT_LABELS[fromName]
  return 'DOC'
}

export function maxBytesForAttachmentMime(mimeType: string, explicitMaxBytes?: number): number {
  if (typeof explicitMaxBytes === 'number' && Number.isFinite(explicitMaxBytes) && explicitMaxBytes > 0) {
    return explicitMaxBytes
  }
  return classifyAttachmentKind(mimeType) === 'video'
    ? DEFAULT_MAX_VIDEO_BYTES
    : DEFAULT_MAX_ATTACHMENT_BYTES
}

/**
 * Validate a candidate file before upload. Returns `null` when valid or a
 * human-readable Korean error message when rejected.
 */
export function validateAttachmentFile(
  file: Pick<File, 'name' | 'type' | 'size'>,
  maxBytes?: number,
): string | null {
  const mime = resolveAttachmentMimeType(file)
  const ext = fileExtensionOf(file.name)

  if (BLOCKED_EXECUTABLE_TYPES.has(mime) || BLOCKED_EXTENSIONS.has(ext)) {
    return `${file.name || '파일'}: SVG·HTML·스크립트 파일은 보안상 첨부할 수 없습니다.`
  }

  if (!ALLOWED_ATTACHMENT_TYPES.includes(mime)) {
    return `${file.name || '파일'}: 지원하지 않는 형식입니다 (${mime}). PNG/JPEG/WebP/GIF, PDF·HWP·HWPX·DOC·DOCX·XLS·XLSX·PPT·PPTX 문서, TXT·CSV·TSV·MD·JSON·YAML·TOML·소스 코드 글 파일, MP3/WAV/OGG/MIDI/M4A/WebM 오디오, MP4/WebM/MOV 비디오만 가능합니다.`
  }

  if (file.size <= 0) {
    return `${file.name || '파일'}: 빈 파일은 첨부할 수 없습니다.`
  }

  const limit = maxBytesForAttachmentMime(mime, maxBytes)
  if (file.size > limit) {
    return `${file.name || '파일'}: 최대 크기(${formatAttachmentBytes(limit)})를 초과했습니다 (${formatAttachmentBytes(file.size)}).`
  }

  return null
}

export function formatAttachmentBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return '0 B'
  if (bytes < 1024) return `${Math.round(bytes)} B`
  const kib = bytes / 1024
  if (kib < 1024) return `${kib < 10 ? kib.toFixed(1) : Math.round(kib)} KB`
  const mib = kib / 1024
  return `${mib < 10 ? mib.toFixed(1) : Math.round(mib)} MB`
}

export function formatAttachmentOrigin(origin?: string | null): string | null {
  if (!origin) return null
  switch (origin) {
    case 'user_upload':
      return '사용자 업로드'
    case 'tool_capture':
      return '도구 캡처'
    case 'model_generated':
      return '모델 생성'
    case 'board_upload':
      return '게시판 첨부'
    default:
      return origin
  }
}

export function createLocalPreviewUrl(file: File, mimeType: string): string | null {
  if (classifyAttachmentKind(mimeType) !== 'image') return null
  if (typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function') return null
  try {
    return URL.createObjectURL(file)
  } catch {
    return null
  }
}

export function revokeLocalPreviewUrl(url: string | null | undefined): void {
  if (!url || !url.startsWith('blob:')) return
  if (typeof URL === 'undefined' || typeof URL.revokeObjectURL !== 'function') return
  try {
    URL.revokeObjectURL(url)
  } catch {
    // Ignore revoke failures on already-released URLs.
  }
}

/**
 * Best-effort client-side image dimension readout (returns `null` in non-DOM
 * environments or when decoding fails).
 */
export function readImageDimensions(file: File): Promise<{ width: number; height: number } | null> {
  if (typeof Image === 'undefined' || typeof URL === 'undefined' || typeof URL.createObjectURL !== 'function') {
    return Promise.resolve(null)
  }
  return new Promise((resolve) => {
    const objectUrl = URL.createObjectURL(file)
    const img = new Image()
    const cleanup = () => {
      try {
        URL.revokeObjectURL(objectUrl)
      } catch {
        // ignore
      }
    }
    img.onload = () => {
      const w = img.naturalWidth
      const h = img.naturalHeight
      cleanup()
      resolve(w > 0 && h > 0 ? { width: w, height: h } : null)
    }
    img.onerror = () => {
      cleanup()
      resolve(null)
    }
    img.src = objectUrl
  })
}

/**
 * Extract File instances from either a ClipboardEvent's `clipboardData` or a
 * DragEvent's `dataTransfer`. Deduplicates `items` vs `files`.
 */
export function extractTransferFiles(transfer: DataTransfer | null | undefined): File[] {
  if (!transfer) return []
  const out: File[] = []
  const seen = new Set<File>()

  if (transfer.items && transfer.items.length > 0) {
    for (let i = 0; i < transfer.items.length; i += 1) {
      const item = transfer.items[i]
      if (!item || item.kind !== 'file') continue
      const f = item.getAsFile()
      if (f && !seen.has(f)) {
        seen.add(f)
        out.push(f)
      }
    }
  }

  if (out.length === 0 && transfer.files && transfer.files.length > 0) {
    for (let i = 0; i < transfer.files.length; i += 1) {
      const f = transfer.files[i]
      if (f && !seen.has(f)) {
        seen.add(f)
        out.push(f)
      }
    }
  }

  return out
}
