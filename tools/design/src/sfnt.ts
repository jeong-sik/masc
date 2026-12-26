// Reads what the engine needs to know from inside a TrueType font.

export interface Font { readonly bytes: Buffer; readonly tables: ReadonlyMap<string, number> }

/** Reads the same table directory for a cached file and a fresh download. */
export function fontOf(bytes: Buffer): Font | undefined {
  const HEAD = 12, ROW = 16, count = bytes.length < HEAD ? 0 : bytes.readUInt16BE(4)
  const rows = HEAD + count * ROW > bytes.length ? [] : Array.from({ length: count }, (_, i) => HEAD + i * ROW)
  const tables = new Map(rows.map(row => [bytes.toString('latin1', row, row + 4), bytes.readUInt32BE(row + 8)]))
  const whole = rows.every(row => bytes.readUInt32BE(row + 8) + bytes.readUInt32BE(row + 12) <= bytes.length)
  return whole && tables.has('cmap') ? { bytes, tables } : undefined
}

export function openFont(bytes: Buffer): Font {
  const font = fontOf(bytes)
  if (!font) throw new Error('the file is not a whole font')
  return font
}

/** The number of a letter's glyph, or 0 where the font has none. */
export function glyphOf({ bytes, tables }: Font, letter: string): number {
  const cmap = tables.get('cmap'), code = letter.codePointAt(0)!
  if (cmap === undefined) return 0
  for (let i = 0; i < bytes.readUInt16BE(cmap + 2); i++) {
    const platform = bytes.readUInt16BE(cmap + 4 + i * 8), sub = cmap + bytes.readUInt32BE(cmap + 8 + i * 8), format = bytes.readUInt16BE(sub)
    if (platform !== 0 && platform !== 3) continue
    if (format === 12) {
      for (let g = 0; g < bytes.readUInt32BE(sub + 12); g++) {
        const row = sub + 16 + g * 12, first = bytes.readUInt32BE(row)
        if (code >= first && code <= bytes.readUInt32BE(row + 4)) return bytes.readUInt32BE(row + 8) + code - first
      }
    } else if (format === 4 && code <= 0xffff) {
      const twice = bytes.readUInt16BE(sub + 6), ends = sub + 14, starts = ends + twice + 2, deltas = starts + twice, offsets = deltas + twice
      for (let s = 0; s < twice; s += 2) {
        if (code > bytes.readUInt16BE(ends + s)) continue
        const first = bytes.readUInt16BE(starts + s), offset = bytes.readUInt16BE(offsets + s), delta = bytes.readUInt16BE(deltas + s)
        if (code < first) break
        const glyph = offset ? bytes.readUInt16BE(offsets + s + offset + (code - first) * 2) : code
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
  if (fvar === undefined) return []
  const from = fvar + bytes.readUInt16BE(fvar + 4), size = bytes.readUInt16BE(fvar + 10)
  return Array.from({ length: bytes.readUInt16BE(fvar + 8) }, (_, i) => bytes.toString('latin1', from + i * size, from + i * size + 4))
}
