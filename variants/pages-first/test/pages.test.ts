// Several pages in one text: each by itself, and what stands outside of them on every one.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { MARK } from '../src/expand.ts'
import { flowOf, unreached } from '../src/leads.ts'
import { edit, elements } from '../src/nodes.ts'
import { pagesIn } from '../src/pages.ts'
import { idsIn } from './ids.ts'

const PARTS = [
  { name: 'dish-row', html: '<style>.dish { display: flex }</style><li class="dish">{name} <b>{price}</b></li>' },
  { name: 'order-view', html: '<style>h2 { color: red }</style><main id="{id}"><h2>주문</h2><slot></slot></main>' },
]
// The third is a part, whose style is for that page alone.
const PAGES: Readonly<Record<string, string>> = {
  home: '<main data-page="home" id="home"><h1 id="name">골목 식당</h1><a id="on" href="menu.html">메뉴 보기</a></main>\n',
  menu: '<main data-page="menu" id="menu"><ul id="dishes"><dish-row name="국밥" price="9,000원"></dish-row></ul></main>\n',
  order: '<order-view data-page="order" id="order"><p id="sum">9,000원</p></order-view>\n',
}
const ALL = Object.keys(PAGES)
const BEFORE = '<svg hidden=""><symbol id="bowl"></symbol></svg>\n<header id="head">오늘 11시부터 <a id="to" href="menu.html">메뉴</a></header>\n', AFTER = '<footer id="foot">골목 식당</footer>\n'
/** All pages of a sheet or some of them, in the body or in an element around them. */
const shop = (names: readonly string[], shell = ['', '']) => `<style>main + footer { margin: 8px }</style>${shell[0]}${BEFORE}${names.map(name => PAGES[name]).join('')}${AFTER}${shell[1]}`

const made = (html: string, name?: string, among = ALL) => compose({ html, lang: 'ko', css: ':root{--ink:#111}', parts: PARTS, assets: new Map(), page: name === undefined ? undefined : { name, among } })
/** A drawing without what stands in it for whoever reads it. */
const bare = (drawn: string) => drawn.replaceAll(/ data-design-\w+="[^"]*"/g, '')
/** What stands in the body of the page that leaves. */
const body = (html: string, page?: string) => /<body[^>]*>([^]*)<\/body>/.exec(made(html, page).leaving(''))![1]!

test('a page is put together as if the others had never been written', () => {
  for (const shell of [['', ''], ['<div class="app">', '</div>']]) for (const name of ALL) {
    const alone = made(shop([name], shell), name), one = made(shop(ALL, shell), name)
    assert.equal(bare(one.drawn), bare(alone.drawn))
    assert.equal(one.leaving(''), alone.leaving(''))
    assert.deepEqual([one.parts.used, one.parts.untaken], [alone.parts.used, []])
  }
})

test('what a page is called stands in its head, and among its words nobody reads it', () => {
  const html = '<title>골목 식당</title><main data-page="home"><svg><title>국밥 그릇</title></svg></main><main data-page="menu"><title>메뉴</title><h1>국밥</h1></main>'
  const titles = (page: string) => [...made(html, page).leaving('').matchAll(/<title>([^<]*)/g)].map(([, title]) => title)
  assert.deepEqual([titles('home'), titles('menu')], [['골목 식당', '국밥 그릇'], ['메뉴']])
  assert.equal(body(html, 'menu').trim(), '<main data-page="menu"><h1>국밥</h1></main>')
})

test('a page counts its own elements, and what is on every page has the same mark on each', () => {
  const html = shop(ALL), { markOf } = idsIn(html), seen = new Map<string, Set<string>>()
  for (const name of ALL) for (const [tag] of made(html, name).drawn.matchAll(/<[a-z][^>]*>/g)) {
    const id = / id="(\w+)"/.exec(tag)?.[1], mark = new RegExp(` ${MARK}="([^"]*)"`).exec(tag)?.[1]
    if (id && mark) { assert.equal(mark, markOf(id)); seen.set(id, (seen.get(id) ?? new Set()).add(name)) }
  }
  assert.deepEqual([...seen].filter(([, pages]) => pages.size === ALL.length).map(([id]) => id).sort(), ['foot', 'head', 'to'])
  assert.deepEqual(['head', 'foot', 'home', 'on', 'menu', 'order', 'sum'].map(markOf), ['e2', 'e4', 'home:e1', 'home:e3', 'menu:e1', 'order:e1', 'order:e2'])
})

test('an edit of one page leaves the marks of the others as they were', () => {
  const html = shop(ALL), done = edit(html, PARTS.map(({ name, html: text }) => ({ name, text })), [
    { put: '<p id="new">오늘은 쉽니다</p>', where: 'first', of: 'home' },
    { in: 'menu', old: '국밥', new: '비빔밥' },
    { put: '<main data-page="visit"><h1 id="way">오시는 길</h1></main>\n', where: 'after', of: 'menu' },
    { move: 'home:e3', where: 'last', of: 'visit' },
  ])
  assert.deepEqual(done, { ok: false, edit: 3, why: 'there is no element, page or part visit; the sheet has e1 to e4, home:e1 to home:e3, menu:e1 to menu:e3 and order:e1 to order:e2 and the parts dish-row and order-view' })
  const [first, second, third] = [
    { put: '<p id="new">오늘은 쉽니다</p>', where: 'first', of: 'home' },
    { in: 'menu', old: '국밥', new: '비빔밥' },
    { move: 'home:e3', where: 'last', of: 'menu' },
  ] as const, moved = edit(html, [], [first, second, third])
  assert.ok(moved.ok)
  const { sheet, marks, edited } = moved.value
  assert.deepEqual(marks.filter(([was, is]) => was !== is), [['home:e2', 'home:e3'], ['home:e3', 'menu:e4']])
  assert.deepEqual(edited, ['home:e2', 'menu:e3', 'menu:e4'])
  assert.equal(elements(sheet).find(e => e.mark === 'menu:e4')?.tag, 'a')
})

test('a place that is not there is told with the pages that are', () => {
  const why = (...edits: Parameters<typeof edit>[2]) => { const done = edit(shop(ALL), [], edits); assert.ok(!done.ok); return done.why }
  assert.match(why({ remove: 'menu:e9' }), /menu:e1 to menu:e3$/)
  assert.match(why({ remove: 'pay:e1' }), /e1 to e4.*home:e1.*menu:e1/)
  assert.match(why({ remove: 'menu/e2' }), /menu:e1, menu:e2/)
  assert.match(why({ old: '골목 식당', new: '골목 밥집' }), /more than once, in home:e2 and e4; name its page/)
})

test('a sheet that names no page is one page, and leaves as it was written', () => {
  const html = '<main>\n  <h1>골목 식당</h1>\n\n  <!-- data-page="menu" -->\n  <code>data-page="menu"</code>\n</main>\n\n'
  assert.equal(body(html), html)
  // The body and a script can have the attribute for something else.
  assert.deepEqual(pagesIn(`<body data-page="shop"><script data-page="app" type="application/json">{}</script>${html}`, []), { names: [], lost: [] })
})

test('pages that cannot be told apart are refused, with their places', () => {
  const page = (name: string) => `<section data-page="${name}"></section>`
  const refused = (html: string, ...named: readonly string[]) => assert.throws(() => pagesIn(html, ['day-row']), ({ message }: Error) => named.every(name => message.includes(name)), html)
  // An element, a size and the file of the sheet are called so, and the others name no file.
  for (const name of ['e12', 'slide', 'dark', 'sheet', 'Menu', 'order_done', '메뉴', '1', '']) refused(page('home') + page(name), `"${name}" at e1`)
  refused(page('home') + page('day-row'), 'day-row:e1', 'part')
  refused(page('home') + page('menu') + page('home'), 'home:e1', 'home:e2')
  refused(`<main>${page('home')}</main><main>${page('menu')}</main>`, 'home:e1', 'menu:e1')
  // An end tag does nothing past some elements, and others go on in what follows. The one to close is named.
  refused('<section data-page="home"><p>아직 닫지 않았다<section data-page="menu">', '<section> at home:e1', 'menu')
  for (const [inner, open] of [['<a href="x">집', 'a'], ['<p><b>집</p>', 'b'], ['<div><table><tr><td>집</div>', 'table'], ['<object>집', 'object']]) refused(`<main data-page="home">${inner}</main>\n<main data-page="menu">국밥</main>`, `<${open}> at home:e`, `</${open}>`, 'menu')
})

test('a page that an open tag swallowed is missed by its name', () => {
  const sheet = (inner: string) => `<main data-page="home">${inner}</main>\n<main data-page="menu"><p>국밥</p></main>\n`
  for (const inner of ['<template><p>집', '<iframe>', '<noscript>집', '<style>.a { color: red }', '<title>집', '<!-- 집', '<textarea>집', '<script>let a', '<p class="a>집</p>']) {
    const { names, lost } = pagesIn(sheet(inner), [])
    assert.deepEqual([names, lost.length, lost[0]?.startsWith('the page menu is not drawn')], [['home'], 1, true], inner)
  }
  // These end by themselves, and nobody has to hear of them. One was put into a comment as a whole.
  for (const inner of ['<div>집', '<ul><li>집', '<button>집', '<svg><path d="M0 0">', '<pre>&lt;main data-page="old"></pre>', '<!-- <section data-page="old">집</section> -->']) assert.deepEqual(pagesIn(sheet(inner), []), { names: ['home', 'menu'], lost: [] }, inner)
})

test('links and forms are followed by the names of files, and one that leads to no page says what to write', () => {
  const page = `<main data-page="menu" id="top"><a id="a" href="menu.html">메뉴</a><a id="b" href="./home.html#today">첫 화면</a><a id="c" href="menu.html#top">위로</a><a id="d" href="#top">위로</a>
    <a id="e" href="pay.html">결제</a><a id="f" href="/home">집</a><a id="g" href="#home">집</a><a id="h" href="/">집</a><a id="i" href="about">소개</a>
    <a id="j" href="menu.pdf">PDF</a><a id="k" href="https://example.com/">지도</a><a id="l" href="tel:+82212345678">전화</a>
    <form id="m" action="home.html?from=menu"><button id="n" formaction="https://example.com/pay">결제</button></form></main>`
  const html = `<main data-page="home">골목 식당</main>${page}`, { idOf } = idsIn(html), { leads, drawn } = made(html, 'menu', ['home', 'menu'])
  assert.deepEqual(leads.map(lead => [idOf(lead.at), 'page' in lead ? lead.page : lead.instead]), [
    ['a', 'menu'], ['b', 'home'], ['c', 'menu'],
    ['e', 'there are home and menu'], ['f', 'write home.html'], ['g', 'write home.html'], ['h', 'write home.html'], ['i', 'there are home and menu'],
    ['m', 'home'], ['n', 'a form can lead to home and menu'],
  ])
  // A site says so of the link to the page that is open.
  assert.deepEqual([...drawn.matchAll(/<a id="(\w)"[^>]* aria-current="page"/g)].map(([, id]) => id), ['a'])
})

test('a page that no way leads to is known, and in a talk there is no way at all', () => {
  const lead = (from: string, page: string) => ({ at: from && `${from}:e1`, by: 'link', address: `${page}.html`, page }) as const
  const flow = flowOf(['home', 'menu', 'order', 'old'], [lead('home', 'menu'), lead('home', 'home'), lead('home', 'menu'), lead('menu', 'order'), lead('old', 'home')])
  assert.deepEqual([...flow], [['home', ['menu']], ['menu', ['order']], ['order', []], ['old', ['home']]])
  assert.deepEqual(unreached(flow), ['old'])
  // What stands outside of the pages is on every one, and so is its link.
  assert.deepEqual(unreached(flowOf(['home', 'menu', 'old'], [lead('', 'old')])), ['menu'])
  assert.deepEqual(unreached(flowOf(['cover', 'p1'], [lead('p1', 'p1')])), [])
})
