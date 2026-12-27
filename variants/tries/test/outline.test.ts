// What an outline tells of a drawing.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Hex } from '../src/colour.ts'
import type { Placed } from '../src/eyes/nodes.ts'
import { outline, type Told } from '../src/outline.ts'
import { decided } from './decided.ts'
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
const { values } = decided(TEXT)

const PHONE = { width: 390, height: 844, fixed: false, dark: false }, WORDS = 'Three times a day, every day'
const PLAIN: Placed = {
  mark: 'e1', tag: 'p', within: undefined, x: 0, y: 0, w: 300, h: 20, words: WORDS, reads: WORDS, rows: 1, size: 16, weight: 400, family: 'Inter',
  ink: '#2a1a10', outlined: undefined, fill: undefined, behind: undefined, shows: undefined,
}
const PAPER = { page: '#f3ead7', behind: undefined, height: PHONE.height } as const, SEEN = { frame: PHONE, facts: PAPER, worn: { rules: [], dresses: [], looks: {}, text: '', shared: [] }, carried: [] }
/** How an element is told, up to its words. */
const told = (text: string, starts: RegExp) => text.split('\n').find(line => starts.test(line))!.split('"')[0]!
/** An element among others that are set in plain ink. */
const one = (is: Partial<Placed>, { carried = [] as readonly string[], names = values } = {}) => {
  const others = [2, 3].map(n => ({ ...PLAIN, mark: `e${n}` }))
  return told(outline({ ...SEEN, carried, nodes: [{ ...PLAIN, ...is }, ...others] }, names), /^e1 /)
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

/** Two names for one colour, and four for another. */
const MANY = decided('foundation a\ncolour\n  soot = #000000\n  coal = #000000\n  clay = #b3401a\n  rust = #b3401a\n  brick = #b3401a\n  ember = #b3401a').values
test('a value that has several names is told by them, up to three', () => {
  const names = (ink: Hex) => { const line = one({ ink }, { names: MANY }); return [...MANY.keys()].filter(name => line.includes(name)) }
  assert.deepEqual(names('#000000'), ['soot', 'coal'])
  assert.deepEqual(names('#b3401a'), ['clay', 'rust', 'brick'])
})

/** Weights that words ask a family for, and all that are told of them: the one that the font has comes last. */
const WEIGHTS: readonly (readonly [family: string, words: string, asked: number, told: readonly number[]])[] = [
  ['Do Hyeon', '빵 60개 →', 500, [500, 400]],
  // It has 300, 500 and 700.
  ['Sunflower', '빵', 400, [400, 500]],
  // It has all from 300 to 800.
  ['Asta Sans', '빵', 650, [650]],
  ['Asta Sans', '빵', 900, [900, 800]],
  ['Abril Fatface', 'Bread', 700, [700, 400]],
  // It has neither Hangul nor Kanji, and the font that draws them can have this weight.
  ['Abril Fatface', '빵', 700, [700]],
  ['Abril Fatface', '東京', 700, [700]],
]
test('a weight that a font does not have is told with the one that was drawn', () => {
  const weights = (text: string) => [...text.matchAll(/\b\d00\b|\b650\b/g)].map(Number)
  for (const [family, words, weight, told] of WEIGHTS) {
    assert.deepEqual(weights(one({ family, words, reads: words, weight }, { carried: [family.toLowerCase()] })), told, `${family} ${weight}`)
    // Whatever draws the words of a font that is not there may have it.
    if (weight !== PLAIN.weight) assert.deepEqual(weights(one({ family, words, reads: words, weight })), [weight], family)
  }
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
    const text = outline({ ...SEEN, facts: page, nodes: nodes.map(n => ({ ...PLAIN, ...n })) }, values)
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
  assert.match(on({ ...PAPER, behind: 'gradient' }, { fill: '#f3ead7' })('e1'), /\bpaper\b/)
  const veiled = on(PAPER, { fill: '#2a1a1014' }, { ...inside, fill: '#2a1a1014' })
  assert.match(veiled('e2'), /\bveil\b/)
})

test('a page is told as long as it is, also where a picture has no room for all of it', () => {
  const first = (height: number) => outline({ ...SEEN, facts: { ...PAPER, height }, nodes: [PLAIN] }).split('\n')[0]!
  assert.match(first(20_000), /\b20000px/)
  // One that is shorter than its screen fills that.
  assert.match(first(300), new RegExp(`\\b${PHONE.height}px`))
})

test('things are counted that stand beside each other', () => {
  /** The number that is told of what holds these boxes. */
  const holding = (...boxes: readonly (readonly [x: number, y: number])[]) => {
    const nodes = [PLAIN, ...boxes.map(([x, y], i) => ({ ...PLAIN, mark: `e${i + 2}`, within: 'e1', x, y, w: 90, h: 50 }))].map(n => ({ ...n, words: '', reads: '' }))
    return / (\d+) [a-z ]+$/.exec(outline({ ...SEEN, nodes }).split('\n').find(line => line.startsWith('e1 '))!)?.[1]
  }
  assert.equal(holding([0, 0], [100, 0], [200, 0]), '3')
  assert.equal(holding([0, 0], [100, 4], [0, 60], [100, 60], [0, 120]), '2')
  assert.equal(holding([0, 0], [0, 60], [0, 120]), undefined)
  // Rows of different lengths are no columns.
  assert.equal(holding([0, 0], [0, 60], [100, 60], [0, 120]), undefined)
})

/** How deep each element stands in the outline. */
const depths = (text: string) => [...text.matchAll(/^( *)(e\d+) /gm)].map(([, before, mark]) => [mark, before!.length / 2])
test('what stands in something without a box is told inside what is around that', () => {
  const held = (mark: string, within?: string): Placed => ({ ...PLAIN, mark, within }), bare = (within: string) => ({ dress: 0, attributes: {}, bare: { tag: 'div', within, words: '' } })
  // The second holds the third, and that one the fourth.
  const text = outline({ ...SEEN, nodes: [held('e1'), held('e4', 'e3'), held('e5', 'e4'), held('e6', 'e1')], worn: { ...SEEN.worn, dresses: [{ style: {}, rules: [] }], looks: { e2: bare('e1'), e3: bare('e2') } } })
  assert.deepEqual(depths(text), [['e1', 0], ['e4', 1], ['e5', 2], ['e6', 1]])
})

/** The numbers of the rows that are told, of a list of so many. */
const rows = (many: number, words = (n: number) => `${n}번 빵`) => {
  const says = (text: string) => ({ words: text, reads: text })
  const nodes = [{ ...PLAIN, ...says('') }, ...Array.from({ length: many }, (_, i) => ({ ...PLAIN, mark: `e${i + 2}`, within: 'e1', y: i * 20, ...says(words(i + 1)) }))]
  return outline({ ...SEEN, nodes })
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

test('a page is told as it was laid out', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told: answered, draft, drawn } = await start(t)
  await hello()
  const page = '<main><div style="display:contents"><ul style="display:contents"><li>호밀빵</li></ul></div><p style="position:absolute;left:78px;width:234px">60개</p></main>'
  const { frames } = await answered({ ask: 'draw', draft: await draft(page), frames: ['390', '390x700'], brief: '' }), [screen, poster] = await Promise.all(frames.map(async f => (await drawn.get(f.outline))!.toString('utf8')))
  for (const text of [screen!, poster!]) assert.deepEqual(depths(text), [['e1', 0], ['e4', 1], ['e5', 1]])
  // A screen can have any width, and a poster has its own.
  assert.match(screen!, /^ *e5 .*\bx20-80%/m)
  assert.match(poster!, /^ *e5 .*\bx78-312 /m)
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
  const { frames: [frame], notes } = await answered({ ask: 'draw', draft: { ...await draft(page), foundation, order: [...values.keys()] }, frames: ['390'], brief: '' })
  const text = (await drawn.get(frame!.outline))!.toString('utf8')
  assert.match(told(text, /^on /), /gradient/)
  for (const [words, style, is] of STYLES) assert.match(told(text, new RegExp(`"${words}"`)), is, style)
  // A mixture with a named colour follows its name, and is not black.
  assert.deepEqual(['tomato', 'black'].map(colour => notes.some(note => note.includes(colour))), [true, false])
  // Words are as large as a title here, but their styles do not name it.
  const idle = notes.find(note => note.includes('title.size')) ?? ''
  assert.deepEqual(['veil', 'gap', 'accent', 'paper', 'text.size'].map(name => idle.includes(name)), [true, true, false, false, false])
})

/** Every value in it has two names. */
const TWINS = `foundation b
colour
  paper  = #f3ead7
  cotton = #f3ead7
  ink    = #2a1a10
  soot   = #2a1a10
  rust   = #b3401a
  accent = #b3401a
type
  text.face  = "Inter"
  title.face = "Inter"
scale
  text.size = 16px
  note.size = 16px`
/** What is told of words by names, where the styles of a page say which of the two they use. */
const USES: readonly (readonly [words: string, html: string, names: readonly string[]])[] = [
  ['Rye', '<p class="rye">Rye</p>', ['soot']],
  ['Oats', '<section style="color:var(--accent)"><p>Oats</p></section>', ['accent']],
  // The page has a property of its own between the two.
  ['Salt', '<section style="--behind:var(--rust)"><p class="salt">Salt</p></section>', ['rust']],
  ['Flour', '<p style="font:700 var(--note-size)/1.5 var(--title-face)">Flour</p>', ['title.face', 'note.size']],
  // Written out, it is either of them.
  ['Yeast', '<p style="color:#b3401a">Yeast</p>', ['rust', 'accent']],
  ['Water', '<p>Water</p>', []],
]
test('of two names with one value the one that the styles use is told', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told: answered, draft, drawn } = await start(t), order = [...decided(TWINS).values.keys()]
  await hello()
  const styles = '.rye{color:var(--soot)}.rye:hover{color:var(--ink)}@media (width > 2000px){.rye{color:var(--ink)}}.salt{background:var(--behind)}'
  const page = `<style>${styles}</style><p>${WORDS}</p>${USES.map(([, html]) => html).join('')}`, foundation = await answered({ ask: 'read', text: TWINS })
  const { frames: [frame] } = await answered({ ask: 'draw', draft: { ...await draft(page), foundation, order }, frames: ['390'], brief: '' })
  const text = (await drawn.get(frame!.outline))!.toString('utf8'), names = (line: RegExp) => order.filter(name => told(text, line).includes(name))
  for (const [words, html, is] of USES) assert.deepEqual(names(new RegExp(`"${words}"`)), is, html)
  // The page itself, and most of its words, by the styles that a foundation brings.
  assert.deepEqual(names(/^on /), ['paper', 'ink', 'text.face', 'text.size'])
})
