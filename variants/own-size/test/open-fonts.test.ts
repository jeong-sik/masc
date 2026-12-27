import assert from 'node:assert/strict'
import { mkdtemp, readdir, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { fontsOf } from '../src/carry/fonts.ts'
import { face } from '../src/compose.ts'
import { families, type Family, namesOf } from '../src/faces.ts'
import { openFetcher } from '../src/fetch.ts'
import { digest, type FontStore, openFonts, withCustomFonts } from '../src/fonts.ts'
import { openFont } from '../src/sfnt.ts'
import { decided } from './decided.ts'

/** The least that can be cut down: a number for each letter, and no outlines. */
function lettered(letters: string): Buffer {
  const longs = (...all: number[]) => { const b = Buffer.alloc(all.length * 4); all.forEach((n, i) => b.writeUInt32BE(n, i * 4)); return b }
  const codes = [...letters].map(l => l.codePointAt(0)!).sort((a, b) => a - b), tag = (name: string) => Buffer.from(name, 'latin1').readUInt32BE(0)
  const cmap = longs(1, (3 << 16) | 10, 12, 12 << 16, 16 + codes.length * 12, 0, codes.length, ...codes.flatMap((code, i) => [code, code, i + 1]))
  const maxp = longs(0x5000, (codes.length + 1) << 16), from = 12 + 2 * 16
  return Buffer.concat([longs(0x10000, 2 << 16, 0, tag('cmap'), 0, from, cmap.length, tag('maxp'), 0, from + cmap.length, 6), cmap, maxp])
}

async function folderFor(t: TestContext): Promise<string> {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  return folder
}

const LETTERS = new Set('A가漢'), STYLE = { weight: '45 930', italic: false }, STACK = ['Pretendard Variable', 'Pretendard']
const wanted = (stack: readonly string[]) => ({ stacks: [stack], weights: [400, 700], italic: false, letters: LETTERS })

/** Pretendard as it would stand in the table if this were its file. */
function pinned(font: Buffer, notices: readonly string[]): { readonly family: Family; readonly sent: ReadonlyMap<string, Buffer> } {
  const files = [font, ...notices.map(text => Buffer.from(text))].map((data, i) => ({ data, from: `https://maker.example/${i}`, sha256: digest(data) })), [first, ...rest] = files.map(({ from, sha256 }) => ({ from, sha256 }))
  return { family: { ...families.get('pretendard')!, open: { files: [{ weight: STYLE.weight, ...first! }], licence: rest } }, sent: new Map(files.map(f => [f.from, f.data])) }
}

test('a family that Google Fonts does not serve comes from its maker, is worn by the name that the page has for it, and leaves whole with every notice', async t => {
  const folder = await folderFor(t), notices = ['Whose it is.', 'Whose its Hangul is.'], { family, sent } = pinned(lettered('A가'), notices)
  t.mock.method(families, 'get', (name: string) => (namesOf(family).some(own => own.toLowerCase() === name) ? family : undefined))
  const asked = t.mock.method(globalThis, 'fetch', async (address: string) => new Response(new Uint8Array(sent.get(address)!)))
  assert.deepEqual(await openFetcher(openFonts(folder)).bring(wanted(STACK)), [])
  const fonts = openFonts(folder), once = asked.mock.callCount()
  assert.deepEqual(await openFetcher(fonts).bring(wanted(STACK)), [])
  assert.equal(asked.mock.callCount(), once)

  // It has no letter for 漢, and its second name has none either.
  const { cuts } = await fonts.wear({ stack: STACK, weight: 700, italic: false, letters: [...LETTERS].join('') }, LETTERS, [])
  assert.deepEqual(cuts.map(c => c.family), ['Pretendard Variable'])
  const { values } = decided('foundation a\ntype\n  text.face = "Pretendard Variable", "Pretendard", sans-serif')
  const { files, lost } = await fontsOf(`<style data-from="fonts">${face(cuts[0]!, cuts[0]!.data)}</style>`, 'page.html', values, fonts)
  assert.deepEqual(lost, [])
  const [whole, licence] = files.map(([, data]) => data)
  assert.equal(whole?.toString('latin1', 0, 4), 'wOF2')
  for (const notice of notices) assert.ok(licence?.includes(notice), notice)

  // With another file in the table, the one in the folder is an old one.
  const { family: newer } = pinned(lettered('A가나'), notices)
  assert.deepEqual([await fonts.find(family, STYLE), await fonts.find(newer, STYLE)], [openFont(lettered('A가')), undefined])
})

test('a font that is not the known file, or whose licence is not, is told and nothing of it is kept', async t => {
  const folder = await folderFor(t), font = lettered('A가'), { family, sent } = pinned(font, ['Whose it is.'])
  for (const changed of sent.keys()) {
    t.mock.method(families, 'get', () => family)
    t.mock.method(globalThis, 'fetch', async (address: string) => new Response(new Uint8Array(address === changed ? lettered('B나') : sent.get(address)!)))
    const missing = await openFetcher(openFonts(folder)).bring(wanted(['Pretendard']))
    assert.deepEqual(missing.map(m => m.family), ['Pretendard'], changed)
    assert.match(missing[0]!.why, /maker\.example/)
    assert.deepEqual(await readdir(folder), [], changed)
    t.mock.restoreAll()
  }
})

test('a font that came with the draft draws, also where another name of its family stands before it in the list', async () => {
  const asked: string[] = [], base: FontStore = { wear: async ({ stack }) => { asked.push(...stack); return { cuts: [], unfetched: [], lacking: [] } } }
  const own = withCustomFonts(base, [{ family: 'Pretendard', type: 'font/ttf', data: lettered('A가') }])
  const { cuts } = await own.wear({ stack: [...STACK, 'Noto Sans KR'], weight: 400, italic: false, letters: [...LETTERS].join('') }, LETTERS, [])
  // The next family of the list is still there for 漢, which the font does not have.
  assert.deepEqual([cuts.map(c => c.family), asked], [['Pretendard'], ['Noto Sans KR']])
})

test('words that lean are drawn by the file that leans, also where one that stands has the same weight', async t => {
  const folder = await folderFor(t), upright = lettered('A'), leaning = lettered('AB'), sent = new Map([upright, leaning, Buffer.from('Whose it is.')].map((data, i) => [`https://maker.example/${i}`, data]))
  const [stands, leans, notice] = [...sent].map(([from, data]) => ({ from, sha256: digest(data) }))
  const family: Family = { ...families.get('source serif pro')!, weights: [400], open: { files: [{ weight: '400', ...stands! }, { weight: '400', italic: true, ...leans! }], licence: [notice!] } }
  t.mock.method(families, 'get', () => family)
  t.mock.method(globalThis, 'fetch', async (address: string) => new Response(new Uint8Array(sent.get(address)!)))
  assert.deepEqual(await openFetcher(openFonts(folder)).bring({ stacks: [['Source Serif Pro']], weights: [400], italic: true, letters: new Set('A') }), [])
  const kept = openFonts(folder)
  assert.deepEqual(await Promise.all([false, true].map(italic => kept.find(family, { weight: '400', italic }))), [openFont(upright), openFont(leaning)])
})
