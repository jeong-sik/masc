// Makes a font file that belongs to a design. It has a name of its own: two
// files of one variable font still call themselves the same, and whatever asks
// for a font by name gets either. Its letters are as large, and stand as high in
// a line, as the design has them. A page asks a browser for that in its styles,
// and no toolkit has a word for it, so there the file has it.
import { type Font, glyphOf } from '../sfnt.ts'

const HEAD = 12, ROW = 16, EM = 18, WIDTHS = 34, HEIGHTS: Readonly<Record<string, number>> = { 'hhea': 4, 'OS/2': 68 }
/** The usual one, and the one where no line ends. */
const SPACES = [' ', '\u00a0']
/** Tables that were made for the font as it was: how it comes out at some sizes, and who signed it. */
const STALE = ['hdmx', 'VDMX', 'LTSH', 'DSIG']
const WINDOWS = 3, UNICODE = 1, ENGLISH = 0x409, ADJUSTMENT = 8, MAGIC = 0xb1b0afba
const FAMILY = 1, STYLE = 2, UNIQUE = 3, FULL = 4, POSTSCRIPT = 6, TYPOGRAPHIC_FAMILY = 16, TYPOGRAPHIC_STYLE = 17
export interface Names { readonly family: string; readonly style: string; readonly postscript: string }
/** What such a file has that the font has not. `above` and `below` are how far a line goes from its baseline, and `space` is the room between two words, all for letters that are set at one px. */
export interface Own { readonly names: Names; readonly scale: number; readonly above: number; readonly below: number; readonly space: number | undefined }

const fours = (n: number) => (n + 3) & ~3
const sumOf = (data: Buffer): number => { let sum = 0; for (let at = 0; at < data.length; at += 4) sum = (sum + data.readUInt32BE(at)) >>> 0; return sum }
const filled = (data: Buffer): Buffer => (data.length % 4 ? Buffer.concat([data, Buffer.alloc(fours(data.length) - data.length)]) : data)

interface Said { readonly platform: number; readonly encoding: number; readonly language: number; readonly id: number; readonly text: Buffer }
function saidIn(table: Buffer): Said[] {
  const texts = table.readUInt16BE(4)
  return Array.from({ length: table.readUInt16BE(2) }, (_, i) => {
    const at = 6 + 12 * i, [platform, encoding, language, id, length, from] = [0, 2, 4, 6, 8, 10].map(n => table.readUInt16BE(at + n)) as [number, number, number, number, number, number]
    return { platform, encoding, language, id, text: table.subarray(texts + from, texts + from + length) }
  })
}
function namesTable(all: readonly Said[]): Buffer {
  const sorted = all.toSorted((a, b) => a.platform - b.platform || a.encoding - b.encoding || a.language - b.language || a.id - b.id), head = Buffer.alloc(6 + 12 * sorted.length)
  head.writeUInt16BE(sorted.length, 2); head.writeUInt16BE(head.length, 4)
  let from = 0
  for (const [i, { platform, encoding, language, id, text }] of sorted.entries()) { for (const [n, value] of [platform, encoding, language, id, text.length, from].entries()) head.writeUInt16BE(value, 6 + 12 * i + 2 * n); from += text.length }
  return Buffer.concat([head, ...sorted.map(s => s.text)])
}

/** Who made it and what its licence is stay as they are. */
export function ownFont(font: Font, { names: { family, style, postscript }, scale, above, below, space }: Own): Buffer {
  const ours: Readonly<Record<number, string>> = { [FAMILY]: `${family} ${style}`, [STYLE]: 'Regular', [UNIQUE]: postscript, [FULL]: `${family} ${style}`, [POSTSCRIPT]: postscript, [TYPOGRAPHIC_FAMILY]: family, [TYPOGRAPHIC_STYLE]: style }
  // Letters are larger where fewer of their units make one em.
  const { bytes, tables: places } = font, em = Math.round(bytes.readUInt16BE(places.get('head')! + EM) / scale), heights = [above, -below, 0].map(n => Math.round(n * em))
  // The last glyphs of a font can share one width, and then none of them has its own.
  const own = bytes.readUInt16BE(places.get('hhea')! + WIDTHS), spaces = space === undefined ? [] : SPACES.map(letter => glyphOf(font, letter)).filter(glyph => glyph && glyph < own)
  const given = Object.entries(ours).map(([id, text]): Said => ({ platform: WINDOWS, encoding: UNICODE, language: ENGLISH, id: Number(id), text: Buffer.from(text, 'utf16le').swap16() }))
  const held = Array.from({ length: bytes.readUInt16BE(4) }, (_, i) => HEAD + ROW * i).filter(row => !STALE.includes(bytes.toString('latin1', row, row + 4))).map(row => {
    const tag = bytes.toString('latin1', row, row + 4), from = bytes.readUInt32BE(row + 8), data = Buffer.from(bytes.subarray(from, from + bytes.readUInt32BE(row + 12))), at = HEIGHTS[tag]
    if (tag === 'head') { data.writeUInt32BE(0, ADJUSTMENT); data.writeUInt16BE(em, EM) }
    if (tag === 'hmtx') for (const glyph of spaces) data.writeUInt16BE(Math.round(space! * em), 4 * glyph)
    if (at !== undefined) for (const [i, height] of heights.entries()) data.writeInt16BE(height, at + 2 * i)
    if (tag !== 'name') return { tag, data }
    // 25 is the name that a variable font begins those of its weights with.
    return { tag, data: namesTable([...saidIn(data).filter(({ id }) => ours[id] === undefined && id !== 25), ...given]) }
  })
  const tables = places.has('name') ? held : [...held, { tag: 'name', data: namesTable(given) }].toSorted((a, b) => (a.tag < b.tag ? -1 : 1))
  const head = Buffer.alloc(HEAD + ROW * tables.length)
  bytes.copy(head, 0, 0, HEAD)
  // The file says how to search its tables, by the largest power of two that is not above their number.
  const steps = Math.floor(Math.log2(tables.length)), most = 2 ** steps
  for (const [i, value] of [tables.length, most * ROW, steps, (tables.length - most) * ROW].entries()) head.writeUInt16BE(value, 4 + 2 * i)
  let from = head.length
  for (const [i, { tag, data }] of tables.entries()) {
    const row = HEAD + ROW * i
    head.write(tag, row, 'latin1'); head.writeUInt32BE(sumOf(filled(data)), row + 4); head.writeUInt32BE(from, row + 8); head.writeUInt32BE(data.length, row + 12)
    from += fours(data.length)
  }
  const whole = Buffer.concat([head, ...tables.map(t => filled(t.data))]), at = tables.findIndex(t => t.tag === 'head')
  whole.writeUInt32BE((MAGIC - sumOf(whole)) >>> 0, whole.readUInt32BE(HEAD + ROW * at + 8) + ADJUSTMENT)
  return whole
}
