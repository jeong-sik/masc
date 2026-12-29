// What is measured beside what was asked for: other widths, and empty places.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { below, between, turnsIn } from '../src/between.ts'
import { endOf, largestRoom } from '../src/eyes/room.ts'
import { nameOf, readFrame } from '../src/frames.ts'
import { decided } from './decided.ts'
import { drawing, start } from './program.ts'

test('a condition of the screen tells after which width the page changes, and one of a container does not', () => {
  assert.deepEqual(turnsIn(['@media (min-width: 900px)', '@media (width >= 900px)', '@media (width < 900px)', '@media (900px > width)']), [899])
  assert.deepEqual(turnsIn(['@media (max-width: 40em)', '@media (width <= 640px)', '@media (width > 640px)']), [640])
  assert.deepEqual(turnsIn(['@media (400px <= width <= 700px) @supports (color: red)']), [399, 700])
  assert.deepEqual(turnsIn(['@media (700px >= width >= 400px)', '@media (400px < width < 700px)']), [399, 400, 699, 700])
  assert.deepEqual(turnsIn(['@media (400px <= width < 700px)']), [399, 699])
  assert.deepEqual(turnsIn(['@media (700px >= width > 400px)']), [400, 700])
  // Reversed range comparisons map each operator direction to a single turn (never both sides).
  for (const [query, expected] of [
    ['@media (900px > width)', [899]],
    ['@media (900px <= width)', [899]],
    ['@media (900px < width)', [900]],
    ['@media (900px >= width)', [900]],
  ] as const) assert.deepEqual(turnsIn([query]), expected, query)
  assert.deepEqual(turnsIn(['@container (min-width: 500px)', '@container card (width >= 600px)', '@container (400px <= inline-size <= 700px)', '@container style(--min-width: 500px)']), [])
  assert.deepEqual(turnsIn(['@media (min-width: 900px) @container card (width >= 600px)']), [899])
  assert.deepEqual(turnsIn(['@media (prefers-color-scheme: dark)', '@media (min-height: 700px)', '@media (min-device-width: 500px)', '@media (device-width >= 500px)', '']), [])
})

test('a page is measured where it changes and at the narrowest of its screens, and a poster only as it is', () => {
  const { values } = decided('foundation a\nscreen = 360px..1440px')
  const at = (asked: string, ...conditions: string[]) => between(asked.split(',').map(f => readFrame(f)!), conditions, values).map(nameOf)
  assert.deepEqual(at('390,1440', '@media (min-width: 900px)'), ['360', '900', '899'])
  // A box of its own width takes the place of no screen, however many of them there are.
  assert.deepEqual(at('390,1440', ...[420, 480, 560, 640].map(px => `@container (min-width: ${px}px)`), '@media (min-width: 900px)'), ['360', '900', '899'])
  assert.deepEqual(at('390 dark', '@media (min-width: 900px)'), ['360 dark'])
  assert.deepEqual(at('360,1440', '@media (min-width: 1440px)', '@media (max-width: 300px)'), ['1439'])
  assert.deepEqual(at('1080x1350', '@media (min-width: 900px)'), [])
})

test('what is below the narrowest screen is told of a page that was seen on no phone, and never of a poster', () => {
  const at = (seen: string, ...conditions: string[]) => below(seen.split(',').map(f => readFrame(f)!), conditions)
  assert.deepEqual(at('1440,1280', '@media (max-width: 700px)', '@media (min-width: 1300px)', '@container (max-width: 300px)', '@media (width >= 900px) @container (max-width: 400px)'), { narrowest: 1280, turns: [700, 899] })
  assert.deepEqual(at('700,1080x1350', '@media (max-width: 700px)'), { narrowest: 700, turns: [] })
  assert.equal(at('1440,699', '@media (max-width: 400px)'), undefined)
  assert.equal(at('1080x1350', '@media (max-width: 700px)'), undefined)
})

test('the largest empty place is found beside things and between them, and none that is too narrow or too low', () => {
  const width = 64, height = 48, data = new Uint8Array(width * height * 3).fill(9)
  const paint = (x: number, y: number, w: number, h: number) => { for (let j = y; j < y + h; j++) for (let i = x; i < x + w; i++) data[(j * width + i) * 3] = 200 + (i % 3) }
  paint(0, 0, 64, 9)
  paint(0, 9, 20, 39)
  paint(40, 40, 1, 1)
  const largest = (wide: number, high: number) => largestRoom({ width, height, channels: 3, data }, { width: wide, height: high })
  assert.deepEqual(largest(1, 1), { x: 24, y: 16, width: 40, height: 24 })
  assert.deepEqual(largest(1, 25), { x: 24, y: 16, width: 16, height: 32 })
  assert.equal(largest(41, 1), undefined)
})

test('the sides of something in the middle are its margins, and beside something at one side the other is empty but for as much as both have', () => {
  const width = 64, height = 48, around = (from: number, to: number) => {
    const data = new Uint8Array(width * height * 3).fill(9)
    for (let y = 0; y < height; y++) for (let x = from; x < to; x++) data[(y * width + x) * 3] = 200 + (x % 3)
    return largestRoom({ width, height, channels: 3, data }, { width: 1, height: 1 })
  }
  assert.equal(around(23, 40), undefined)
  assert.deepEqual(around(8, 24), { x: 24, y: 0, width: 32, height: 48 })
  assert.deepEqual(around(40, 56), { x: 8, y: 0, width: 32, height: 48 })
  assert.deepEqual(around(0, 40), { x: 40, y: 0, width: 24, height: 48 })
})

test('a page ends early where the screen below its last thing is empty, and not where that is the margin of what stands in the middle', () => {
  const width = 16, SCREEN = 90, FOOT = 60, ends = (things: readonly (readonly [from: number, to: number])[], height = SCREEN) => {
    // The ground below is another than the one above.
    const data = new Uint8Array(width * height * 3).fill(9).fill(70, width * FOOT * 3)
    for (const [from, to] of things) for (let y = from; y < to; y++) for (let x = 4; x < 9; x++) data[(y * width + x) * 3] = 200
    return endOf({ width, height, channels: 3, data }, SCREEN, 13)
  }
  assert.equal(ends([[5, 65]]), 65)
  assert.equal(ends([[5, 80]]), undefined)
  assert.equal(ends([[20, 65]]), undefined)
  assert.equal(ends([[2, 6], [26, 65]]), undefined)
  // What does not show can make a page longer than its screen.
  assert.equal(ends([[5, 65]], 120), 65)
  assert.equal(ends([[5, 100]], 120), undefined)
})

test('a page that breaks only where nobody looked is told so', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const page = '<style>@media (min-width:900px){.row{display:flex} .row p{flex:none;width:400px}}</style><div class="row"><p>하나</p><p>둘</p><p>셋째 줄에는 긴 말이 들어 있습니다</p></div>'
  const { bounds, frames, notes } = await told({ ask: 'draw', draft: await draft(page), frames: ['390', '1440'], brief: '' })
  assert.deepEqual(frames.map(f => f.frame), ['390', '1440'])
  assert.ok(notes.some(n => /measured without a picture too: 899, 900/.test(n)), notes.join('\n'))
  assert.ok(bounds.some(b => b.readings.some(r => r.say?.startsWith('900: '))), JSON.stringify(bounds.map(b => b.readings.map(r => r.say))))
})

test('fonts are told of the width that was asked for, and not of those that were only measured', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  // The narrowest of its screens is measured after the one that is asked for.
  const page = await draft('<style>p{font-family:serif}@media (max-width:700px){p{font-family:Nowhere,serif}}</style><p>빵</p>'), foundation = await told({ ask: 'read', text: 'foundation a\nscreen = 360px..1440px' })
  const notes = async (frame: string) => (await told({ ask: 'draw', draft: { ...page, foundation, order: ['screen'] }, frames: [frame], brief: '' })).notes, tells = (all: readonly string[], what: string) => all.some(note => note.includes(what))
  const wide = await notes('1440')
  assert.ok(tells(wide, 'measured without a picture too: 360'), wide.join('\n'))
  // Between quotes it is a font that some words asked for. What the styles name without them is told at every width.
  assert.ok(!tells(wide, '"Nowhere"'), wide.join('\n'))
  assert.ok(tells(await notes('390'), '"Nowhere"'))
})

test('a page that was seen on no phone is told so once, unless a reason stands behind its screens', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, draft } = await start(t)
  await hello()
  const page = await draft('<style>@media (max-width:700px){p{color:navy}}</style><p>당번</p>')
  const notesWith = async (screen: string, ...frames: string[]) => {
    const foundation = await told({ ask: 'read', text: `foundation a\nscreen = ${screen}` }), { notes } = await told({ ask: 'draw', draft: { ...page, foundation, order: ['screen'] }, frames, brief: '' })
    return notes.filter(note => note.includes('on a phone'))
  }
  // The narrowest of its screens is measured too.
  const [note = '', ...more] = await notesWith('1280px..1440px', '1360', '1440')
  assert.ok(/\b700px.*\b1280px/.test(note), note)
  assert.deepEqual(more, [])
  assert.deepEqual(await notesWith('1280px..1440px because 당번은 책상 앞에서만 본다', '1440'), [])
  assert.deepEqual(await notesWith('360px..1440px', '1440'), [])
})
