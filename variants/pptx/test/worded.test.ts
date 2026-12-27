import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Beside } from '../src/carry/slides/beside.ts'
import type { Ties } from '../src/carry/slides/deck.ts'
import type { Odd } from '../src/carry/slides/odd.ts'
import { painted } from '../src/carry/slides/order.ts'
import type { Paper } from '../src/carry/slides/paints.ts'
import type { Matrix } from '../src/carry/slides/place.ts'
import type { Property } from '../src/carry/slides/read.ts'
import { textXml } from '../src/carry/slides/text.ts'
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
const UNIT = 6350, POINT = 0.02, SHEET = { x: -1000, y: -1000, width: 3000, height: 3000 }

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
function written(page: Made, turned: Parameters<typeof laidOut>[1] = [], beside: Partial<Beside> = {}) {
  const read = laidOut(page, turned, beside), odd: [Odd, string][] = [], links: string[] = [], tell = (why: Odd, what: string) => { odd.push([why, what]) }
  const ties: Ties = { picture: () => 'none', link: to => `rId${links.push(to)}` }, paper: Paper = { theme, unit: UNIT, lang: 'ko-KR', ties, tell }
  const all = painted(read).flatMap(one => (one.what === 'words' ? textsOf(one, read, SHEET, faces, tell) : []))
  return { odd, links, pictures: all.flatMap(one => (one.kind === 'picture' ? [one.part] : [])), shapes: all.flatMap(one => (one.kind === 'text' ? [one] : [])).map((t, i) => readXml(whole(textXml(t, i + 2, paper)))) }
}

const numbers = (e: Element | undefined, ...names: readonly string[]) => names.map(name => Number(e?.says[name] ?? 0)), one = (e: Element, name: string) => named(e, name)[0]
const runsOf = (e: Element) => named(e, 'a:r').map(r => { const says = one(r, 'a:rPr')!.says; return { words: one(r, 'a:t')!.text, size: Number(says.sz) * POINT, spacing: Number(says.spc ?? 0) * POINT, raised: Number(says.baseline ?? 0) / 100_000, latin: one(r, 'a:latin')!.says.typeface, asian: one(r, 'a:ea')!.says.typeface, says, r } })
/** Reads the lines of a box as LibreOffice sets them: letters have 0.2 em below their baseline, and raised or lowered ones are drawn in 0.58 of their size. The room above a paragraph counts from the second one on. */
function standing(shape: Element) {
  const [x = 0, y = 0] = numbers(one(shape, 'a:off'), 'x', 'y').map(n => n / UNIT), [width = 0] = numbers(one(shape, 'a:ext'), 'cx').map(n => n / UNIT)
  let top = y
  return named(shape, 'a:p').flatMap((p, i) => {
    const [before = 0, lead = 0] = ['a:spcBef', 'a:lnSpc'].map(name => { const room = one(p, name); return room ? Number(one(room, 'a:spcPts')!.says.val) * POINT : 0 }), { algn, marL = '0' } = one(p, 'a:pPr')!.says, lines: Element[][] = [[]]
    for (const e of p.inside) if (e.name === 'a:br') lines.push([]); else if (e.name === 'a:r') lines.at(-1)!.push(e)
    if (i) top += before
    return lines.map(line => {
      const runs = line.flatMap(r => runsOf({ ...p, inside: [r] })), down = Math.max(...runs.map(r => r.size * Math.max(0.2, 0.2 * 0.58 - r.raised)))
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

test('raised and lowered letters stand where the browser put them, and push no line away', () => {
  // Lowered by 4 px, and raised by 8. The last word is raised by 3, but as large as the one beside it.
  const { odd, shapes: [shape] } = written(paragraph({}, text({}, ['H', 0, 100, 14]), text({ 'font-size': '12px' }, ['2', 14, 110, 7]), text({}, ['O and 10', 21, 100, 80]), text({ 'font-size': '10px' }, ['3', 101, 99.5, 6]), text({}, ['loaves', 0, 124, 60]), text({}, [' sold', 60, 121, 40])))
  assert.deepEqual(standing(shape!), [{ words: 'H2O and 103', base: base(100), at: 0 }, { words: 'loaves sold', base: base(124), at: 0 }])
  const tenth = (n: number) => Math.round(n * 10) / 10
  assert.deepEqual(runsOf(shape!).filter(r => r.raised).map(r => [r.words, tenth(r.size * 0.58), tenth(r.size * r.raised)]), [['2', 11.6, -4], ['3', 10, 8]])
  assert.deepEqual(odd, [['raised', 'p.note']])
})

test('what stands behind a tab stands where it stood', () => {
  const { odd, shapes: [shape] } = written(paragraph({}, text({}, ['bake', 40, 100, 45], ['\t', 40, 122, 60], ['four', 100, 122, 40], ['\t', 140, 122, 80], ['loaves', 220, 122, 60])))
  assert.deepEqual(standing(shape!), [{ words: 'bake', base: base(100), at: 40 }, { words: 'four loaves', base: base(122), at: 100 }])
  // A space takes a quarter of an em by itself.
  assert.deepEqual(runsOf(shape!).map(r => [r.words, r.spacing]), [['bake', 0], ['four', 0], [' ', 75], ['loaves', 0]])
  assert.deepEqual(odd, [['gaps', 'p.note']])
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
  const page = paragraph({}, text({}, ['Slow bread', 100, 100, 100])), turned = (matrix: Matrix) => written(page, [{ nth: 2, part: '', matrix, around: [0, 0] }])
  // A quarter of a turn to the left around its corner, and twice as large.
  const [shape] = turned([0, -2, 2, 0, 0, 0]).shapes, [x = 0, y = 0] = numbers(one(shape!, 'a:off'), 'x', 'y'), [wide = 0, tall = 0] = numbers(one(shape!, 'a:ext'), 'cx', 'cy')
  assert.deepEqual([one(shape!, 'a:xfrm')!.says.rot, runsOf(shape!)[0]!.size], ['16200000', 40])
  // The baseline of its first letter is 115 px below the corner, so it is 230 px to the right of it now, and goes up from 200 px above it.
  assert.deepEqual([(x + wide / 2 + tall / 2) / UNIT - 0.2 * 40, (y + tall / 2 + wide / 2) / UNIT].map(Math.round), [230, -200])
  for (const [matrix, why] of [[[2, 0, 0, 1, 0, 0], 'stretched'], [[-1, 0, 0, 1, 0, 0], 'stretched']] as const) assert.deepEqual([turned(matrix).pictures, turned(matrix).odd], [['words'], [[why, 'p.note']]])
  assert.deepEqual(written(paragraph({ 'writing-mode': 'vertical-rl' }, text({}, ['Slow', 0, 0, 20]))).odd, [['downwards', 'p.note']])
  const cut = (width: number) => written(paragraph({ 'text-overflow': 'ellipsis', 'overflow-x': 'hidden' }, text({}, ['Slow bread', 0, 0, width]))).odd
  assert.deepEqual([cut(700), cut(600)], [[['cut', 'p.note']], []])
})

test('words of a drawing are text boxes too, in its size, on its way and in its colour', () => {
  const label = (style: Style, askew = false) => written(paragraph({}, { name: 'svg', style: { display: 'inline' }, inside: [{ name: 'text', attributes: { class: 'tick' }, style: { 'text-anchor': 'middle', fill: 'rgb(204, 34, 0)', 'fill-opacity': '0.5', ...style }, inside: ['Four'] }] }), [], { drawn: [{ nth: 4, zoom: 2, way: [0, -1, 1, 0, 50, 300], letters: [[0, 40, 15], [15, 40, 30], [30, 40, 45], [45, 40, 60]], askew }] })
  const { odd, shapes: [shape] } = label({}), [x = 0, y = 0] = numbers(one(shape!, 'a:off'), 'x', 'y'), [wide = 0, tall = 0] = numbers(one(shape!, 'a:ext'), 'cx', 'cy'), [run] = runsOf(shape!), colour = one(run!.r, 'a:srgbClr')!
  assert.deepEqual([odd, one(shape!, 'a:xfrm')!.says.rot, one(shape!, 'a:pPr')!.says.algn, run!.size, colour.says.val, one(colour, 'a:alpha')!.says.val], [[], '16200000', 'ctr', 40, 'CC2200', '50000'])
  // It goes up from 300 px, with its middle after 30, and its baseline is 40 px to the right of 50.
  assert.deepEqual([(x + wide / 2 + tall / 2) / UNIT - 0.2 * 40, (y + tall / 2) / UNIT].map(Math.round), [90, 270])
  assert.deepEqual([label({ fill: 'url("#dots")' }).odd, label({}, true).odd], [[['patterned', 'text.tick']], [['stretched', 'text.tick']]])
})

test('what a presentation has no word for is told once for what it is about', () => {
  const told = (style: Style, words: string) => written(paragraph({}, text(style, [words, 0, 0, 100]))).odd.map(o => o[0])
  assert.deepEqual([...new Set(told({ 'word-spacing': '4px' }, 'one two'))], ['gaps'])
  assert.deepEqual([...new Set(told({ 'font-variant-numeric': 'tabular-nums' }, '24'))], ['features'])
  assert.deepEqual(written(paragraph({}, text({}, ['Bread 🍞', 0, 0, 100]))).odd, [['unlisted', '🍞']])
  assert.deepEqual(told({}, 'Bread'), [])
})

test('letters are filled with the part of a gradient that shows through them, and can be a line alone', () => {
  const across = 'linear-gradient(90deg, rgb(0, 0, 0), rgb(200, 0, 100))', clear: Style = { '-webkit-text-fill-color': 'rgba(0, 0, 0, 0)' }, heading = (image: string) => written(paragraph({ 'background-image': image, 'background-clip': 'text' }, text(clear, ['Slow bread', 0, 100, 300])))
  // The letters end in the middle of their box, and so does what is seen of its colours.
  const { odd, shapes: [shape] } = heading(across), [run] = runsOf(shape!)
  assert.deepEqual([odd, named(run!.r, 'a:gs').map(gs => [gs.says.pos, one(gs, 'a:srgbClr')!.says.val])], [[['through', 'span']], [['0', '000000'], ['100000', '640032']]])
  assert.deepEqual([heading('radial-gradient(rgb(0, 0, 0), rgb(200, 0, 100))').pictures, heading('radial-gradient(rgb(0, 0, 0), rgb(200, 0, 100))').odd], [['words'], [['patterned', 'p.note']]])
  const { odd: lined, shapes: [outlined] } = written(paragraph({}, text({ ...clear, '-webkit-text-stroke-width': '3px', '-webkit-text-stroke-color': 'rgb(204, 34, 0)' }, ['Slow bread', 0, 100, 300]))), says = one(runsOf(outlined!)[0]!.r, 'a:rPr')!
  assert.deepEqual([lined, says.inside.slice(0, 2).map(e => e.name), one(says, 'a:ln')!.says.w], [[['lined', 'span']], ['a:ln', 'a:noFill'], String(3 * UNIT)])
})

test('a line below words has the colour that the browser draws it in', () => {
  const RED = 'rgb(204, 34, 0)', NONE = 'rgba(0, 0, 0, 0)', under = (style: Style) => {
    const { shapes: [shape] } = written(paragraph({}, { name: 'a', style: { display: 'inline', 'text-decoration-line': 'underline', ...style }, inside: [text(style, ['bread', 0, 100, 50])] })), says = one(runsOf(shape!)[0]!.r, 'a:rPr')!
    return [says.says.u, named(says, 'a:uFill').map(fill => one(fill, 'a:srgbClr')?.says.val)]
  }
  assert.deepEqual([under({}), under({ 'text-decoration-color': RED }), under({ 'text-decoration-color': NONE })], [['sng', []], ['sng', ['CC2200']], [undefined, []]])
  // Where the style leaves it open it is that of the edge of its letters, whatever `color` says.
  assert.deepEqual(under({ '-webkit-text-stroke-width': '1px', '-webkit-text-stroke-color': RED }), ['sng', ['CC2200']])
})

test('words that nobody sees are not written, and those that are cut off or cast a shadow are pictures as far as that goes', () => {
  const lines = text({}, ['first', 0, 100, 60], ['second', 0, 130, 60], ['third', 0, 160, 60]), window = (height: number, top = 90, width = 200): Made => ({ name: 'html', context: true, inside: [{ name: 'body', inside: [{ name: 'div', box: [0, top, width, height], attributes: { class: 'window' }, style: { 'overflow-x': 'hidden', 'overflow-y': 'hidden' }, inside: [lines] }] }] })
  const wordsOf = (page: Made) => { const { shapes, pictures, odd } = written(page); return [shapes.flatMap(shape => standing(shape).map(line => line.words)), pictures, odd] }
  assert.deepEqual(wordsOf(window(65)), [['first', 'second'], [], []])
  // The base of the second line is 55 px below the edge of the window, and its capitals are 14 px tall.
  assert.deepEqual(wordsOf(window(50)), [[], ['words'], [['cut', 'div.window']]])
  // A box of one px, here over the first letter, keeps words for a screen reader.
  assert.deepEqual(wordsOf(window(1, 102, 1)), [[], [], []])
  assert.deepEqual(wordsOf(paragraph({}, text({ '-webkit-text-fill-color': 'rgba(0, 0, 0, 0)' }, ['clear', 0, 100, 60]))), [[], [], []])
  assert.deepEqual(wordsOf(paragraph({}, text({ 'text-shadow': 'rgb(0, 0, 0) 0px 2px 4px' }, ['shaded', 0, 100, 60]))), [['shaded'], ['cast'], [['cast', 'p.note']]])
})

test('a link that is the whole of a text changes nothing about its look, and one among other words is told', () => {
  const link = (href: string, words: Piece): Made => ({ name: 'a', attributes: { href }, style: { display: 'inline' }, inside: [text({}, words)] }), ONE = 'https://slow.example/', here = [link(ONE, ['Slow bread', 0, 0, 100])]
  const all = written(paragraph({}, ...here)), some = written(paragraph({}, text({}, ['See ', 0, 0, 40]), link(ONE, ['bread', 40, 0, 50]))), inside = written(paragraph({}, link('#more', ['More', 0, 0, 50])))
  assert.deepEqual([all.links, all.odd, named(all.shapes[0]!, 'a:rPr').flatMap(r => named(r, 'a:hlinkClick')).length], [[ONE], [], 0])
  assert.deepEqual([some.links, some.odd, runsOf(some.shapes[0]!).map(r => one(r.r, 'a:hlinkClick')?.says['r:id'])], [[ONE], [['linked', 'p.note']], [undefined, 'rId1']])
  assert.deepEqual([inside.links, inside.odd], [[], []])
})
