import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { MARK } from '../src/expand.ts'
import { pagesIn } from '../src/pages.ts'
import { pageOf } from '../src/tree.ts'
import { idsIn } from './ids.ts'

const PARTS = [
  { name: 'dish-row', html: '<style>.dish { display: flex }</style><li class="dish">{name} <b>{price}</b></li>' },
  { name: 'order-view', html: '<style>h2 { color: red }</style><main id="{id}"><h2>주문</h2><slot></slot></main>' },
]
const made = (html: string, page?: string) => compose({ html, lang: 'ko', css: ':root{--ink:#111}', parts: PARTS, assets: new Map(), page })
/** A drawing without what stands in it for whoever reads it. */
const bare = (drawn: string) => drawn.replaceAll(/ data-design-\w+="[^"]*"/g, '')
/** What stands in the body of the page that leaves. */
const body = (html: string, page?: string) => /<body[^>]*>([^]*)<\/body>/.exec(made(html, page).leaving(''))![1]!

// The third is a part, whose style is for that page alone.
const PAGES: Readonly<Record<string, string>> = {
  home: '<main data-page="home" id="home"><h1 id="name">골목 식당</h1><a id="on" href="menu.html">메뉴 보기</a></main>\n',
  menu: '<main data-page="menu" id="menu"><ul id="dishes"><dish-row name="국밥" price="9,000원"></dish-row></ul></main>\n',
  order: '<order-view data-page="order" id="order"><p id="sum">9,000원</p></order-view>\n',
}
const BEFORE = '<svg hidden=""><symbol id="bowl"></symbol></svg>\n<header id="head">오늘 11시부터</header>\n', AFTER = '<footer id="foot">골목 식당</footer>\n'
/** All pages of a sheet or some of them, in the body or in an element around them. */
const shop = (names: readonly string[], shell = ['', '']) => `<style>main + footer { margin: 8px }</style>${shell[0]}${BEFORE}${names.map(name => PAGES[name]).join('')}${AFTER}${shell[1]}`

test('a page is put together as if the others had never been written', () => {
  for (const shell of [['', ''], ['<div class="app">', '</div>']]) for (const name of Object.keys(PAGES)) {
    const alone = made(shop([name], shell)), one = made(shop(Object.keys(PAGES), shell), name)
    assert.equal(bare(one.drawn), bare(alone.drawn))
    assert.equal(one.leaving(''), alone.leaving(''))
    assert.deepEqual([one.parts.used, one.parts.untaken], [alone.parts.used, []])
  }
})

test('the elements of a page keep the marks that they have in the whole text', () => {
  const html = shop(Object.keys(PAGES)), { markOf } = idsIn(html), seen = new Set<string>()
  for (const name of Object.keys(PAGES)) for (const [tag] of made(html, name).drawn.matchAll(/<[a-z][^>]*>/g)) {
    const id = / id="(\w+)"/.exec(tag)?.[1], mark = new RegExp(` ${MARK}="([^"]*)"`).exec(tag)?.[1]
    if (id && mark) { assert.equal(mark, markOf(id)); seen.add(id) }
  }
  assert.deepEqual([...seen].sort(), ['dishes', 'foot', 'head', 'home', 'menu', 'name', 'on', 'order', 'sum'])
})

test('a sheet that names no page is one page, and leaves as it was written', () => {
  const html = '<main>\n  <h1>골목 식당</h1>\n\n  <!-- data-page="menu" -->\n  <code>data-page="menu"</code>\n</main>\n\n'
  assert.equal(body(html), html)
  // The body and a script can have the attribute for something else.
  assert.deepEqual(pagesIn(pageOf(`<body data-page="shop"><script data-page="app" type="application/json">{}</script>${html}`)), { ok: true, pages: [] })
})

test('without the name of a page all that the text holds stands there', () => {
  const html = `${PAGES['home']}<main data-page="menu">국밥</main>\n`
  assert.equal(body(html), html)
})

test('pages that cannot be told apart are refused, with their places', () => {
  const page = (name: string) => `<section data-page="${name}"></section>`
  const refused = (html: string, ...named: readonly string[]) => { const read = pagesIn(pageOf(html)); assert.ok(!read.ok && named.every(name => read.why.includes(name)), JSON.stringify({ html, named, ...(read.ok ? {} : { why: read.why }) })) }
  // A part, an element and the file of the sheet are called so, and the others name no file.
  for (const name of ['day-menu', 'e12', 'sheet', 'Menu', '메뉴', '1', '']) refused(page('home') + page(name), `"${name}"`, 'e2')
  refused(page('home') + page('menu') + page('home'), 'home', 'e1', 'e3')
  refused('<section data-page="home"><p>아직 닫지 않았다<section data-page="menu">', 'home', 'e1', 'menu', 'e3')
  refused(`<main>${page('home')}</main><main>${page('menu')}</main>`, 'home', 'e2', 'menu', 'e4')
})
