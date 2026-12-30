/** Upload preview and server receipts share the store's canonical MIME types. */
import { WORKSPACE_RASTER_MIMES } from './keeper-media'

export const ALLOWED_IMAGE_TYPES: readonly string[] = WORKSPACE_RASTER_MIMES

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
 * The MIME types the attachment store keeps text under (`Text_format.wire_mime`
 * in `lib/media_format/text_format.ml`). There is no `text/*` wildcard; the
 * server checks the bytes as UTF-8 text again.
 */
export const ALLOWED_TEXT_TYPES: readonly string[] = [
  'text/plain',
  'text/csv',
  'text/tab-separated-values',
  'text/markdown',
  'application/json',
  'text/yaml',
  'application/toml',
]
