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
  '@media (min-width: 1px) { body { order: 1 } @supports (order: 1) { h1 { order: 2 } } } @media (max-width: 1px) { p { order: 3 } }',
  '.list { order: 1; h1 { order: 2 } .night & { order: 3 } & > p { order: 4 } @media (min-width: 1px) { li { order: 5 } } }',
  '@keyframes rise { from { order: 1 } } h1 { animation: rise 1s paused both }',
  // A browser drops the first two of these.
  '> h1 { order: 1 } .x, > li { order: 2 } .y { order: 3 } /* and } */ li { order: 4 }',
]
/** What a site says of every element, and of what has the names of the design. */
const OWN = '*, ::before, ::after { order: 100 } h1, main h1, main article h1 { order: 101 } p { order: 102 } body, html { order: 103 }'

test('the page of a design wears in a site what it was drawn in, and nothing of the site', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), page = await eyes.open()
  t.after(() => eyes.close())
  type Shown = { readonly page: readonly string[]; readonly held: readonly string[]; readonly around: readonly string[] }
  const shown = (css: string, stands?: string): Promise<Shown> => page.run((css: string, held: string, stands: string) => {
    const root = document.documentElement, { body } = document, isDrawn = stands === ''
    root.lang = isDrawn ? 'ko' : 'de'
    root.className = isDrawn ? 'day' : ''
    body.className = isDrawn ? 'night' : ''
    document.head.innerHTML = `<style>${css}</style>`
    body.innerHTML = isDrawn ? held : `<main><article><h1>A site</h1><p class="x">Its words</p></article><div id="root">${stands}</div><p class="y">More</p></main>`
    const of = (all: readonly Element[]) => all.flatMap(e => ['', '::before', '::after'].map(which => getComputedStyle(e, which).order)), box = document.querySelector('#root > *') ?? body
    return { page: of(isDrawn ? [root, body] : [box]), held: of([...box.querySelectorAll('*')]), around: of([root, body, ...document.querySelectorAll('main, article, article *, #root, #root + p')]) }
  }, css, HELD, stands ?? '')

  const plain = await shown('')
  for (const css of STYLES) {
    const drawn = await shown(css), { stands, css: sheet } = inSite(css), bare = await shown(OWN, stands)
    assert.notDeepEqual([drawn.page, drawn.held], [plain.page, plain.held], css)
    // Of the two it wears what body says, and what html says where body says nothing.
    const both = drawn.page.slice(3).map((of, i) => (of === '0' ? drawn.page[i] : of))
    for (const all of [`${sheet}${OWN}`, `${OWN}${sheet}`]) assert.deepEqual(await shown(all, stands), { page: both, held: drawn.held, around: bare.around }, `${css}\n\nin a site comes from\n\n${sheet}`)
  }
  // Whoever builds the site can still say how one thing there looks.
  const { stands, css } = inSite('h1 { order: 1 }'), mine = '.mine { order: 50 }'
  for (const all of [`${mine}${css}`, `${css}${mine}`]) assert.deepEqual((await shown(all, stands)).held.filter(of => of !== '0'), ['50', '1'])
})

test('what goes into a site is as large as it was drawn, whatever size html has there', () => {
  const sizes = (css: string) => { const { css: sheet, lost } = inSite(css); return [declarations(sheet, 'sheet').filter(({ property }) => property === 'padding' || property === 'gap').map(({ value }) => sheet.slice(value.from, value.to).trim()).filter(one => one !== 'revert'), lost] }
  assert.deepEqual(sizes('h1 { padding: 1.5rem -.5rem } p { gap: calc(100% - 2rem) }'), [['24px -8px', 'calc(100% - 32px)'], []])
  assert.deepEqual(sizes('html { font-size: 62.5% } h1 { padding: 1.6rem }'), [['16px'], []])
  assert.deepEqual(sizes('html, body { font: 15px/1.4 serif } h1 { padding: 2rem }'), [['30px'], []])
  // It is not one size, so it cannot be a number of pixels.
  assert.deepEqual(sizes('@media (min-width: 40rem) { html { font-size: 18px } } h1 { padding: 1rem }'), [['1rem'], ['rem']])
  assert.match(inSite('@media (min-width: 40rem) { h1 { padding: 1rem } }').css, /@media \(min-width: 40rem\) \{\n& h1 \{ padding: 16px \}/)
})

test('what one element cannot be in the place of two is told', () => {
  const lost = (css: string) => inSite(css).lost
  assert.deepEqual(lost('html { height: 100%; margin: 0 } body { margin: 0 auto; min-height: 100vh; overflow-wrap: anywhere } h1 { margin: 20px; overflow: hidden }'), [])
  assert.deepEqual(lost('body { margin: 24px; max-width: 70ch } html { overflow-x: hidden }'), ['margin of body', 'max-width of body', 'overflow-x of html'])
  assert.deepEqual(lost('@layer base { h1 { color: red } }'), ['@layer base'])
  assert.deepEqual(lost('h1 { body.night & { color: red } }'), ['body.night &'])
})
