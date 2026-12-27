import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Ties } from '../src/carry/slides/deck.ts'
import type { Odd } from '../src/carry/slides/odd.ts'
import { painted } from '../src/carry/slides/order.ts'
import type { Property } from '../src/carry/slides/read.ts'
import { type Paper, textXml } from '../src/carry/slides/text.ts'
import { coloursOf, type Theme } from '../src/carry/slides/theme.ts'
import { type Face, type Faces, isAsian } from '../src/carry/slides/typefaces.ts'
import { textsOf } from '../src/carry/slides/words.ts'
import { whole } from '../src/carry/slides/xml.ts'
import { ABOVE, laidOut, type Made } from './laid-out.ts'
import { type Element, named, readXml } from './opened.ts'

const face = (typeface: string, more: Partial<Face> = {}): Face => ({ typeface, bold: false, italic: false, weight: 400, scale: 1, up: 0.9, down: 0.3, family: typeface, odd: [], ...more })
/** `Plain` has all letters, `Latin` no Hangul, and `Large` is drawn a quarter larger than it says and hangs lower. */
const FACES = { Plain: face('Plain'), Latin: face('Latin', { scale: 1.1, up: 1, down: 0.2 }), Large: face('Large', { scale: 1.25, up: 0.8, down: 0.4 }) }
const faces: Faces = ({ stack, weight }, letter) => { const found = stack.flatMap(name => Object.values(FACES).filter(f => f.typeface === name)).find(f => letter !== '🍞' && (f !== FACES.Latin || !isAsian(letter))); return found && (weight > 500 ? { ...found, bold: true } : found) }

const rooms = new Map([['111111', 1]]), voice = (latin: string, size: number) => ({ faces: { latin, asian: latin }, size })
const theme: Theme = { name: 'slow', ...coloursOf({ ground: 'FFFFFF', words: rooms, shapes: new Map(), links: new Map([['CC2200', 1]]) }, []), named: [], title: voice('Large', 9000), text: voice('Plain', 1000) }
const UNIT = 6350, POINT = 0.02

type Style = Partial<Readonly<Record<Property, string>>>
type Piece = readonly [words: string, x: number, y: number, width: number]
/** A text whose pieces lie where they are said to, each as tall as its letters. */
const text = (style: Style, ...pieces: readonly Piece[]): Made => {
  const source = pieces.map(p => p[0]).join('\n'), size = Number.parseFloat(style['font-size'] ?? '20')
  let from = 0
  return { name: 'span', style: { display: 'inline', ...style }, inside: [{ source, pieces: pieces.map(([words, x, y, width]) => { const at = from; from += words.length + 1; return [at, words.length, [x, y, width, size]] as const }) }] }
}
const paragraph = (style: Style, ...inside: readonly Made[]): Made => ({ name: 'html', context: true, inside: [{ name: 'body', inside: [{ name: 'p', box: [0, 0, 600, 400], attributes: { class: 'note' }, style, inside }] }] })

/** What a page with one text becomes. */
function written(page: Made, turned: Parameters<typeof laidOut>[1] = []) {
  const read = laidOut(page, turned), odd: [Odd, string][] = [], links: string[] = [], tell = (why: Odd, what: string) => { odd.push([why, what]) }
  const ties: Ties = { picture: () => 'none', link: to => `rId${links.push(to)}` }, paper: Paper = { theme, unit: UNIT, lang: 'ko-KR', ties, tell }
  const texts = painted(read).flatMap(one => (one.what === 'words' ? [textsOf(one, read, faces, tell)] : []))
  return { odd, links, frozen: texts.includes('frozen'), shapes: texts.flatMap(t => (t === 'frozen' ? [] : t)).map((t, i) => readXml(whole(textXml(t, i + 2, paper)))) }
}

const numbers = (e: Element | undefined, ...names: readonly string[]) => names.map(name => Number(e?.says[name] ?? 0)), one = (e: Element, name: string) => named(e, name)[0]
const runsOf = (e: Element) => named(e, 'a:r').map(r => { const says = one(r, 'a:rPr')!.says; return { words: one(r, 'a:t')!.text, size: Number(says.sz) * POINT, spacing: Number(says.spc ?? 0) * POINT, latin: one(r, 'a:latin')!.says.typeface, asian: one(r, 'a:ea')!.says.typeface, says, r } })
/** Reads the lines of a box as LibreOffice sets them: a baseline stands above the lower edge of its line as far as its letters hang below it. The room above a paragraph counts from the second one on. */
function standing(shape: Element) {
  const [x = 0, y = 0] = numbers(one(shape, 'a:off'), 'x', 'y').map(n => n / UNIT), [width = 0] = numbers(one(shape, 'a:ext'), 'cx').map(n => n / UNIT), names = new Map<string | undefined, Face>([...Object.values(FACES).map(f => [f.typeface, f] as const), ['+mn-lt', FACES.Plain], ['+mn-ea', FACES.Plain], ['+mj-lt', FACES.Large], ['+mj-ea', FACES.Large]])
  let top = y
  return named(shape, 'a:p').flatMap((p, i) => {
    const [before = 0, lead = 0] = ['a:spcBef', 'a:lnSpc'].map(name => { const room = one(p, name); return room ? Number(one(room, 'a:spcPts')!.says.val) * POINT : 0 }), { algn, marL = '0' } = one(p, 'a:pPr')!.says, lines: Element[][] = [[]]
    for (const e of p.inside) if (e.name === 'a:br') lines.push([]); else if (e.name === 'a:r') lines.at(-1)!.push(e)
    if (i) top += before
    return lines.map(line => {
      const runs = line.flatMap(r => runsOf({ ...p, inside: [r] })), down = Math.max(...runs.flatMap(r => [...r.words].map(letter => names.get(isAsian(letter) ? r.asian : r.latin)!.down * r.size)))
      top += lead
      return { words: runs.map(r => r.words).join(''), base: Math.round((top - down) * 10) / 10, at: Math.round((algn === 'ctr' ? x + width / 2 : algn === 'r' ? x + width : x + Number(marL) / UNIT) * 10) / 10 }
    })
  })
}
const base = (y: number, size = 20) => Math.round((y + ABOVE * size) * 10) / 10

test('every line stands where the browser put it, whether it is near the next one or far from it', () => {
  const lines = (step: number): readonly Piece[] => [['Baked at four', 40, 100, 130], ['and sold', 40, 100 + step, 80], ['until noon', 40, 100 + 2 * step, 95]], seen = (step: number) => lines(step).map(([words, at, y]) => ({ words, base: base(y), at }))
  // The letters need 24 px. What is more than that lies above a line, since programs do not agree on where they put it.
  for (const [step, paragraphs] of [[18, 1], [24, 1], [36, 3]] as const) {
    const { shapes: [shape] } = written(paragraph({}, text({}, ...lines(step))))
    assert.deepEqual(standing(shape!), seen(step))
    assert.equal(named(shape!, 'a:p').length, paragraphs)
  }
  // One that is set apart from those before it begins a paragraph, and so does one that is pushed aside.
  const { shapes: [shape] } = written(paragraph({}, text({}, ['one', 40, 100, 30], ['two', 40, 122, 30], ['three', 40, 160, 50], ['four', 40, 182, 40], ['five', 70, 204, 40])))
  assert.deepEqual(standing(shape!), [['one', 100, 40], ['two', 122, 40], ['three', 160, 40], ['four', 182, 40], ['five', 204, 70]].map(([words, y, at]) => ({ words, base: base(Number(y)), at })))
  assert.deepEqual(named(shape!, 'a:p').map(p => runsOf(p).map(r => r.words)), [['one', 'two'], ['three', 'four'], ['five']])
})

test('a line of several sizes and fonts has one baseline, and each letter the size that it is drawn in', () => {
  const { shapes: [shape] } = written(paragraph({}, text({ 'font-family': 'Latin, Plain' }, ['Slow 느린 bread, 빵', 0, 105, 200]), text({ 'font-size': '40px', 'font-family': 'Large' }, ['24', 200, 90, 60]), text({ 'font-family': 'Large' }, ['next', 0, 160, 60])))
  assert.deepEqual(standing(shape!), [{ words: 'Slow 느린 bread, 빵24', base: base(90, 40), at: 0 }, { words: 'next', base: base(160), at: 0 }])
  // A space and a comma go with the word before them, whatever font they are from.
  assert.deepEqual(runsOf(shape!).map(r => [r.words, r.size, r.latin, r.asian]), [['Slow ', 22, 'Latin', '+mn-ea'], ['느린 ', 20, 'Latin', '+mn-ea'], ['bread, ', 22, 'Latin', '+mn-ea'], ['빵', 20, 'Latin', '+mn-ea'], ['24', 50, '+mj-lt', '+mj-ea'], ['next', 25, '+mj-lt', '+mj-ea']])
})

test('room between two words of a line is kept, and not in the middle of a word', () => {
  const { shapes: [shape] } = written(paragraph({}, text({ 'letter-spacing': '2px' }, ['Baked at ', 0, 100, 90]), text({ 'font-weight': '700' }, ['four', 98, 100, 40]), text({}, [' and', 146, 100, 40], ['five', 192, 100, 40])))
  const runs = runsOf(shape!)
  assert.deepEqual(runs.map(r => [r.words, r.spacing, r.says.b]), [['Baked at', 2, undefined], [' ', 10, undefined], ['four', 0, '1'], [' ', 8, undefined], ['an', 0, undefined], ['d', 6, undefined], ['five', 0, undefined]])
})

test('words keep their side, and a box has room for a font that is a little wider', () => {
  const two = (align: string, first: number, second: number) => standing(written(paragraph({ 'text-align': align }, text({}, ['a longer line', first, 100, 200], ['short', second, 122, 50]))).shapes[0]!).map(l => l.at)
  assert.deepEqual(two('center', 100, 175), [200, 200])
  assert.deepEqual(two('end', 100, 250), [300, 300])
  assert.deepEqual(two('start', 100, 100), [100, 100])
  // Something that floats beside the first line moves its middle.
  assert.deepEqual(two('center', 100, 100), [100, 100])
})

test('a turned text is a turned box, and one that no box can show is told', () => {
  const page = paragraph({}, text({}, ['Slow bread', 100, 100, 100])), turned = (matrix: readonly number[]) => written(page, [{ nth: 2, part: '', matrix, around: [0, 0] }])
  // A quarter of a turn to the left around its corner, and twice as large.
  const [shape] = turned([0, -2, 2, 0, 0, 0]).shapes, [x = 0, y = 0] = numbers(one(shape!, 'a:off'), 'x', 'y'), [wide = 0, tall = 0] = numbers(one(shape!, 'a:ext'), 'cx', 'cy')
  assert.deepEqual([one(shape!, 'a:xfrm')!.says.rot, runsOf(shape!)[0]!.size], ['16200000', 40])
  // The baseline of its first letter is 115 px below the corner, so it is 230 px to the right of it now, and goes up from 200 px above it.
  assert.deepEqual([(x + wide / 2 + tall / 2) / UNIT - 0.3 * 40, (y + tall / 2 + wide / 2) / UNIT].map(Math.round), [230, -200])
  for (const [matrix, why] of [[[2, 0, 0, 1, 0, 0], 'stretched'], [[-1, 0, 0, 1, 0, 0], 'stretched']] as const) assert.deepEqual([turned(matrix).frozen, turned(matrix).odd], [true, [[why, 'p.note']]])
  assert.deepEqual(written(paragraph({ 'writing-mode': 'vertical-rl' }, text({}, ['Slow', 0, 0, 20]))).odd, [['downwards', 'p.note']])
  const cut = (width: number) => written(paragraph({ 'text-overflow': 'ellipsis', 'overflow-x': 'hidden' }, text({}, ['Slow bread', 0, 0, width]))).odd
  assert.deepEqual([cut(700), cut(600)], [[['cut', 'p.note']], []])
})

test('what a presentation has no word for is told once for what it is about', () => {
  const told = (style: Style, words: string) => written(paragraph({}, text(style, [words, 0, 0, 100]))).odd.map(o => o[0])
  assert.deepEqual([...new Set(told({ 'word-spacing': '4px' }, 'one two'))], ['gaps'])
  assert.deepEqual([...new Set(told({ 'font-variant-numeric': 'tabular-nums' }, '24'))], ['features'])
  assert.deepEqual(written(paragraph({}, text({}, ['Bread 🍞', 0, 0, 100]))).odd, [['unlisted', '🍞']])
  assert.deepEqual(told({}, 'Bread'), [])
})

test('a link that is the whole of a text changes nothing about its look, and one among other words is told', () => {
  const link = (href: string, words: Piece): Made => ({ name: 'a', attributes: { href }, style: { display: 'inline' }, inside: [text({}, words)] }), ONE = 'https://slow.example/', here = [link(ONE, ['Slow bread', 0, 0, 100])]
  const all = written(paragraph({}, ...here)), some = written(paragraph({}, text({}, ['See ', 0, 0, 40]), link(ONE, ['bread', 40, 0, 50]))), inside = written(paragraph({}, link('#more', ['More', 0, 0, 50])))
  assert.deepEqual([all.links, all.odd, named(all.shapes[0]!, 'a:rPr').flatMap(r => named(r, 'a:hlinkClick')).length], [[ONE], [], 0])
  assert.deepEqual([some.links, some.odd, runsOf(some.shapes[0]!).map(r => one(r.r, 'a:hlinkClick')?.says['r:id'])], [[ONE], [['linked', 'p.note']], [undefined, 'rId1']])
  assert.deepEqual([inside.links, inside.odd], [[], []])
})
