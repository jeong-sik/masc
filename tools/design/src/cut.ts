// Cuts a font down to the letters a sheet can show, on this machine. What a
// sheet says never leaves it: only the name of a family is asked for outside.
import { readFile } from 'node:fs/promises'
import { promisify } from 'node:util'
import { brotliCompress, brotliCompressSync, constants } from 'node:zlib'
import { subsetter } from './assets.ts'
import { axesOf, openFont } from './sfnt.ts'

/** The part of HarfBuzz's C interface that cutting needs. A number is an address. */
interface HarfBuzz {
  readonly memory: WebAssembly.Memory
  _initialize(): void
  malloc(size: number): number
  free(at: number): void
  hb_blob_create(data: number, size: number, mode: number, user: number, destroy: number): number
  hb_blob_destroy(blob: number): void
  hb_blob_get_data(blob: number, size: number): number
  hb_blob_get_length(blob: number): number
  hb_face_create(blob: number, index: number): number
  hb_face_destroy(face: number): void
  hb_face_reference_blob(face: number): number
  hb_set_add(set: number, value: number): void
  hb_set_clear(set: number): void
  hb_set_invert(set: number): void
  hb_subset_input_create_or_fail(): number
  hb_subset_input_destroy(input: number): void
  hb_subset_input_set(input: number, which: number): number
  hb_subset_input_set_flags(input: number, flags: number): void
  hb_subset_input_unicode_set(input: number): number
  hb_subset_input_keep_everything(input: number): void
  hb_subset_input_pin_axis_to_default(input: number, face: number, tag: number): number
  hb_subset_input_pin_axis_location(input: number, face: number, tag: number, at: number): number
  hb_subset_or_fail(face: number, input: number): number
}
// These come from hb.h and hb-subset.h.
const WRITABLE = 2, LAYOUT_FEATURES = 6, NO_HINTING = 1

// Its program is built with 65 MB of memory, and never gets more. A Korean or
// Chinese font that varies weighs up to 30 MB, and comes out nearly as large again.
/** What asks for memory in a program: 4096 pages of 64 KB. */
const MEMORY = 5, ROOM = Buffer.from([MEMORY, 4, 1, 0, 0x80, 0x20]), HEADER = 8
/** The program with that. It is a row of sections, each with its number, its length and its words, and a length has seven bits to a byte. */
function roomier(program: Buffer) {
  for (let at = HEADER; at < program.length;) {
    let size = 0, from = at + 1, bits = 0
    do { size |= (program[from]! & 0x7f) << bits; bits += 7 } while (program[from++]! & 0x80)
    if (program[at] === MEMORY) return Buffer.concat([program.subarray(0, at), ROOM, program.subarray(from + size)])
    at = from + size
  }
  throw new Error('the font cutter has no memory of its own')
}

let loaded: Promise<HarfBuzz> | undefined
// One that could not be loaded, as when too many files are open, is tried again.
const harfbuzz = () => (loaded ??= readFile(subsetter).then(async bytes => {
  const { instance } = await WebAssembly.instantiate(roomier(bytes))
  const hb = instance.exports as unknown as HarfBuzz
  hb._initialize()
  return hb
}).catch((problem: unknown) => { loaded = undefined; throw problem }))

/** The axes that plain CSS moves along. A font can have more, and they weigh a lot. */
const MOVED_BY_CSS = ['wght', 'wdth', 'opsz', 'slnt', 'ital']
const tagOf = (axis: string) => Buffer.from(axis, 'latin1').readUInt32BE(0)

const OUTLINES = ['glyf', 'CFF ', 'CFF2']
const hasLetters = (font: Buffer): boolean => { const { tables } = openFont(font); return OUTLINES.some(tag => tables.has(tag)) }
/** What HarfBuzz makes of a font, asked for by what is set on the input. */
async function madeOf(whole: Buffer, asks: (hb: HarfBuzz, input: number, face: number) => void): Promise<Buffer> {
  const hb = await harfbuzz(), at = hb.malloc(whole.length)
  // The memory can move when it grows, so every view is taken anew.
  new Uint8Array(hb.memory.buffer).set(whole, at)
  const blob = hb.hb_blob_create(at, whole.length, WRITABLE, 0, 0), face = hb.hb_face_create(blob, 0), input = hb.hb_subset_input_create_or_fail()
  hb.hb_blob_destroy(blob)
  try {
    if (!input) throw new Error('the font cutter has no memory left')
    asks(hb, input, face)
    const cut = hb.hb_subset_or_fail(face, input)
    if (!cut) throw new Error('the font could not be cut')
    const out = hb.hb_face_reference_blob(cut), from = hb.hb_blob_get_data(out, 0), size = hb.hb_blob_get_length(out)
    const data = Buffer.from(new Uint8Array(hb.memory.buffer, from, size))
    hb.hb_blob_destroy(out); hb.hb_face_destroy(cut)
    // It leaves out a table that it has no room for, and tells nobody.
    if (hasLetters(whole) && !hasLetters(data)) throw new Error('the font cutter has no room for the letters of the font')
    return data
  } finally {
    if (input) hb.hb_subset_input_destroy(input)
    hb.hb_face_destroy(face); hb.free(at)
  }
}

/**
 * The font with the outlines and rules of these letters alone. Of its axes
 * those stay that plain CSS moves along, and the ones that are named.
 */
export const cutFont = (whole: Buffer, letters: Iterable<string>, named: readonly string[] = []): Promise<Buffer> => madeOf(whole, (hb, input, face) => {
  hb.hb_subset_input_set_flags(input, NO_HINTING)
  const features = hb.hb_subset_input_set(input, LAYOUT_FEATURES), wanted = hb.hb_subset_input_unicode_set(input)
  // An empty set turned around is every feature.
  hb.hb_set_clear(features); hb.hb_set_invert(features)
  for (const letter of letters) hb.hb_set_add(wanted, letter.codePointAt(0)!)
  for (const axis of axesOf(openFont(whole))) if (!MOVED_BY_CSS.includes(axis) && !named.includes(axis)) hb.hb_subset_input_pin_axis_to_default(input, face, tagOf(axis))
})

/** The whole font held at one place of its axes, for what cannot move along them. An axis that is not named stays where the font has it by itself. */
export const heldFont = (whole: Buffer, places: Readonly<Record<string, number>>): Promise<Buffer> => madeOf(whole, (hb, input, face) => {
  hb.hb_subset_input_keep_everything(input)
  for (const axis of axesOf(openFont(whole))) {
    const at = places[axis]
    if (at === undefined) hb.hb_subset_input_pin_axis_to_default(input, face, tagOf(axis)); else hb.hb_subset_input_pin_axis_location(input, face, tagOf(axis), at)
  }
})

// -- WOFF2, for a page that travels. --

/** The tables that WOFF2 names by number. */
const KNOWN = ['cmap', 'head', 'hhea', 'hmtx', 'maxp', 'name', 'OS/2', 'post', 'cvt ', 'fpgm', 'glyf', 'loca', 'prep', 'CFF ', 'VORG', 'EBDT', 'EBLC', 'gasp', 'hdmx', 'kern', 'LTSH', 'PCLT', 'VDMX', 'vhea', 'vmtx', 'BASE', 'GDEF', 'GPOS', 'GSUB', 'EBSC', 'JSTF', 'MATH', 'CBDT', 'CBLC', 'COLR', 'CPAL', 'SVG ', 'sbix', 'acnt', 'avar', 'bdat', 'bloc', 'bsln', 'cvar', 'fdsc', 'feat', 'fmtx', 'fvar', 'gvar', 'hsty', 'just', 'lcar', 'mort', 'morx', 'opbd', 'prop', 'trak', 'Zapf', 'Silf', 'Glat', 'Gloc', 'Feat', 'Sill']
const OTHER = 63
// The outlines are packed as they are, which WOFF2 calls the third way.
const AS_IT_IS = 3
// The last two steps of packing save a tenth and take thirty times as long.
const PACKED_WELL = 9
const PACKING = { params: { [constants.BROTLI_PARAM_MODE]: constants.BROTLI_MODE_FONT, [constants.BROTLI_PARAM_QUALITY]: PACKED_WELL } }

function base128(value: number): number[] {
  const bytes = [value & 0x7f]
  for (let left = value >>> 7; left; left >>>= 7) bytes.unshift((left & 0x7f) | 0x80)
  return bytes
}
const fours = (n: number) => (n + 3) & ~3

/** The tables of a font in one piece, and the file around them once they are packed. */
function inWoff2(font: Buffer): { readonly content: Buffer; readonly file: (packed: Buffer) => Buffer } {
  const count = font.readUInt16BE(4)
  const tables = Array.from({ length: count }, (_, i) => {
    const at = 12 + i * 16, tag = font.toString('latin1', at, at + 4), from = font.readUInt32BE(at + 8)
    return { tag, data: font.subarray(from, from + font.readUInt32BE(at + 12)) }
  }).sort((a, b) => (a.tag < b.tag ? -1 : 1))
  // The table of glyph places follows the glyphs.
  const loca = tables.findIndex(t => t.tag === 'loca')
  if (loca >= 0) { const [table] = tables.splice(loca, 1); tables.splice(tables.findIndex(t => t.tag === 'glyf') + 1, 0, table!) }
  const listed = tables.flatMap(({ tag, data }) => {
    const known = KNOWN.indexOf(tag), way = tag === 'glyf' || tag === 'loca' ? AS_IT_IS : 0
    return [((known < 0 ? OTHER : known) | (way << 6)), ...(known < 0 ? [...Buffer.from(tag, 'latin1')] : []), ...base128(data.length)]
  })
  return { content: Buffer.concat(tables.map(t => t.data)), file: packed => {
    const HEADER = 48, size = fours(HEADER + listed.length + packed.length), out = Buffer.alloc(size)
    out.write('wOF2', 0, 'latin1')
    font.copy(out, 4, 0, 4)
    out.writeUInt32BE(size, 8); out.writeUInt16BE(count, 12)
    out.writeUInt32BE(12 + 16 * count + tables.reduce((n, t) => n + fours(t.data.length), 0), 16)
    out.writeUInt32BE(packed.length, 20); out.writeUInt16BE(1, 24)
    out.set(listed, HEADER); packed.copy(out, HEADER + listed.length)
    return out
  } }
}

export function toWoff2(font: Buffer): Buffer {
  const { content, file } = inWoff2(font)
  return file(brotliCompressSync(content, PACKING))
}

/** The same while this program does other things: a whole font with Hangul takes seconds. */
export async function toWoff2Aside(font: Buffer): Promise<Buffer> {
  const { content, file } = inWoff2(font)
  return file(await promisify(brotliCompress)(content, PACKING))
}
