import { MAX_PREVIEW_BASE64 } from './addon-workshop-model'

interface Source { readonly key: string; readonly viewport: string }

// Local preview budgets only. Allow up to a 4 MiB worker reply for one base64
// string, and use MASC's document PNG dimensions (lib/masc_tui/term/graphics.ml).
const MAX_FRAME_EDGE = 4096
const MAX_FRAME_PIXELS = 4 * 1024 * 1024

// Check the static PNG envelope, leaving pixel decoding to <img> and its onError.
function frameBytes(binary: string, viewport: string) {
  // PNG signature, then exactly one 13-byte IHDR and its checksum.
  if (binary.length < 33 || !binary.startsWith('\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR')) return null
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i)
  const view = new DataView(bytes.buffer)
  const width = view.getUint32(16), height = view.getUint32(20)
  if (!width || !height || width > MAX_FRAME_EDGE || height > MAX_FRAME_EDGE ||
    width * height > MAX_FRAME_PIXELS || width + 'x' + height !== viewport) return null
  let hasData = false
  // Each chunk adds 12 bytes for length, type and checksum. Exclude animated
  // PNGs so a single reported viewport cannot expand into many frames.
  for (let offset = 33; offset + 12 <= binary.length;) {
    const length = view.getUint32(offset)
    const kind = binary.slice(offset + 4, offset + 8)
    offset += length + 12
    if (offset > binary.length || kind === 'IHDR' || kind === 'acTL' || kind === 'fcTL' || kind === 'fdAT') return null
    if (kind === 'IDAT' && length) hasData = true
    if (kind === 'IEND') return hasData && !length && offset === binary.length ? bytes : null
  }
  return null
}

/** Use only the image named by the selected report, and never follow an Add-on URL. */
export async function verifiedPng(value: unknown, source: Source): Promise<string | null> {
  if (typeof value !== 'string' || value.length > MAX_PREVIEW_BASE64 || value.length % 4 !== 0 ||
    !value.startsWith('iVBORw0KGgo') || !crypto.subtle) return null
  try {
    const binary = atob(value)
    const bytes = frameBytes(binary, source.viewport)
    if (!bytes || btoa(binary) !== value) return null
    const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))
    if (Array.from(hash, n => n.toString(16).padStart(2, '0')).join('') !== source.key) return null
    return 'data:image/png;base64,' + value
  } catch {
    return null
  }
}
