// The sheet of a part that a site takes alone. Every rule here gives a number to
// what it finds, and the page tells who has which.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { componentsOf, scopeRootOf } from '../../src/carry/components/part.ts'
import { scopedCss } from '../../src/carry/scope.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { declarations } from '../../src/syntax.ts'
import { browser, drawing } from '../program.ts'

const MARKUP = `<article class="card"><h2>Thursday</h2><p class="x">Rye <a href="a,b">more</a></p><ul class="10"><li>one</li><li class="w-1.5">two</li></ul></article><aside class="card b"><p>Oats</p></aside>`
/** The sheet for a site of the part with these styles. */
function sheetFor(css: string): string {
  const { components } = componentsOf([{ name: 'day-card', html: `<style>${css}</style>${MARKUP}` }], ''), card = components.get('day-card')!
  return scopedCss(card.css, scopeRootOf(card, components)!)
}

const STYLES = [
  '.card { order: 1 } h2 { order: 2 } li { order: 3 }',
  '* { order: 1 }',
  '.night .card { order: 1 } .night > * h2 { order: 2 }',
  '.card + .card { order: 1 }',
  '.x, .b > p, ul > li:first-child { order: 1 }',
  '.card:not(.b) a[href*=","] { order: 1 }',
  '.card::before { content: "a, b"; order: 1 } .card:after { content: ""; order: 2 }',
  ':root { --n: 5 } .card { order: var(--n) }',
  '.\\31 0 { order: 1 } .w-1\\.5 { order: 2 }',
  '.card { order: 1; h2 { order: 2 } .night &.b { order: 3 } }',
  '@media (min-width: 1px) { .card { order: 1 } @supports (order: 1) { h2 { order: 2 } } }',
  // A browser drops the first two here, and the one with a brace too many before it.
  '> h2 { order: 1 } .x, > li { order: 2 } .x { order: 3 } } h2 { order: 4 } li { order: 5 }',
]
/** What these say gives way to any plain rule, or to none, so the site around them says nothing. */
const ALONE = [
  '@keyframes rise { from { order: 1 } } .card { animation: rise 1s paused both }',
  '@layer low, high; @layer high { .card { order: 1 } } @layer low { .card { order: 2 } h2 { order: 3 } }',
  '@scope (.card) { :scope { order: 1 } h2 { order: 2 } }',
]

test('the styles of a part alone hold in that part as in a drawing, and nowhere else', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), page = await eyes.open()
  t.after(() => eyes.close())
  const numbers = (css: string, part: string) => page.run((css: string, part: string) => {
    const site = `<article class="card b"><h2>A site</h2><p class="x">Its <a href="a,b">words</a></p><ul class="10"><li>one</li><li class="w-1.5">two</li></ul></article>`
    document.head.innerHTML = `<style>${css}</style>`
    document.body.innerHTML = `<section class="night">${site}<div>${part}</div>${site}</section>`
    const of = (all: string) => [...document.querySelectorAll(all)].flatMap(e => ['', '::before', '::after'].map(which => getComputedStyle(e, which).order))
    return { inside: of('.night > div :not(day-card)'), around: of('.night > article, .night > article *') }
  }, css, part)
  // A site takes something from every element, as most do, and has the same names for something else. Its styles come after those of the part.
  const RESET = '* { order: 100 }\n', sites = [...STYLES.map(css => ({ css, reset: RESET, own: css.replace(/order: (\d)/g, 'order: 10$1') })), ...ALONE.map(css => ({ css, reset: '', own: '' }))]
  for (const { css, reset, own } of sites) {
    const drawn = await numbers(`${reset}${css}`, MARKUP), site = await numbers(`${reset}${own}`, MARKUP), bare = await numbers(reset, MARKUP)
    assert.notDeepEqual(drawn.inside, bare.inside, css)
    // Where it is an element that stays, and where its outermost elements say whose they are.
    for (const part of [`<day-card>${MARKUP}</day-card>`, MARKUP.replaceAll(' class="card', ' data-part="day-card" class="card')]) assert.deepEqual(await numbers(`${sheetFor(css)}\n${reset}${own}`, part), { inside: drawn.inside, around: site.around }, `${css} in ${part}`)
  }
})

test('a brace or a quote too many in the styles of a part lets none of them out', () => {
  for (const css of ['.card { color: red', '.card { color: red } }', '.card { color: red } } } .b { color: blue }', '.card { color: red } /* and', '/* } */ .card { content: "}"; color: red }', '.card { color: red; content: "a', '@media (min-width: 1px) { .card { color: red }']) {
    const sheet = sheetFor(css), colours = declarations(sheet, 'sheet').filter(d => d.property === 'color')
    assert.deepEqual(colours.map(({ value, within }) => [sheet.slice(value.from, value.to).trim(), within[0]]), [['red', '@scope (day-card, [data-part="day-card"])']], css)
  }
})
