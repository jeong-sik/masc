// The sheet of a page for a site of React. Every rule here gives a number to
// what it finds, and two pages tell who has which: the one that is drawn, and a
// site where one element stands for its html and its body.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { componentsOf, PAGE } from '../../src/carry/components/part.ts'
import { pageCss } from '../../src/carry/page.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { declarations } from '../../src/syntax.ts'
import { written } from '../../src/tree.ts'
import { browser, drawing } from '../program.ts'

const HELD = '<h1 class="mine">Rye</h1><p class="x">One <b>two</b></p><section class="x list"><h1>In</h1><p class="y">Three</p><p>Four</p><ul><li>a</li><li>b</li></ul></section>'
/** What React makes of the page with these styles, and its sheet. */
function inSite(css: string): { readonly stands: string; readonly css: string; readonly lost: readonly string[] } {
  const { components } = componentsOf([], `<html class="day"><head><style>${css}</style></head><body class="night">${HELD}</body></html>`, { design: 'slow-bread', lang: 'ko' })
  const made = pageCss(components, { design: 'slow-bread', file: 'components/Page.css', faces: [], foundation: undefined, address: () => undefined })!
  return { stands: written(components.get(PAGE)!.tree), css: made.css, lost: made.lost.map(({ what }) => what) }
}

const STYLES = [
  'html { order: 1 }', 'body { order: 1 }', ':root { order: 1 }', 'HTML, Body { order: 1 }', ':is(html, body) { order: 1 }', 'html > * { order: 1 }', '* { order: 1 }', '*, ::before, ::after { order: 1 }',
  'body > h1 { order: 1 } html > body > p { order: 2 } html body .x .y { order: 3 } html > h1 { order: 4 }',
  ':where(html, body) h1 { order: 1 } :is(body, .x) > p { order: 2 } :where(html, .y) b { order: 3 }',
  'body.night .y { order: 1 } .night h1 { order: 2 } html.day li { order: 3 } .day .night b { order: 4 } .night { order: 5 }',
  '* .x { order: 1 } * > h1 { order: 2 } * > * > p { order: 3 } * * * * { order: 4 }',
  ':not(body) > p { order: 1 } :not(html) .y { order: 2 } :not(.night, html) > li { order: 3 }',
  'body::before { content: "a"; order: 1 } h1::after { content: "b"; order: 2 } .night > .x:before { content: "c"; order: 3 }',
  'body > * + * { order: 1 } h1 + p { order: 2 } h1 ~ ul { order: 3 }',
  ':root:not(.y) .x { order: 1 } body:has(.list) h1 { order: 2 } [lang] li { order: 3 } :lang(ko) b { order: 4 } :scope .y { order: 5 }',
  // Of two that find the same, the one that says more of it wins, wherever it stands.
  ':root h1 { order: 1 } body h1 { order: 2 } h1 { order: 3 } html body p { order: 4 } body p { order: 5 } p { order: 6 } :where(body) b { order: 7 } b { order: 8 }',
  // What is said of body wins over what is said of html, wherever it stands and however heavy that is.
  'body { order: 1 } html { order: 2 }', 'body { order: 1 } html.day:root { order: 2 !important }', '* { order: 1 } :root { order: 2 }', 'html { order: 1 } body { order: inherit }', ':root { order: 1 } html { order: 2 }', '.night { order: 1 } html.day { order: 2 } .day { order: 3 }',
  // Where body takes back what was said of it, it has what html has, and html what a browser begins with.
  'body { order: 3 } body { order: inherit } h1 { order: 1 }', 'html { order: 1 } body { order: 2 } @media (min-width: 1px) { body { order: inherit } }', '* { order: 1 } body { order: 2 } .night { order: unset }',
  'html { order: 1 } @supports (order: 1) { :root { order: 2 } } .night { order: 3 } body.night { order: revert !important }', 'html { order: 1 } html { order: inherit } h1 { order: 2 }', 'html { order: 1 !important } html.day { order: 2 }',
  // What stands in body is not body, though both can be anything.
  'body > * { order: 1 } .night > p { order: 2 }', 'body * { order: 1 } .night * b { order: 2 }', '.night > * { order: 1 }', '.night * { order: 1 } body > :not(h1) { order: 2 }', 'html > * > * { order: 1 } html * * b { order: 2 }', '* > :first-child { order: 1 } :not(:last-child) { order: 2 }',
  '@media (min-width: 1px) { body { order: 1 } @supports (order: 1) { h1 { order: 2 } } } @media (max-width: 1px) { p { order: 3 } }',
  '.list { order: 1; h1 { order: 2 } .night & { order: 3 } & > p { order: 4 } @media (min-width: 1px) { li { order: 5 } } }',
  '@keyframes rise { from { order: 1 } } h1 { animation: rise 1s paused both }',
  // A browser drops the first two of these.
  '> h1 { order: 1 } .x, > li { order: 2 } .y { order: 3 } /* and } */ li { order: 4 }',
]
/** What is said of the size of words. In a site they stand in others than in a drawing. */
const SIZES = [
  'h1 { font-size: 1.5em }', 'html { font-size: 100% }', 'html { font-size: 62.5% } body { font-size: 1.6em } h1 { font-size: 2.4rem } b { font-size: 50% }', 'body { font-size: 90% } .day { font-size: 1.5rem } li { font-size: 1.5em }',
  'html { font: 500 1.1em/1.4 serif } .night { font: 120%/150% serif }', ':root { font-size: calc(1em + 2px) } body { font-size: inherit }', '* { font-size: 15px } body { font-size: 2em }', 'html, body { font-size: 1.25em }',
  'html { font-size: 62.5% } body { font: 20px serif } body { font: inherit }', 'html { font-size: 20px } @media (min-width: 1px) { html { font-size: 22px } } body { font-size: 1.5em } .night { font-size: inherit }',
  'html { font: 500 20px/1.4 serif } body { font: 40px serif } .night { font-size: revert-layer }',
]
/** What else words take over from html, where that is a share of their size there, and where body does not take it over. */
const WORDS = [
  ['html { letter-spacing: 0.1em; font-size: 20px } body { font-size: 40px }', { property: 'letter-spacing' }], ['html { font: 120%/150% serif } .night { font-size: 14px }', { property: 'line-height' }],
  ['html { font-size: 40px; text-indent: calc(1em + 2px) } html { all: initial; text-indent: 2em }', { property: 'text-indent' }],
  ['html { font: 500 1.1em/1.4 serif } body { font-size: 40px; letter-spacing: 0.1em } .night { font-size: inherit }', { property: 'letter-spacing' }],
  ['html { color: rgb(200, 0, 0) } body { color: rgb(0, 90, 0) } .night { color: currentcolor }', { property: 'color' }], ['html { color-scheme: dark; color: red; color: inherit }', { property: 'color' }], ['html { color-scheme: dark; color: red; color: revert }', { property: 'color' }], ['html { color: rgb(200, 0, 0) } body { all: initial }', { property: 'color' }],
] as const
/** A name that nobody wears yet can come there later, as that of a theme does, and here `dark` comes to that one. */
const LATER = [['body.dark { order: 1 } body.dark h1 { order: 2 } body.dark > * > b { order: 3 }', { dark: 'body' }], ['html.dark { order: 1 } :root.dark .y { order: 2 } .dark body > p { order: 3 }', { dark: 'html' }],
  ['html { order: 1 } html.dark { order: 2 } body { order: 3 } body { order: inherit }', { dark: 'html' }]] as const
/** What a site says of every element, and of what has the names of the design. */
const OWN = '*, ::before, ::after { order: 100 } h1, main h1, main article h1 { order: 101 } p { order: 102 } body, html { order: 103 }'

test('the page of a design wears in a site what it was drawn in, and nothing of the site', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), page = await eyes.open()
  t.after(() => eyes.close())
  type Shown = { readonly page: readonly string[]; readonly held: readonly string[]; readonly around: readonly string[] }
  const shown = (css: string, { stands = '', property = 'order', dark = '' } = {}): Promise<Shown> => page.run((css: string, held: string, stands: string, property: string, dark: string) => {
    const root = document.documentElement, { body } = document, isDrawn = stands === ''
    root.lang = isDrawn ? 'ko' : 'de'
    root.className = isDrawn ? 'day' : ''
    body.className = isDrawn ? 'night' : ''
    document.head.innerHTML = `<style>${css}</style>`
    body.innerHTML = isDrawn ? held : `<main><article><h1>A site</h1><p class="x">Its words</p></article><div id="root"><i></i>${stands}<i></i></div><p class="y">More</p></main>`
    const of = (all: readonly Element[]) => all.flatMap(e => ['', '::before', '::after'].map(which => getComputedStyle(e, which).getPropertyValue(property))), box = document.querySelector('#root > div') ?? body
    if (dark) (isDrawn && dark === 'html' ? root : box).classList.add('dark')
    return { page: of(isDrawn ? [root, body] : [box]), held: of([...box.querySelectorAll('*')]), around: of([root, body, ...document.querySelectorAll('main, article, article *, #root, #root > i, #root + p')]) }
  }, css, HELD, stands, property, dark)
  /** Of the two it wears what body says, and what html says where body says nothing. */
  const worn = ({ page, held }: Shown) => ({ page: page.slice(3).map((of, i) => (of === '0' ? page[i] : of)), held })

  const plain = await shown('')
  for (const css of STYLES) {
    const drawn = await shown(css), { stands, css: sheet } = inSite(css), { around } = await shown(OWN, { stands })
    assert.notDeepEqual([drawn.page, drawn.held], [plain.page, plain.held], css)
    for (const all of [`${sheet}${OWN}`, `${OWN}${sheet}`]) assert.deepEqual(await shown(all, { stands }), { ...worn(drawn), around }, `${css}\n\nin a site comes from\n\n${sheet}`)
  }
  for (const [css, asked] of [...SIZES.map(css => [css, { property: 'font-size' }] as const), ...WORDS, ...LATER]) {
    const { stands, css: sheet } = inSite(css), { page, held } = await shown(`:root { font-size: 20px } body { font: 18px serif }${sheet}`, { ...asked, stands })
    assert.deepEqual({ page, held }, worn(await shown(css, asked)), `${css}\n\nin a site comes from\n\n${sheet}`)
  }
  // Whoever builds the site can still say how one thing there looks.
  const { stands, css } = inSite('h1 { order: 1 }'), mine = '.mine { order: 50 }'
  for (const all of [`${mine}${css}`, `${css}${mine}`]) assert.deepEqual((await shown(all, { stands })).held.filter(of => of !== '0'), ['50', '1'])
})

test('what sticks to the screen does so in a site as well, also where the page cuts off what is wider', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), page = await eyes.open()
  t.after(() => eyes.close())
  const { stands, css } = inSite('body { overflow-x: hidden } h1 { position: sticky; top: 0; margin: 0 } section { height: 3000px }')
  assert.equal(await page.run((css: string, stands: string) => {
    document.head.innerHTML = `<style>${css}</style>`
    document.body.innerHTML = stands
    scrollTo(0, 500)
    return document.querySelector('.mine')!.getBoundingClientRect().top
  }, css, stands), 0)
})

test('what goes into a site is as large as it was drawn, whatever size html has there', () => {
  const sizes = (css: string) => { const { css: sheet, lost } = inSite(css); return [declarations(sheet, 'sheet').filter(({ property }) => property === 'inset' || property === 'gap').map(({ value }) => sheet.slice(value.from, value.to).trim()), lost] }
  assert.deepEqual(sizes('h1 { inset: 1.5rem -.5rem } p { gap: calc(100% - 2rem) }'), [['24px -8px', 'calc(100% - 32px)'], []])
  assert.deepEqual(sizes('html { font-size: 62.5% } h1 { gap: 1.6rem }'), [['16px'], []])
  assert.deepEqual(sizes('html, body { font: 15px/1.4 serif } h1 { gap: 2rem }'), [['30px'], []])
  // It is not one size, so it cannot be a number of pixels, nor can what html says as a share of it.
  assert.deepEqual(sizes('html { font-size: calc(1vw + 10px); letter-spacing: 0.1em } h1 { gap: 8px }'), [['8px'], ['the size of html']])
  assert.deepEqual(sizes('@media (min-width: 40rem) { html { font-size: 18px } } h1 { gap: 1rem }'), [['1rem'], ['the size of html']])
  assert.match(inSite('@media (min-width: 40rem) { h1 { gap: 1rem } }').css, /@media \(min-width: 40rem\) \{\n& h1 \{ gap: 16px \}/)
})

test('what one element cannot be in the place of two is told', () => {
  const lost = (css: string) => inSite(css).lost
  assert.deepEqual(lost('html { height: 100%; margin: 0 } body { margin: 0 auto; min-height: 100vh; overflow-wrap: anywhere } h1 { margin: 20px; overflow: hidden }'), [])
  assert.deepEqual(lost('body { margin: 24px; max-width: 70ch } html { overflow-x: hidden }'), ['margin of body', 'max-width of body', 'overflow-x of html'])
  // A drawing shows these of both. One that only one of them has is there.
  assert.deepEqual(lost('html, body { padding: 0; background: none } html { padding: 8px; background: #eee; border-top: 1px solid } body { background: #fff }'), ['padding of html', 'background of html'])
  assert.deepEqual(lost('* { padding: 8px } :is(html, body) { opacity: 0.5 } html, body { background: linear-gradient(red, transparent) }'), ['padding of *', 'opacity of :is(html, body)', 'background of html, body'])
  assert.deepEqual(lost('* { padding: 0; border: 0 solid #eee; outline: none } html, body { background: #fff } :focus-visible { outline: 2px solid }'), [])
  assert.deepEqual(lost('html { background: #111 } body { background: linear-gradient(red, transparent) }'), [])
  // The paper around it and its words are not in that scheme.
  assert.deepEqual(lost('body { color-scheme: dark }'), ['color-scheme of body'])
  assert.deepEqual(lost('body { color-scheme: dark; color: white; background: linear-gradient(red, transparent) }'), ['color-scheme of body'])
  assert.deepEqual(lost('html { color-scheme: light dark } * { color-scheme: light dark } .night { color-scheme: dark; color: white; background: black }'), [])
  // It would place all that body holds, each beside the other.
  assert.deepEqual(lost('html { display: flex; justify-content: center } body { display: grid }'), ['display of html', 'justify-content of html'])
  // Only a browser takes one of these out of the other. Where nothing else is said of body it has that by itself.
  assert.deepEqual(lost('html { font: 700 20px/1.4 serif } body { font-weight: 400 } @media print { body { font-weight: inherit } }'), ['font-weight of body'])
  assert.deepEqual(lost('html { font: 700 20px/1.4 serif } body { font-weight: inherit }'), [])
  assert.deepEqual(lost('@layer base { h1 { color: red } }'), ['@layer base'])
  assert.deepEqual(lost('h1 { body.night & { color: red } }'), ['body.night &'])
})
