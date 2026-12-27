import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Dress, facesFor, stackOf } from '../src/carry/slides/typefaces.ts'
import { type Font, openFont } from '../src/sfnt.ts'

interface Made { readonly names: Readonly<Record<number, string>>; readonly letters: string; readonly kinds?: readonly (readonly [weight: number, name: number])[]; readonly typographic?: boolean }
/** A font with nothing in it but what it says of itself. */
function fontWith({ names, letters, kinds, typographic = false }: Made): Font {
  const u16 = (...all: readonly number[]) => Buffer.concat(all.map(n => { const b = Buffer.alloc(2); b.writeUInt16BE(n & 0xffff); return b })), u32 = (...all: readonly number[]) => Buffer.concat(all.map(n => { const b = Buffer.alloc(4); b.writeUInt32BE(n >>> 0); return b }))
  const texts = Object.entries(names).map(([id, name]) => ({ id: Number(id), data: Buffer.from(name, 'utf16le').swap16() })), codes = [...letters].map(l => l.codePointAt(0)!).sort((a, b) => a - b), FIXED = 0x10000
  let from = 0
  const rows = texts.map(({ id, data }) => { const row = u16(3, 1, 0x409, id, data.length, from); from += data.length; return row }), os2 = Buffer.alloc(78), head = Buffer.alloc(54), hhea = Buffer.alloc(36)
  head.writeUInt16BE(1000, 18); hhea.writeInt16BE(900, 4); hhea.writeInt16BE(-300, 6); os2.writeUInt16BE(typographic ? 0x80 : 0x40, 62); os2.writeInt16BE(750, 68); os2.writeInt16BE(-250, 70)
  const tables: Record<string, Buffer> = {
    'OS/2': os2, cmap: Buffer.concat([u16(0, 1, 3, 10), u32(12), u16(12, 0), u32(16 + 12 * codes.length, 0, codes.length, ...codes.flatMap((code, i) => [code, code, i + 1]))]), head, hhea, name: Buffer.concat([u16(0, rows.length, 6 + 12 * rows.length), ...rows, ...texts.map(t => t.data)]),
    ...(kinds ? { fvar: Buffer.concat([u16(1, 0, 16, 2, 1, 20, kinds.length, 8), Buffer.from('wght'), u32(100 * FIXED, 100 * FIXED, 900 * FIXED), u16(0, 0), ...kinds.map(([weight, name]) => Buffer.concat([u16(name, 0), u32(weight * FIXED)]))]) } : {}),
  }
  let at = 12 + 16 * Object.keys(tables).length
  const list = Object.entries(tables).map(([name, data]) => { const row = Buffer.concat([Buffer.from(name), u32(0, at, data.length)]); at += data.length; return row })
  return openFont(Buffer.concat([u32(FIXED), u16(list.length, 0, 0, 0), ...list, ...Object.values(tables)]))
}

const LATIN = 'aH -', KOREAN = `${LATIN}가빵`, VARIES: Made = { names: { 1: 'Noto Sans KR Thin', 2: 'Regular', 16: 'Noto Sans KR', 256: 'Thin', 257: 'Regular', 258: 'Medium', 259: 'Bold' }, letters: KOREAN, kinds: [[100, 256], [400, 257], [500, 258], [700, 259]] }
const FOLDER: Readonly<Record<string, Made>> = {
  'Nanum Gothic 700': { names: { 1: 'NanumGothic', 2: 'Bold' }, letters: KOREAN }, 'IBM Plex Sans KR 600': { names: { 1: 'IBM Plex Sans KR SemiBold', 2: 'Regular', 16: 'IBM Plex Sans KR', 17: 'SemiBold' }, letters: KOREAN, typographic: true },
  'Noto Sans KR 100 900': VARIES, 'Fraunces 100 900': { names: { 1: 'Fraunces' }, letters: LATIN },
}
const fonts = { find: async ({ family }: { readonly family: string }, { weight }: { readonly weight: string }) => { const made = FOLDER[`${family} ${weight}`]; return made && fontWith(made) } }
/** The machine has one font beside those that the engine brings along, and that has no Hangul. */
const draws = (family: string, letter: string) => family === 'Georgia' && LATIN.includes(letter)
const dress = (list: string, weight = 400): Dress => ({ stack: stackOf(list), weight, italic: false })
async function named(list: string, weight: number, letter: string) {
  const face = (await facesFor([dress(list, weight)], fonts, draws))(dress(list, weight), letter)
  return face && [face.typeface, face.bold, ...face.odd]
}

test('a font is called by the names in its own file, with a name of its own for every weight but two', async () => {
  assert.deepEqual(await named('Nanum Gothic', 700, '빵'), ['NanumGothic', true])
  assert.deepEqual(await named('"IBM Plex Sans KR", sans-serif', 600, '빵'), ['IBM Plex Sans KR SemiBold', false])
  assert.deepEqual(await Promise.all([400, 500, 700].map(weight => named('Noto Sans KR', weight, '빵'))), [['Noto Sans KR', false], ['Noto Sans KR Medium', false], ['Noto Sans KR', true]])
  // No list of fonts has a name for this one.
  assert.deepEqual(await named('Noto Sans KR', 430, '빵'), ['Noto Sans KR', false, 'weight'])
})

test('a letter is drawn by the first font of its list that has it, and by the machine where none has', async () => {
  const list = 'Fraunces, "Noto Sans KR", serif'
  assert.deepEqual([(await named(list, 400, 'a'))?.[0], (await named(list, 400, '가'))?.[0], await named(list, 400, '🍞')], ['Fraunces', 'Noto Sans KR', undefined])
  assert.deepEqual([await named('Georgia, serif', 400, 'a'), await named('Georgia, serif', 400, '가')], [['Georgia', false], ['Batang', false, 'unnamed']])
  // Nobody has the first of these here, so it drew nothing.
  assert.deepEqual([(await named('Pretendard, "Noto Sans KR"', 400, '가'))?.[0], await named('Pretendard, system-ui, sans-serif', 700, 'a')], ['Noto Sans KR', ['Arial', true, 'unnamed']])
})

test('a line has the height that the font asks for', async () => {
  const heights = async (list: string, weight: number) => { const { up, down } = (await facesFor([dress(list, weight)], fonts, draws))(dress(list, weight), '가')!; return [up, down] }
  assert.deepEqual([await heights('Nanum Gothic', 700), await heights('IBM Plex Sans KR', 600)], [[0.9, 0.3], [0.75, 0.25]])
})
