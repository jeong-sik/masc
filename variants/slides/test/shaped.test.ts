// Which boxes stay shapes that somebody can go on with, and what is said of the others.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Property } from '../src/carry/slides/read.ts'
import { type Drawn, groundOf } from '../src/carry/slides/shapes.ts'
import { laidOut, type Made } from './laid-out.ts'

type Style = Partial<Readonly<Record<Property, string>>>
const SHEET = { x: 0, y: 0, width: 600, height: 400 }, INK = 'rgb(17, 17, 17)', PAPER: Style = { 'background-color': 'rgb(255, 255, 255)' }, SOFT = 'rgba(0, 0, 0, 0.3) 0px 8px 24px 0px'
const SIDES = ['top', 'right', 'bottom', 'left'] as const, CORNERS = ['top-left', 'top-right', 'bottom-right', 'bottom-left'] as const
const bordered = (width: string, look: string, colour: string): Style => Object.fromEntries(SIDES.flatMap(side => [[`border-${side}-width`, width], [`border-${side}-style`, look], [`border-${side}-color`, colour]]))
const cornered = (round: string): Style => Object.fromEntries(CORNERS.map(corner => [`border-${corner}-radius`, round]))
const box = (id: string, place: Made['box'], style: Style, inside: Made['inside'] = []): Made => ({ name: 'div', attributes: { id }, ...(place && { box: place }), style, inside })

/** What each of these elements has by itself, and what is said of it. */
function drawn(inside: readonly Made[], ...ids: readonly string[]): { readonly told: readonly string[]; readonly all: readonly (readonly Drawn[])[] } {
  const told: string[] = [], read = laidOut({ name: 'html', box: [0, 0, 600, 400], context: true, inside: [{ name: 'body', box: [0, 0, 600, 400], inside }] }), elements = [read.root]
  for (const one of elements) elements.push(...one.inside)
  return { all: ids.map(id => groundOf(elements.find(one => one.attribute('id') === id)!, read, SHEET, odd => { if (!told.includes(odd)) told.push(odd) })), told }
}
const kindsOf = (all: readonly Drawn[]) => all.map(one => (one.kind === 'picture' ? `picture of its ${one.part}` : one.kind))

test('a card is one shape, with its line, its corners and its shadow', () => {
  const { all: [card = []], told } = drawn([box('card', [40, 40, 200, 100], { ...PAPER, ...bordered('2px', 'solid', INK), ...cornered('12px'), 'box-shadow': SOFT })], 'card'), [one] = card
  assert.deepEqual(kindsOf(card), ['shape'])
  assert.ok(one?.kind === 'shape')
  assert.deepEqual(one.fill, { kind: 'plain', paint: { colour: 'FFFFFF', alpha: 1 } })
  assert.deepEqual(one.line, { width: 2, look: 'solid', paint: { colour: '111111', alpha: 1 } })
  assert.deepEqual(one.shade, { right: 0, down: 8, blur: 24, grown: 0, paint: { colour: '000000', alpha: 0.3 } })
  // A line lies half on either side of its outline.
  assert.deepEqual(one.area.box, { x: 41, y: 41, width: 198, height: 98 })
  assert.deepEqual(told, ['softened'])
})

test('what no shape can show is a picture of that alone, and it is said', () => {
  const glass = { 'background-color': 'rgba(255, 255, 255, 0.5)', 'box-shadow': SOFT }, two = { ...PAPER, 'box-shadow': `${SOFT}, rgba(200, 0, 0, 0.3) 0px 2px 6px 0px` }
  const { all, told } = drawn([box('glass', [20, 20, 100, 60], glass), box('two', [140, 20, 100, 60], two), box('sunk', [260, 20, 100, 60], { ...PAPER, 'box-shadow': `${SOFT} inset` })], 'glass', 'two', 'sunk')
  assert.deepEqual(all.map(kindsOf), [['picture of its shadow', 'shape'], ['picture of its shadow', 'shape'], ['shape', 'picture of its inner']])
  assert.deepEqual(told, ['shadow'])
  const frames = drawn([box('groove', [20, 120, 100, 60], { ...PAPER, ...bordered('6px', 'groove', INK) }), box('gaps', [140, 120, 100, 60], { ...bordered('6px', 'dashed', INK), ...cornered('3px') }), box('spots', [260, 120, 100, 60], { 'background-image': 'radial-gradient(rgb(1, 2, 3), rgb(4, 5, 6))' })], 'groove', 'gaps', 'spots')
  assert.deepEqual(frames.all.map(kindsOf), [['picture of its ground'], ['picture of its ground'], ['picture of its ground']])
  assert.deepEqual(frames.told, ['ground'])
})

test('nothing stands out of a box that hides it, but for what is placed in another one', () => {
  const inner = (id: string, style: Style = {}) => box(id, [180, 60, 80, 80], { ...PAPER, ...style })
  const { all: [flows = [], placed = [], gone = []] } = drawn([box('window', [100, 40, 120, 60], { 'overflow-x': 'hidden', 'overflow-y': 'hidden' }, [inner('flows'), inner('placed', { position: 'absolute' }), box('gone', [240, 40, 40, 40], PAPER)])], 'flows', 'placed', 'gone')
  assert.deepEqual([...flows, ...placed].map(one => one.kind === 'shape' && one.area.box), [{ x: 180, y: 60, width: 40, height: 40 }, { x: 180, y: 60, width: 80, height: 80 }])
  assert.deepEqual(gone, [])
})

test('what is half clear as a whole shows no ground through its border', () => {
  const { all: [card = []] } = drawn([box('group', [0, 0, 600, 400], { opacity: '0.5' }, [box('card', [40, 40, 100, 60], { ...PAPER, ...bordered('10px', 'solid', INK), opacity: '0.5' })])], 'card')
  assert.deepEqual(card.map(one => one.kind === 'shape' && [one.area.box.width, one.fill?.kind === 'plain' ? one.fill.paint.alpha : undefined, one.line?.paint.alpha]), [[80, 0.25, undefined], [90, undefined, 0.25]])
})
