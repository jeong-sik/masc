// Reads what the engine needs to know from inside a TrueType, OpenType or WOFF2 font.
import { brotliDecompressSync } from 'node:zlib'
import type { CustomFontType } from './protocol.ts'

/** What can be read of a font: its tables, by where each begins in some bytes. */
export interface Font { readonly bytes: Buffer; readonly tables: ReadonlyMap<string, number> }
/** One whose bytes are a file that programs open. Those that come out of a WOFF2 are not: it has the tables without their list, and some of them in another form. */
export interface FontFile extends Font { readonly isFile: true }
export const isFile = (font: Font): font is FontFile => 'isFile' in font

/** Known WOFF2 table tags indexed 0..62 per W3C WOFF2 2.0 Section 5.1. */
const WOFF2_KNOWN = [
  'cmap', 'head', 'hhea', 'hmtx', 'maxp', 'name', 'OS/2', 'post', 'cvt ', 'fpgm', 'glyf', 'loca', 'prep', 'CFF ',
  'VORG', 'EBDT', 'EBLC', 'gasp', 'hdmx', 'kern', 'LTSH', 'PCLT', 'VDMX', 'vhea', 'vmtx', 'BASE', 'GDEF', 'GPOS',
  'GSUB', 'EBSC', 'JSTF', 'MATH', 'CBDT', 'CBLC', 'COLR', 'CPAL', 'SVG ', 'sbix', 'acnt', 'avar', 'bdat', 'bloc',
  'bsln', 'cvar', 'fdsc', 'feat', 'fmtx', 'fvar', 'gvar', 'hsty', 'just', 'lcar', 'mort', 'morx', 'opbd', 'prop',
  'trak', 'Zapf', 'Silf', 'Glat', 'Gloc', 'Feat', 'Sill',
] as const
const WOFF2_OTHER = 63
const WOFF2_HEADER = 48
/** Cap decompressed WOFF2 stream size to guard against compression bombs. */
const MAX_DECOMPRESSED_FONT_BYTES = 64 * 1024 * 1024

/** Reads the same table directory for a cached file and a fresh download. */
export function fontOf(bytes: Buffer): FontFile | undefined {
  const HEAD = 12, ROW = 16, count = bytes.length < HEAD ? 0 : bytes.readUInt16BE(4)
  if (!count || HEAD + count * ROW > bytes.length) return undefined
  const rows = Array.from({ length: count }, (_, i) => HEAD + i * ROW)
  const tables = new Map(rows.map(row => [bytes.toString('latin1', row, row + 4), bytes.readUInt32BE(row + 8)]))
  const whole = rows.every(row => {
    const off = bytes.readUInt32BE(row + 8), len = bytes.readUInt32BE(row + 12)
    return off + len <= bytes.length
  })
  const cmap = tables.get('cmap')
  return whole && cmap !== undefined && cmap + 4 <= bytes.length ? { bytes, tables, isFile: true } : undefined
}

export function openFont(bytes: Buffer): FontFile {
  const font = fontOf(bytes)
  if (!font) throw new Error('the file is not a whole font')
  return font
}

/** Verifies that the cmap table header and referenced Unicode subtables stay inside the buffer. */
export function validateCmap({ bytes, tables }: Font): boolean {
  const cmap = tables.get('cmap')
  if (cmap === undefined || cmap + 4 > bytes.length) return false
  const numSubtables = bytes.readUInt16BE(cmap + 2)
  if (cmap + 4 + numSubtables * 8 > bytes.length) return false
  for (let i = 0; i < numSubtables; i++) {
    const platform = bytes.readUInt16BE(cmap + 4 + i * 8)
    const sub = cmap + bytes.readUInt32BE(cmap + 8 + i * 8)
    if (sub + 2 > bytes.length) return false
    if (platform !== 0 && platform !== 3) continue
    const format = bytes.readUInt16BE(sub)
    if (format === 12) {
      if (sub + 16 > bytes.length) return false
      const nGroups = bytes.readUInt32BE(sub + 12)
      if (sub + 16 + nGroups * 12 > bytes.length) return false
    } else if (format === 4) {
      if (sub + 14 > bytes.length) return false
      const segCountX2 = bytes.readUInt16BE(sub + 6)
      if (segCountX2 === 0 || segCountX2 % 2 !== 0) return false
      if (sub + 14 + segCountX2 * 4 + 2 > bytes.length) return false
    }
  }
  return true
}

function readBase128(bytes: Buffer, at: number): { readonly value: number; readonly next: number } | undefined {
  let accum = 0
  for (let i = 0; i < 5; i++) {
    if (at + i >= bytes.length) return undefined
    const byte = bytes[at + i]!
    // Leading zeros are invalid per WOFF2 Section 4.
    if (i === 0 && byte === 0x80) return undefined
    if ((accum & 0xfe000000) !== 0) return undefined
    accum = (accum << 7) | (byte & 0x7f)
    if ((byte & 0x80) === 0) return { value: accum >>> 0, next: at + i + 1 }
  }
  return undefined
}

const isTtfMagic = (bytes: Buffer, offset = 0): boolean =>
  bytes.length >= offset + 4
  && ((bytes[offset] === 0x00 && bytes[offset + 1] === 0x01 && bytes[offset + 2] === 0x00 && bytes[offset + 3] === 0x00)
    || bytes.toString('latin1', offset, offset + 4) === 'true')

const isOtfMagic = (bytes: Buffer, offset = 0): boolean =>
  bytes.length >= offset + 4 && bytes.toString('latin1', offset, offset + 4) === 'OTTO'

/** Strictly validates a WOFF2 file and exposes its uncompressed non-transformed tables (cmap, fvar, OS/2, etc.). */
export function woff2FontOf(bytes: Buffer): Font | undefined {
  if (bytes.length < WOFF2_HEADER || bytes.toString('latin1', 0, 4) !== 'wOF2') return undefined
  if (!isTtfMagic(bytes, 4) && !isOtfMagic(bytes, 4)) return undefined
  if (bytes.readUInt32BE(8) !== bytes.length) return undefined
  const numTables = bytes.readUInt16BE(12), reserved = bytes.readUInt16BE(14)
  const totalCompressedSize = bytes.readUInt32BE(20)
  if (numTables === 0 || reserved !== 0 || totalCompressedSize === 0) return undefined

  const entries: { readonly tag: string; readonly storedLength: number; readonly transformed: boolean }[] = []
  let pos = WOFF2_HEADER, totalStored = 0
  for (let i = 0; i < numTables; i++) {
    if (pos >= bytes.length) return undefined
    const flags = bytes[pos++]!, knownIdx = flags & 0x3f, txVersion = (flags >>> 6) & 0x03
    let tag: string
    if (knownIdx === WOFF2_OTHER) {
      if (pos + 4 > bytes.length) return undefined
      tag = bytes.toString('latin1', pos, pos + 4)
      pos += 4
    } else {
      const known = WOFF2_KNOWN[knownIdx]
      if (known === undefined) return undefined
      tag = known
    }
    const orig = readBase128(bytes, pos)
    if (!orig) return undefined
    pos = orig.next

    let transformed = false
    if (tag === 'glyf' || tag === 'loca') {
      if (txVersion !== 0 && txVersion !== 3) return undefined
      transformed = txVersion === 0
    } else if (tag === 'hmtx') {
      if (txVersion !== 0 && txVersion !== 1) return undefined
      transformed = txVersion === 1
    } else {
      if (txVersion !== 0) return undefined
    }

    let storedLength = orig.value
    if (transformed) {
      const tx = readBase128(bytes, pos)
      if (!tx) return undefined
      pos = tx.next
      storedLength = tx.value
    }
    totalStored += storedLength
    if (totalStored > MAX_DECOMPRESSED_FONT_BYTES) return undefined
    entries.push({ tag, storedLength, transformed })
  }
  if (pos + totalCompressedSize > bytes.length) return undefined

  let decompressed: Buffer
  try {
    decompressed = brotliDecompressSync(bytes.subarray(pos, pos + totalCompressedSize), { maxOutputLength: MAX_DECOMPRESSED_FONT_BYTES })
  } catch {
    return undefined
  }
  if (decompressed.length !== totalStored) return undefined

  const tables = new Map<string, number>()
  let offset = 0
  for (const entry of entries) {
    if (!entry.transformed) tables.set(entry.tag, offset)
    offset += entry.storedLength
  }
  const font: Font = { bytes: decompressed, tables }
  return validateCmap(font) ? font : undefined
}

/** Strict magic-byte + structural parser for uploaded custom font assets. */
export function customFontOf(bytes: Buffer, type: CustomFontType): Font | undefined {
  if (type === 'font/woff2') return woff2FontOf(bytes)
  if (type === 'font/ttf' && !isTtfMagic(bytes)) return undefined
  if (type === 'font/otf' && !isOtfMagic(bytes)) return undefined
  const font = fontOf(bytes)
  return font && validateCmap(font) ? font : undefined
}

/** The number of a letter's glyph, or 0 where the font has none. */
export function glyphOf({ bytes, tables }: Font, letter: string): number {
  const cmap = tables.get('cmap'), code = letter.codePointAt(0)
  if (cmap === undefined || code === undefined || cmap + 4 > bytes.length) return 0
  const numSubtables = bytes.readUInt16BE(cmap + 2)
  if (cmap + 4 + numSubtables * 8 > bytes.length) return 0
  for (let i = 0; i < numSubtables; i++) {
    const platform = bytes.readUInt16BE(cmap + 4 + i * 8), sub = cmap + bytes.readUInt32BE(cmap + 8 + i * 8)
    if (sub + 2 > bytes.length) continue
    const format = bytes.readUInt16BE(sub)
    if (platform !== 0 && platform !== 3) continue
    if (format === 12) {
      if (sub + 16 > bytes.length) continue
      const nGroups = bytes.readUInt32BE(sub + 12)
      if (sub + 16 + nGroups * 12 > bytes.length) continue
      for (let g = 0; g < nGroups; g++) {
        const row = sub + 16 + g * 12, first = bytes.readUInt32BE(row)
        if (code >= first && code <= bytes.readUInt32BE(row + 4)) return bytes.readUInt32BE(row + 8) + code - first
      }
    } else if (format === 4 && code <= 0xffff) {
      if (sub + 14 > bytes.length) continue
      const twice = bytes.readUInt16BE(sub + 6), ends = sub + 14, starts = ends + twice + 2, deltas = starts + twice, offsets = deltas + twice
      if (offsets + twice > bytes.length) continue
      for (let s = 0; s < twice; s += 2) {
        if (code > bytes.readUInt16BE(ends + s)) continue
        const first = bytes.readUInt16BE(starts + s), offset = bytes.readUInt16BE(offsets + s), delta = bytes.readUInt16BE(deltas + s)
        if (code < first) break
        let glyph = code
        if (offset) {
          const at = offsets + s + offset + (code - first) * 2
          if (at + 2 > bytes.length) break
          glyph = bytes.readUInt16BE(at)
        }
        if (glyph) return (glyph + delta) & 0xffff
        break
      }
    }
  }
  return 0
}

/** The lowest and the highest point of a letter, in em from its baseline. */
export function reach(font: Font, letter: string): readonly [low: number, high: number] | undefined {
  const { bytes, tables } = font, head = tables.get('head'), loca = tables.get('loca'), glyf = tables.get('glyf'), glyph = glyphOf(font, letter)
  if (!glyph || head === undefined || loca === undefined || glyf === undefined) return undefined
  const long = bytes.readInt16BE(head + 50) === 1, em = bytes.readUInt16BE(head + 18)
  const place = (n: number) => (long ? bytes.readUInt32BE(loca + n * 4) : bytes.readUInt16BE(loca + n * 2) * 2)
  // A glyph without an outline takes no room.
  if (place(glyph) === place(glyph + 1)) return undefined
  const outline = glyf + place(glyph)
  return [bytes.readInt16BE(outline + 4) / em, bytes.readInt16BE(outline + 8) / em]
}

/** The axes along which a variable font changes. */
export function axesOf({ bytes, tables }: Font): string[] {
  const fvar = tables.get('fvar')
  if (fvar === undefined || fvar + 12 > bytes.length) return []
  const from = fvar + bytes.readUInt16BE(fvar + 4), count = bytes.readUInt16BE(fvar + 8), size = bytes.readUInt16BE(fvar + 10)
  if (size < 4 || from + count * size > bytes.length) return []
  return Array.from({ length: count }, (_, i) => bytes.toString('latin1', from + i * size, from + i * size + 4))
}

/** Weight or variable weight range read from fvar (`wght`) or OS/2 (`usWeightClass`), falling back to 400. */
export function weightRangeOf({ bytes, tables }: Font): string {
  const clampWeight = (n: number) => Math.max(1, Math.min(1000, Math.round(n)))
  const fvar = tables.get('fvar')
  if (fvar !== undefined && fvar + 12 <= bytes.length) {
    const from = fvar + bytes.readUInt16BE(fvar + 4), count = bytes.readUInt16BE(fvar + 8), size = bytes.readUInt16BE(fvar + 10)
    if (size >= 16 && from + count * size <= bytes.length) {
      for (let i = 0; i < count; i++) {
        const at = from + i * size
        if (bytes.toString('latin1', at, at + 4) === 'wght') {
          const low = clampWeight(bytes.readInt32BE(at + 4) / 65536), high = clampWeight(bytes.readInt32BE(at + 12) / 65536)
          return low < high ? `${low} ${high}` : String(low)
        }
      }
    }
  }
  const os2 = tables.get('OS/2')
  if (os2 !== undefined && os2 + 6 <= bytes.length) {
    const weight = bytes.readUInt16BE(os2 + 4)
    if (weight >= 1 && weight <= 1000) return String(weight)
  }
  return '400'
}
