import { decodeAttachmentRef, type AttachmentRef } from '../../api/attachments'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  attachmentUrlForId, isWorkspaceAttachmentId, parseWorkspaceRasterMime,
  type WorkspaceRasterMime,
} from '../../lib/keeper-media'
import {
  hasError, operations, serviceLink, type AttachmentResult, type ImageResult, type InlineImage,
  type Registration, type Row, type Template,
} from './connector-model'

// How many decoded bytes of inline images one result shows.
const INLINE_IMAGES_MAX_BYTES = 50 * 1024 * 1024

// Reuse the recorded-image decoder and byte ceiling for embedded document
// artwork and avatars. A URL and a declared media type are not image bytes.
export function inlineRaster(value: string): string | undefined {
  if (!value.startsWith('data:image/')) return
  const separator = value.indexOf(';base64,')
  if (separator < 0) return
  const mimeType = value.slice(5, separator)
  return inlineImages([{ type: 'image', data: value.slice(separator + 8), mimeType }])?.images[0]?.src
}

// Every caller names the producer's image hosts. The display component
// requires a separate user action before loading any remote URL.
export function resultImage(raw: unknown, ...hosts: string[]) {
  const source = asString(raw)
  if (!source) return
  if (source.startsWith('data:')) return inlineRaster(source)
  return serviceLink(source, ...hosts) ?? undefined
}

// Prefer a photo already in the record over contacting another host.
// The caller supplies only candidate sizes belonging to the same person.
export function portraitSource(candidates: readonly unknown[], check: (raw: unknown) => string | undefined) {
  let remote: string | undefined
  for (const candidate of candidates) {
    const src = check(candidate)
    if (src?.startsWith('data:')) return src
    remote ??= src
  }
  return remote
}

export function matchesRasterHeader(mime: WorkspaceRasterMime, data: string) {
  switch (mime) {
    case 'image/png': return data.startsWith('\x89PNG\r\n\x1a\n') && data.slice(12, 16) === 'IHDR'
    case 'image/jpeg': return data.startsWith('\xff\xd8\xff')
    case 'image/gif': return data.startsWith('GIF87a') || data.startsWith('GIF89a')
    case 'image/webp': return data.startsWith('RIFF') && data.slice(8, 12) === 'WEBP'
  }
}

export function userAudience(block: Row): 'show' | 'skip' | 'invalid' {
  if (block.annotations === undefined) return 'show'
  const annotations = asRecord(block.annotations)
  if (!annotations) return 'invalid'
  const roles = annotations.audience
  if (roles === undefined) return 'show'
  if (!Array.isArray(roles) || !roles.every(role => role === 'user' || role === 'assistant')) return 'invalid'
  return roles.includes('user') ? 'show' : 'skip'
}

// Only accept whole, already delivered raster data. No URL fetches, SVG,
// private MCP envelopes, artifact dereferences or local path interpretation.
export function inlineImages(entries: unknown[], drive = false): ImageResult | null {
  const images: InlineImage[] = []
  let remaining = INLINE_IMAGES_MAX_BYTES
  for (const raw of entries) {
    const row = asRecord(raw)
    if (!row || hasError(row)) return null
    if (!drive && (row.type !== 'image' || userAudience(row) !== 'show')) return null
    const mime = parseWorkspaceRasterMime(row.mimeType)
    const data = drive ? row.content : row.data
    if (!mime || typeof data !== 'string' || !data || data.length > Math.ceil(remaining / 3) * 4) return null
    try {
      const decoded = atob(data)
      if (decoded.length > remaining || !matchesRasterHeader(mime, decoded) || btoa(decoded) !== data) return null
      remaining -= decoded.length
    } catch {
      return null
    }
    images.push({
      src: `data:${mime};base64,${data}`, mime,
      title: asString(row.title) ?? asString(row.name) ?? `이미지 ${images.length + 1}`,
    })
  }
  return images.length ? { kind: 'images', images } : null
}

const screenshots: Template['decode'] = (value, envelope, _input, images) => {
  if (images?.length) return { kind: 'images', images }
  const blocks = Array.isArray(value) ? value : envelope?.content ?? envelope?.images
  return inlineImages(Array.isArray(blocks) ? blocks : [value])
}

// Only MASC's own attachment producers may reference the authenticated
// attachment API. Bind every supplied handle and URL to the same digest.
function attachment(raw: unknown, browser: boolean, music: boolean) {
  const row = asRecord(raw)
  if (!row || hasError(row) || !isWorkspaceAttachmentId(row.attachment_id)) return null
  const id = row.attachment_id
  const url = browser ? row.attachment_url : row.url
  if (url !== attachmentUrlForId(id)
    || (row.id !== undefined && row.id !== id)
    || (row.sha256 !== undefined && row.sha256 !== id.slice(4))
    || (row.artifact !== undefined && row.artifact !== id.slice(4) && row.artifact !== id)) return null
  const ref = decodeAttachmentRef({ ...row, url })
  if (!ref || ref.bytes === null) return null
  if (music) {
    const mime = ref.mime_type.toLowerCase()
    if (row.output === 'midi' && mime === 'audio/midi') return { ...ref, filename: 'score.mid' }
    if (row.output === 'audio' && mime === 'audio/wav') return { ...ref, filename: 'score.wav' }
    if (row.output === 'score' && mime === 'image/png') return { ...ref, filename: 'score.png' }
    return null
  }
  return parseWorkspaceRasterMime(ref.mime_type) ? { ...ref, kind: 'image' as const } : null
}

/** The stored picture that a browser tool's answer names. */
export function browserAttachment(raw: unknown): AttachmentRef | null {
  return attachment(raw, true, false)
}

/** The stored picture that stands for an image block in a Lane Add-on's answer. */
export function addonPicture(raw: unknown): AttachmentRef | null {
  const block = asRecord(raw)
  return block?.type === 'image' ? attachment({ ...block, mime_type: block.mimeType }, false, false) : null
}

function localMedia(source: 'image' | 'generated' | 'music' | 'browser') {
  return (_: unknown, row: Row | null): AttachmentResult | null => {
    if (!row) return null
    const records = source === 'generated' ? row.attachments : source === 'music' ? row.files : [row]
    if (!Array.isArray(records) || !records.length) return null
    if (source === 'generated' && row.count !== records.length) return null
    const attachments: AttachmentRef[] = []
    for (const raw of records) {
      const ref = attachment(raw, source === 'browser', source === 'music')
      if (!ref) return null
      attachments.push(ref)
    }
    return { kind: 'attachments', title: asString(row.title), attachments }
  }
}

export const mediaTemplates: Registration[] = [
  ...operations('googledrive', ['download_file_content'], '파일 미리보기', (_, row) =>
    asString(row?.id) ? inlineImages([row], true) : null),
  ...operations('playwright', ['browser_take_screenshot', 'take_screenshot'], '스크린샷', screenshots),
  ...operations('ego-lite', ['browser_screenshot', 'screenshot'], '스크린샷', screenshots),
  ...operations('figma', ['get_screenshot'], '스크린샷', screenshots),
  ...operations('xcode', ['screenshot', 'RenderPreview'], '미리보기', screenshots),
  ...operations('adb', ['screencap', 'screenshot'], '화면 캡처', screenshots),
  ['keeper_generate_image', { service: 'masc', operation: '생성 이미지', decode: localMedia('generated') }],
  ['keeper_image_read', { service: 'masc', operation: '이미지', decode: localMedia('image') }],
  ['keeper_music_render', { service: 'masc', operation: '렌더링', decode: localMedia('music') }],
  ['BrowserRead', { service: 'masc', operation: '브라우저', decode: localMedia('browser') }],
  ['masc_browser_read', { service: 'masc', operation: '브라우저', decode: localMedia('browser') }],
]
