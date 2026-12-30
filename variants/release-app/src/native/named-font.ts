// Gives a font file another name. Two files of one variable font still call
// themselves the same, and whatever asks for a font by name gets either.
// Such a file can have a width of its own for a glyph as well.
import type { Font } from '../sfnt.ts'

const HEAD = 12, ROW = 16, WINDOWS = 3, UNICODE = 1, ENGLISH = 0x409, ADJUSTMENT = 8, MAGIC = 0xb1b0afba
const FAMILY = 1, STYLE = 2, UNIQUE = 3, FULL = 4, POSTSCRIPT = 6, TYPOGRAPHIC_FAMILY = 16, TYPOGRAPHIC_STYLE = 17
export interface Names { readonly family: string; readonly style: string; readonly postscript: string }
export interface Width { readonly glyph: number; readonly width: number }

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
export function renamed({ bytes }: Font, { family, style, postscript }: Names, own?: Width): Buffer {
  const ours: Readonly<Record<number, string>> = { [FAMILY]: `${family} ${style}`, [STYLE]: 'Regular', [UNIQUE]: postscript, [FULL]: `${family} ${style}`, [POSTSCRIPT]: postscript, [TYPOGRAPHIC_FAMILY]: family, [TYPOGRAPHIC_STYLE]: style }
  const tables = Array.from({ length: bytes.readUInt16BE(4) }, (_, i) => {
    const row = HEAD + ROW * i, tag = bytes.toString('latin1', row, row + 4), from = bytes.readUInt32BE(row + 8), data = Buffer.from(bytes.subarray(from, from + bytes.readUInt32BE(row + 12)))
    if (tag === 'head') data.writeUInt32BE(0, ADJUSTMENT)
    if (tag === 'hmtx' && own) data.writeUInt16BE(own.width, 4 * own.glyph)
    if (tag !== 'name') return { tag, data }
    // 25 is the name that a variable font begins those of its weights with.
    const kept = saidIn(data).filter(({ id }) => ours[id] === undefined && id !== 25), given = Object.entries(ours).map(([id, text]): Said => ({ platform: WINDOWS, encoding: UNICODE, language: ENGLISH, id: Number(id), text: Buffer.from(text, 'utf16le').swap16() }))
    return { tag, data: namesTable([...kept, ...given]) }
  })
  const head = Buffer.alloc(HEAD + ROW * tables.length)
  bytes.copy(head, 0, 0, HEAD)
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
