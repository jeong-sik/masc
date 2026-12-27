import assert from 'node:assert/strict'
import { test } from 'node:test'
import { painted } from '../src/carry/slides/order.ts'
import type { Matrix } from '../src/carry/slides/place.ts'
import { type Laid, type Property, type Tree, wayOf } from '../src/carry/slides/read.ts'
import { laidOut, type Made } from './laid-out.ts'

type Style = Partial<Readonly<Record<Property, string>>>
const box = (id: string, style: Style = {}, inside: Made['inside'] = [], context = false): Made => ({ name: 'div', attributes: { id }, style, inside, context })
const page = (...inside: readonly Made[]): Made => ({ name: 'html', context: true, inside: [{ name: 'body', inside }] })
const placed = (z: string, more: Style = {}): Style => ({ position: 'absolute', 'z-index': z, ...more })
const wordsOf = (runs: readonly Laid[]) => runs.flatMap(run => run.pieces.map(p => p.words)).join('')
/** What is painted, from the lowest: a box by its id, and words by themselves. */
const seen = (read: Tree, whole?: (one: Laid) => boolean) => painted(read, whole).flatMap(one => (one.what === 'words' ? [`"${wordsOf(one.runs)}"`] : one.of.attribute('id') ? [one.what === 'ground' ? one.of.attribute('id') : `${one.what} ${one.of.attribute('id')}`] : []))

test('what a page paints later lies above: what is placed below, blocks, what floats, words, and what is placed above', () => {
  const read = laidOut(page(
    box('second', placed('2')),
    box('placed', placed('auto'), [box('higher', placed('3')), 'placed words']),
    box('floats', { float: 'left' }, ['floating words']),
    box('block', {}, ['first words', box('pill', { display: 'inline-block' }, ['pill words']), ' and more']),
    box('late', {}, [box('below', placed('-1'), ['words below'])]),
    box('held', placed('1'), [box('not so high', placed('9'))], true),
  ))
  assert.deepEqual(seen(read), [
    'below', '"words below"', 'block', 'late', 'floats', '"floating words"', 'pill', '"pill words"', '"first words and more"',
    // One without a number lets what is placed in it go among the others, and one with a number does not.
    'placed', '"placed words"', 'held', 'not so high', 'second', 'higher',
  ])
})

test('what stands in a row is painted one after the other, in the order that it is given', () => {
  const read = laidOut(page(box('row', { display: 'flex' }, [box('last', { order: '2' }, ['last words']), box('first', { order: '-1', float: 'left' }, [box('inner', {}, ['inner words'])]), 'bare words', box('lifted', { 'z-index': '1' }, [], true), box('plain', { 'z-index': 'auto' })])))
  assert.deepEqual(seen(read), ['row', 'first', 'inner', '"inner words"', '"bare words"', 'plain', 'last', '"last words"', 'lifted'])
})

test('a line keeps its words together, and a block between two lines parts them', () => {
  const span = (id: string, style: Style, context = false): Made => ({ name: 'span', attributes: { id }, style: { display: 'inline', ...style }, inside: [id], context })
  const read = laidOut(page(box('all', {}, ['one ', span('two', { position: 'relative' }), ' ', span('three', { opacity: '0.6' }, true), box('block', {}, ['four']), 'five ', span('gone', { opacity: '0' }, true), span('hidden', { visibility: 'hidden' }), 'six'])))
  assert.deepEqual(seen(read), ['all', 'block', 'two', 'three', '"one two three"', '"four"', '"five six"'])
  // Below its line, or where it is not to be taken apart, some of it goes by itself.
  const apart = laidOut(page(box('all', {}, ['one ', span('under', { position: 'relative', 'z-index': '-1' }, true), span('soft', {}, true)])))
  assert.deepEqual(seen(apart, one => one.attribute('id') === 'soft'), ['under', '"under"', 'all', '"one "', 'whole soft'])
})

test('nothing is painted that nobody sees, and a page can have its ground from its body', () => {
  const read = laidOut(page(box('gone', { opacity: '0' }, [box('in it', {}, ['never seen'])], true), box('hidden', { visibility: 'hidden' }, [box('shown', { visibility: 'visible' }, ['seen']), 'unseen'])))
  assert.deepEqual(seen(read), ['shown', '"seen"'])
  const body = (lent: boolean) => laidOut({ name: 'html', context: true, inside: [{ name: 'body', attributes: { id: 'body' }, style: { 'background-color': 'rgb(1, 2, 3)' }, inside: ['words'] }] }, [], { lent })
  // What else its body has, such as a border, lies on the page as it does for any other box.
  assert.deepEqual(seen(body(true)), ['page body', 'body', '"words"'])
  assert.deepEqual(seen(body(false)), ['body', '"words"'])
})

test('a drawing shows its words above it, but for those that it keeps', () => {
  const letters = (said: string, style: Style = {}): Made => ({ name: 'text', style, inside: [said] })
  const read = laidOut(page({ name: 'svg', attributes: { id: 'drawing' }, style: { display: 'inline' }, inside: [{ name: 'defs', inside: [letters('kept')] }, { name: 'g', inside: [letters('one'), letters('unseen', { opacity: '0' })] }, letters('two')] }))
  assert.deepEqual(seen(read), ['drawing', 'content drawing', '"one"', '"two"'])
})

test('words are read as they are seen, wherever they stand in the source', () => {
  const at = [0, 0, 10, 10] as const, said = (made: Made) => painted(laidOut(page(made))).flatMap(one => (one.what === 'words' ? [one.runs.flatMap(run => run.pieces.map(p => p.words))] : []))
  // Two lines, of which the first ends where the line of the source does.
  assert.deepEqual(said(box('p', {}, [{ source: '  slow\nbread of the day ', pieces: [[2, 10, at], [13, 10, at]] }])), [['slow bread', 'of the day']])
  assert.deepEqual(said(box('p', { 'text-transform': 'uppercase' }, [{ source: 'groß gebacken', shown: 'GROSS GEBACKEN', pieces: [[0, 5, at], [5, 8, at]] }])), [['GROSS', 'GEBACKEN']])
  // A browser tells of what stands after an element before it tells of its words. A first letter with a style of its own is missing among these, and they are counted without it.
  const beside = (name: string, words: string): Made => ({ name, style: { display: 'inline', content: `"${words}"` }, inside: [words] })
  assert.deepEqual(said(box('p', {}, [beside('::after', '.'), beside('::first-letter', 'S'), { source: 'So slow', shown: 'o slow', pieces: [[0, 1, at], [2, 4, at]] }])), [['S', 'o', 'slow', '.']])
  assert.deepEqual(said(box('p', {}, [beside('::after', '”'), beside('::before', '“'), 'Slow'])), [['“', 'Slow', '”']])
  // Read from the right, the last word stands first on the page.
  assert.deepEqual(said(box('p', { direction: 'rtl' }, [{ source: 'قهوة 24 خبز', pieces: [[7, 4, at], [5, 2, at], [0, 5, at]] }])), [['قهوة ', '24', ' خبز']])
})

test('words of a drawing stand where its letters do, and are as large as they are seen', () => {
  // The drawing is twice as large as it says, and turns its label up. A snapshot has only the room that this takes.
  const letters = [[0, 40, 10], [10, 40, 20], [20, 40, 30], [30, 40, 40], [40, 30, 50], [50, 30, 60]] as const, UP: Matrix = [0, -1, 1, 0, 50, 300]
  const read = laidOut(page({ name: 'svg', inside: [{ name: 'text', inside: ['Slow', { name: 'tspan', style: { display: 'inline', 'font-size': '10px' }, inside: ['24'] }] }, { name: 'use', inside: [{ name: 'text', inside: ['copy'] }] }] }), [], { drawn: [{ nth: 3, zoom: 2, way: UP, letters, askew: false }] })
  const [words, ...others] = painted(read).flatMap(one => (one.what === 'words' ? [one] : []))
  assert.deepEqual(words!.runs.flatMap(run => run.pieces), [{ words: 'Slow', box: { x: 0, y: 0, width: 40, height: 40 }, base: 40 }, { words: '24', box: { x: 40, y: 10, width: 20, height: 20 }, base: 30 }])
  assert.deepEqual([wayOf(words!.of), others.length], [UP, 0])
})

test('what is turned knows from where it was turned', () => {
  const HALF_WAY = 180, round = (n: number) => Math.round(n * 1000) / 1000, angle = (HALF_WAY * Math.PI) / 180, matrix: Matrix = [Math.cos(angle), Math.sin(angle), -Math.sin(angle), Math.cos(angle), 5, 0]
  const read = laidOut({ name: 'html', inside: [{ name: 'body', inside: [{ name: 'div', box: [100, 50, 200, 80], attributes: { id: 'card' }, inside: [{ name: '::before', box: [100, 50, 10, 10] }, 'words'] }, { name: 'div', inside: [] }] }] }, [{ nth: 2, part: '', matrix, around: [200, 80] }, { nth: 3, part: '', around: [0, 0] }])
  const [card, askew] = read.root.inside[0]!.inside, [a, b, c, d, e, f] = card!.turn!, to = (x: number, y: number) => [round(a * x + c * y + e), round(b * x + d * y + f)]
  // It turns around its lower right corner, which goes 5 px to the right with all the rest.
  assert.deepEqual([to(300, 130), to(100, 50)], [[305, 130], [505, 210]])
  assert.ok(card!.inside.every(one => !one.turn && !one.askew))
  assert.ok(askew!.askew && !askew!.turn && !card!.askew)
})
