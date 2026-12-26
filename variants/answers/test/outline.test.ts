// What an outline tells of a drawing.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Placed } from '../src/eyes/nodes.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { outline, type Told } from '../src/outline.ts'
import { settle } from '../src/values.ts'
import { drawing, start } from './program.ts'

const TEXT = `foundation a
screen = 390px..1440px
colour
  paper  = #f3ead7
  ink    = #2a1a10
  accent = #b3401a
  veil   = alpha(ink, 8%)
scale
  text.size  = 16px
  title.size = 40px..72px
space
  gap = 24px`
const read = readFoundation(TEXT)
assert.ok(read.ok)
const order = orderOf(needs(read.value))
assert.ok(order.kind === 'ordered')
const values = settle(read.value, order.names)
assert.ok(values.ok)

const PHONE = { width: 390, height: 844, fixed: false, dark: false }, WORDS = 'Three times a day, every day'
const PLAIN: Placed = {
  mark: 'e1', tag: 'p', within: undefined, x: 0, y: 0, w: 300, h: 20, words: WORDS, reads: WORDS, rows: 1, size: 16, weight: 400, family: 'Inter',
  ink: '#2a1a10', outlined: undefined, fill: undefined, behind: undefined, shows: undefined,
}
const PAPER = { page: '#f3ead7', behind: undefined } as const
/** How an element is told, up to its words. */
const told = (text: string, starts: RegExp) => text.split('\n').find(line => starts.test(line))!.split('"')[0]!
/** An element among others that are set in plain ink. */
const one = (is: Partial<Placed>) => {
  const others = [2, 3].map(n => ({ ...PLAIN, mark: `e${n}` }))
  return told(outline({ frame: PHONE, whole: PHONE, facts: PAPER, nodes: [{ ...PLAIN, ...is }, ...others] }, values.value), /^e1 /)
}

test('letters are told by what is seen of them', () => {
  assert.doesNotMatch(one({}), /\bink\b/)
  assert.match(one({ ink: 'gradient' }), /gradient/)
  assert.match(one({ ink: undefined, outlined: '#2a1a10' }), /\bink\b/)
  assert.match(one({ ink: '#ffffff', outlined: '#b3401a' }), /#ffffff.*\baccent\b/)
  assert.match(one({ ink: undefined }), /transparent/)
})

test('a size of letters is told by a name for letters alone', () => {
  assert.match(one({ size: 40 }), /\btitle\.size\b/)
  assert.match(one({ size: 24 }), /\b24px\b/)
})

test('a colour that lets its ground through is told as so much of a name', () => {
  assert.match(one({ fill: '#2a1a100d' }), /\b5%.*\bink\b/)
  assert.match(one({ ink: '#2a1a1099' }), /\b60%.*\bink\b/)
  assert.match(one({ fill: '#00000080' }), /\b50%.*#000000(?![\da-f])/)
  // It has a name of its own.
  assert.match(one({ fill: '#2a1a1014' }), /\bveil\b/)
})

test('what a thing lies on is told wherever it is not what is around it', () => {
  const inside = { mark: 'e2', within: 'e1' }, on = (page: Told['facts'], ...nodes: Partial<Placed>[]) => {
    const text = outline({ frame: PHONE, whole: PHONE, facts: page, nodes: nodes.map(n => ({ ...PLAIN, ...n })) }, values.value)
    return (mark: string) => told(text, new RegExp(`^\\s*${mark} `))
  }
  const section = on(PAPER, { fill: '#2a1a10' }, { ...inside, fill: '#f3ead7' }, { mark: 'e3', fill: '#f3ead7' })
  assert.match(section('e1'), /\bink\b/)
  assert.match(section('e2'), /\bpaper\b/)
  assert.doesNotMatch(section('e3'), /\bpaper\b/)
  const photo = on(PAPER, { fill: '#2a1a10', behind: 'picture' }, { ...inside, fill: '#2a1a10' })
  assert.match(photo('e1'), /\bpicture\b.*\bink\b/)
  assert.match(photo('e2'), /\bink\b/)
  // Nothing on a gradient has the colour of its page.
  assert.match(on({ page: '#f3ead7', behind: 'gradient' }, { fill: '#f3ead7' })('e1'), /\bpaper\b/)
  const veiled = on(PAPER, { fill: '#2a1a1014' }, { ...inside, fill: '#2a1a1014' })
  assert.match(veiled('e2'), /\bveil\b/)
})

test('things are counted that stand beside each other', () => {
  /** The number that is told of what holds these boxes. */
  const holding = (...boxes: readonly (readonly [x: number, y: number])[]) => {
    const nodes = [PLAIN, ...boxes.map(([x, y], i) => ({ ...PLAIN, mark: `e${i + 2}`, within: 'e1', x, y, w: 90, h: 50 }))].map(n => ({ ...n, words: '', reads: '' }))
    return / (\d+) [a-z ]+$/.exec(outline({ frame: PHONE, whole: PHONE, facts: PAPER, nodes }).split('\n').find(line => line.startsWith('e1 '))!)?.[1]
  }
  assert.equal(holding([0, 0], [100, 0], [200, 0]), '3')
  assert.equal(holding([0, 0], [100, 4], [0, 60], [100, 60], [0, 120]), '2')
  assert.equal(holding([0, 0], [0, 60], [0, 120]), undefined)
  // Rows of different lengths are no columns.
  assert.equal(holding([0, 0], [0, 60], [100, 60], [0, 120]), undefined)
})

/** The numbers of the rows that are told, of a list of so many. */
const rows = (many: number, words = (n: number) => `${n}번 빵`) => {
  const says = (text: string) => ({ words: text, reads: text })
  const nodes = [{ ...PLAIN, ...says('') }, ...Array.from({ length: many }, (_, i) => ({ ...PLAIN, mark: `e${i + 2}`, within: 'e1', y: i * 20, ...says(words(i + 1)) }))]
  return outline({ frame: PHONE, whole: PHONE, facts: PAPER, nodes })
}
test('all of a short list is told, and of a long one the beginning and the end', () => {
  const told = (many: number) => [...rows(many).matchAll(/e(\d+)[^"\n]*"(\d+)번 빵"/g)].map(([, mark, n]) => [Number(mark), Number(n)])
  assert.deepEqual(told(8), [1, 2, 3, 4, 5, 6, 7, 8].map(n => [n + 1, n]))
  assert.deepEqual(told(700), [1, 2, 3, 4, 700].map(n => [n + 1, n]))
  assert.match(rows(700), /\b699\b/)
})

test('no letter is cut in half where words are told in short', () => {
  // The sixteenth unit and the fortieth are the first halves of a letter.
  const text = rows(3, n => `${'가'.repeat(14)}${n}${'🍞'.repeat(20)}`)
  assert.match(text, /🍞…/)
  assert.ok(text.isWellFormed())
})

/** Texts with others in their lines, by what somebody reads there and the lines that it takes. */
const READ: readonly (readonly [html: string, reads: string, lines: number])[] = [
  ['정산이 늦게<br><b>최대 2분</b><br>끝날 수 있습니다', '정산이 늦게 최대 2분 끝날 수 있습니다', 3],
  ['빵이 <b>세 <i>번</i></b>은 나옵니다', '빵이 세 번은 나옵니다', 1],
  ['<b style="display:inline-block">오늘은</b> <b style="display:inline-block">호밀빵</b> 60개', '오늘은 호밀빵 60개', 1],
  ['물은 H<sub>2</sub>O, <i style="font-size:40px">60</i>개', '물은 H2O, 60개', 1],
  // Neither of these stands in the line.
  ['목요일 <b>호밀빵</b><ul><li>품절</li></ul>', '목요일 호밀빵', 1],
  ['60개<b style="visibility:hidden">남음</b>', '60개', 1],
]
test('a text is told as somebody reads it, over all of its lines', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told: answered, draft, drawn } = await start(t)
  await hello()
  const { frames: [frame] } = await answered({ ask: 'draw', draft: await draft(READ.map(([html]) => `<div>${html}</div>`).join('')), frames: ['390'], brief: '' })
  const all = [...(await drawn.get(frame!.outline))!.toString('utf8').matchAll(/^e\d+ div [^"\n]*"([^"\n]*)"(?: in (\d+) )?/gm)]
  assert.deepEqual(all.map(([, reads, lines = 1]) => [reads, Number(lines)]), READ.map(([, reads, lines]) => [reads, lines]))
})

/** Styles that a browser writes down in its own way, by the words that are set in them. */
const STYLES: readonly (readonly [words: string, style: string, is: RegExp])[] = [
  ['Slow', 'color:transparent;background:linear-gradient(90deg,var(--accent),var(--ink));background-clip:text', /gradient/],
  ['Bread', 'color:transparent;-webkit-text-stroke:1px var(--accent)', /\baccent\b/],
  ['Rye', 'background:rgba(42,26,16,.05)', /\b5%.*\bink\b/],
  ['Oats', 'background:color-mix(in oklab, var(--accent) 60%, transparent)', /\b60%.*\baccent\b/],
  ['Salt', 'background:#fff', /#ffffff/],
  // Both come out at 40px.
  ['Flour', 'font-size:20px;zoom:2', /\btitle\.size\b/],
  ['Water', 'font-size:160px;scale:.5;transform:rotate(9deg) scale(.5)', /\btitle\.size\b/],
]

test('what a browser draws is told in the names of the foundation', { ...drawing, timeout: 300_000 }, async t => {
  const { hello, told: answered, draft, drawn } = await start(t)
  await hello()
  const page = `<style>.a{background:color-mix(in srgb,var(--accent) 80%,black)}.b{color:tomato}body{background:linear-gradient(#fff,#ddd)}</style><p>${WORDS}</p>${STYLES.map(([words, style]) => `<p style="${style}">${words}</p>`).join('')}`, foundation = await answered({ ask: 'read', text: TEXT })
  const { frames: [frame], notes } = await answered({ ask: 'draw', draft: { ...await draft(page), foundation, order: order.names }, frames: ['390'], brief: '' })
  const text = (await drawn.get(frame!.outline))!.toString('utf8')
  assert.match(told(text, /^on /), /gradient/)
  for (const [words, style, is] of STYLES) assert.match(told(text, new RegExp(`"${words}"`)), is, style)
  // A mixture with a named colour follows its name, and is not black.
  assert.deepEqual(['tomato', 'black'].map(colour => notes.some(note => note.includes(colour))), [true, false])
})
