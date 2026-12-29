import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { families } from '../src/faces.ts'
import { openFetcher, styleOf } from '../src/fetch.ts'
import { openFonts, styleFor, unheldIn, weightFor } from '../src/fonts.ts'
import { lettersOf } from '../src/letters.ts'
import { levelled } from '../src/level.ts'
import { openFont } from '../src/sfnt.ts'
import { wantedBy } from '../src/wanted.ts'
import { letterless } from './letterless.ts'

test('a weight that a family lacks becomes the one that a browser takes', () => {
  // The order of CSS Fonts 4, 5.2: 400 and 500 first try each other.
  assert.deepEqual([300, 400, 500, 600, 900].map(w => weightFor([300, 400, 700], w)), [300, 400, 400, 700, 700])
  assert.deepEqual([400, 200].map(w => weightFor([500, 700], w)), [500, 500])
  assert.equal(weightFor([100, 900], 450), 100)
})

test('the files of a family are told apart by the names Google Fonts gives them', () => {
  const plain = families.get('dongle')!, varies = families.get('fraunces')!
  assert.deepEqual(styleOf('Dongle-Light.ttf', plain), { weight: '300', italic: false })
  assert.deepEqual(styleOf('Lato-Italic.ttf', plain), { weight: '400', italic: true })
  assert.deepEqual(styleOf('static/Fraunces_72pt-SemiBoldItalic.ttf', varies), { weight: '600', italic: true })
  assert.deepEqual(styleOf('Fraunces-Italic-VariableFont_SOFT,WONK,opsz,wght.ttf', varies), { weight: '100 900', italic: true })
  assert.equal(styleOf('README.txt', plain), undefined)
  // What is asked for is written the same way, so that the two can be held against each other.
  assert.deepEqual(styleFor(varies, { weight: 550, italic: true }), { weight: '100 900', italic: true })
  assert.deepEqual(styleFor(plain, { weight: 600, italic: true }), { weight: '700', italic: false })
  // Molle has an italic and nothing else.
  assert.deepEqual(styleFor(families.get('molle')!, { weight: 700, italic: false }), styleOf('Molle-Italic.ttf', families.get('molle')!))
})

test('concurrent weights of the same family are both stored with their licence', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-'))
  try {
    const fonts = openFonts(folder), family = families.get('dongle')!
    const regular = { weight: '400', italic: false }, bold = { weight: '700', italic: false }
    const regularFont = openFont(letterless()), boldFont = openFont(Buffer.concat([letterless(), Buffer.from([1])]))
    const licence = 'fixture licence'
    const results = await Promise.allSettled([
      fonts.add(family, regular, regularFont, licence),
      fonts.add(family, bold, boldFont, licence),
    ])
    for (const result of results) {
      if (result.status === 'rejected') throw result.reason
    }
    assert.deepEqual(await fonts.find(family, regular), regularFont)
    assert.deepEqual(await fonts.find(family, bold), boldFont)
    assert.equal(await readFile(join(folder, 'Dongle.licence.txt'), 'utf8'), licence)
  } finally {
    await rm(folder, { recursive: true, force: true })
  }
})

test('a folder whose index was damaged is filled again', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const fonts = openFonts(folder), family = families.get('dongle')!, style = { weight: '400', italic: false }, data = openFont(letterless())
  // What a machine leaves that went down while it wrote, and what no version of this program wrote.
  for (const index of ['', '{"Dongle":[{"weig', '{"Dongle":7}', '{"Dongle":[null]}', '[]']) {
    await writeFile(join(folder, 'fonts.json'), index)
    assert.equal(await fonts.find(family, style), undefined, index)
    await fonts.add(family, style, data, undefined)
    assert.deepEqual(await fonts.find(family, style), data, index)
  }
})

test('an error page stored under its own digest is replaced once and the next read stays local', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const bad = Buffer.from('<title>Busy</title>'), file = `${createHash('sha256').update(bad).digest('hex')}.ttf`
  const style = { weight: '400', italic: false }, family = families.get('dongle')!
  await writeFile(join(folder, file), bad)
  await writeFile(join(folder, 'fonts.json'), JSON.stringify({ Dongle: [{ ...style, file }] }))
  const fonts = openFonts(folder), wanted = { stacks: [['Dongle']], weights: [400], italic: false, letters: new Set('빵') }
  assert.equal(await fonts.find(family, style), undefined)
  const url = 'https://fonts.gstatic.com/dongle.ttf', replacement = letterless()
  const requests = t.mock.method(globalThis, 'fetch', async (address: string) => address === url
    ? new Response(new Uint8Array(replacement))
    : Response.json({ manifest: { files: [], fileRefs: [{ filename: 'Dongle-Regular.ttf', url }] } }))
  assert.deepEqual(await openFetcher(fonts).bring(wanted), [])
  const again = openFonts(folder)
  assert.deepEqual(await again.find(family, style), openFont(replacement))
  assert.deepEqual(await openFetcher(again).bring(wanted), [])
  assert.equal(requests.mock.callCount(), 2)
})

test('what comes instead of a font is not kept, so that the font itself comes the next time', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const files = { manifest: { files: [], fileRefs: [{ filename: 'Dongle-Regular.ttf', url: 'https://fonts.gstatic.com/dongle.ttf' }] } }
  let sent: Buffer = Buffer.from('<!doctype html><title>Busy</title>')
  t.mock.method(globalThis, 'fetch', async (url: string) => (url.endsWith('.ttf') ? new Response(new Uint8Array(sent)) : Response.json(files)))
  const fetcher = openFetcher(openFonts(folder)), wanted = { stacks: [['Dongle']], weights: [400], italic: false, letters: new Set('빵') }
  assert.deepEqual((await fetcher.bring(wanted)).map(m => m.family), ['Dongle'])
  sent = letterless()
  assert.deepEqual(await fetcher.bring(wanted), [])
})

test('a draft that names fonts without end brings in a few, and the others are told by name', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-')), asked: string[] = []
  t.after(() => rm(folder, { recursive: true, force: true }))
  t.mock.method(globalThis, 'fetch', async (url: string) => { asked.push(new URL(url).searchParams.get('family')!); return new Response('', { status: 503 }) })
  const [title = '', text = '', ...rest] = [...families.values()].slice(0, 100).map(f => f.family)
  const missing = await openFetcher(openFonts(folder)).bring({ stacks: [rest, [title], [text]], weights: [400], italic: false, letters: new Set('빵') })
  assert.ok(asked.length < rest.length)
  // One long list does not take the place of what the others are set in.
  assert.ok(asked.includes(title) && asked.includes(text))
  assert.deepEqual(missing.map(m => m.family).sort(), [title, text, ...rest].sort())
})

test('a family is asked for however a draft writes it, and a word that is no font is not', () => {
  const card = (style: string) => `<h1 style="${style}">{name}</h1>`
  for (const [sources, stacks] of [
    [['<p style="font-family: Gowun\\ Dodum, serif">'], [['Gowun Dodum']]],
    [['<body style="font-family: Dongle"><p>빵</p></body>'], [['Dongle']]],
    [['<table><day-row></day-row></table>', '<tr style="font-family: Dongle"><td>빵</td></tr>'], [['Dongle']]],
    [['<style>:root { --글꼴: "Gowun\\20 Dodum" } p { font-family: var(--글꼴) }</style>'], [['Gowun Dodum']]],
    [['<title-card name="Lemon">', card('font-family: {typeface=Gowun Dodum}, serif')], [['Gowun Dodum']]],
    [['<title-card name="Lemon" typeface="Dongle">', card('font: 700 20px {typeface}, serif')], [['Dongle']]],
  ] as const) assert.deepEqual(wantedBy(sources, new Map()).stacks, stacks, sources.join('\n'))
})

test('an empty list item fetches the font of its Hangul number', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'masc-design-fonts-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const fonts = openFonts(folder), fetcher = openFetcher(fonts)
  const family = families.get('gowun dodum')!, style = { weight: '400', italic: false }
  const url = 'https://fonts.gstatic.com/gowun.ttf', file = letterless()
  const requests = t.mock.method(globalThis, 'fetch', async (address: string) => address === url
    ? new Response(new Uint8Array(file))
    : Response.json({ manifest: { files: [], fileRefs: [{ filename: 'GowunDodum-Regular.ttf', url }] } }))

  const wanted = (html: string) => wantedBy([html], new Map())
  await fetcher.bring(wanted('<p style="font-family: Gowun Dodum"></p>'))
  await fetcher.bring(wanted('<style>.hangul-title { font-family: Gowun Dodum }</style><p></p>'))
  assert.equal(requests.mock.callCount(), 0)
  const numbered = wanted('<ol style="font-family: Gowun Dodum"><li></li></ol>')
  assert.ok(numbered.letters.has('1'))
  assert.ok(!numbered.letters.has('가'))
  const list = wanted('<ol style="font-family: Gowun Dodum; list-style: hangul"><li></li></ol>')
  assert.ok(list.letters.has('가'))
  assert.deepEqual(await fetcher.bring(list), [])
  assert.deepEqual(await fonts.find(family, style), openFont(file))
})

test('letters that no font of a list has are told, and none of them while one of its fonts did not come', () => {
  const used = { stack: ['Pretendard', 'IBM Plex Sans KR', 'sans-serif'], weight: 400, italic: false, letters: '' }
  const cuts = [{ family: 'IBM Plex Sans KR', weight: '400', italic: false, stretch: undefined, level: undefined, data: Buffer.alloc(0) }], unfetched = [{ family: 'Noto Serif KR', why: 'busy' }]
  // Nobody misses a space, a joiner of words or an emoji from the font of a text.
  assert.deepEqual(unheldIn(used, [...'初→\u00a0\u2060\u{1f35e}'], { cuts, unfetched: [] }), [{ first: 'Pretendard', last: 'IBM Plex Sans KR', letters: '初→' }])
  assert.deepEqual(unheldIn(used, ['初'], { cuts, unfetched }), [])
  // A page that brings no font along is set in whatever the machine has, and that is told of its fonts.
  assert.deepEqual(unheldIn(used, ['初'], { cuts: [], unfetched: [] }), [])
})

test('the letters of a sheet are all it can show, not only what it shows at rest', () => {
  const found = lettersOf(['<style>b::after{content:"\\2192"}</style><p title="쪽지">빵&middot;<b hidden>숨</b></p>'])
  for (const letter of '빵·숨쪽지→ Zz~\u00a0…') assert.ok(found.has(letter), letter)
  assert.ok(!found.has('밥'))
  // Written in pieces, and counted by a list.
  const drawn = lettersOf([`<ol style="list-style: hangul"><li>${'밥'.normalize('NFD')}</ol>`])
  for (const letter of '밥가하') assert.ok(drawn.has(letter), letter)
})

test('a levelled face has the usual height, and its middle in the middle of the line', () => {
  const dongle = { hangul: 0.47, capital: 0.415, middle: 0.2 }, { scale, above, below } = levelled(dongle)
  assert.ok(Math.abs(dongle.hangul * scale - 0.86) < 1e-9)
  assert.ok(Math.abs((above - below) / 2 - dongle.middle) < 1e-9)
  // The line is as tall as that of every other face.
  assert.ok(Math.abs((above + below) * scale - 1.2) < 1e-9)
})
