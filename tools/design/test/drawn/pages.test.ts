// A shop of four pages, drawn by the program that the add-on runs.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { drawing, start } from '../program.ts'

const SHOP = `<style>body { margin: 0 } main { padding: 24px } main a { display: block } footer { counter-reset: page var(--page-number) } footer::after { content: counter(page) }</style>
<header><a href="home.html">Corner shop</a></header>
<main data-page="home"><h1>Soup from eleven</h1><a href="menu.html">See the menu</a></main>
<main data-page="menu"><style>main p { margin: 8px }</style><h1>Menu</h1> <p>Rice soup</p> <a href="order.html">Order</a></main>
<main data-page="order"><h1>How many bowls?</h1><form action="thanks.html"><label>Bowls <input type="number"></label> <button>Order</button></form></main>
<main data-page="thanks"><h1>Number 14</h1><p>Eight minutes or so</p><a href="way.html">How to find us</a></main>
<footer>Page </footer>`

test('pages are drawn beside each other and each by itself, and a point among them is one on its page', { ...drawing, timeout: 300_000 }, async t => {
  const { ask, told, draft: draftOf, hello } = await start(t)
  await hello()
  const draft = await draftOf(SHOP), { frames, lacking } = await told({ ask: 'draw', draft, frames: ['390', '1440'], brief: '' }), pages = ['home', 'menu', 'order', 'thanks']
  assert.deepEqual(frames.map(f => [f.frame, f.page]), [['390', undefined], ['1440', undefined], ...pages.flatMap(page => [[`${page} 390`, page], [`${page} 1440`, page]])])
  // Nobody wrote the page that the last link leads to.
  assert.equal(lacking.length, 1, lacking.join('\n'))
  assert.match(lacking[0]!, /way\.html.*\bthanks:e4\b/)
  const [all] = frames, found = new Set<string>()
  for (let y = 0; y < all!.height; y += 40) for (let x = 0; x < all!.width; x += 40) {
    const page = /^(.+):/.exec((await told({ ask: 'place', facts: all!.facts, x, y })).mark ?? '')?.[1]
    if (page) found.add(page)
  }
  assert.deepEqual([...found], pages)
  // One look is about one page, which its place can name.
  assert.match((await told({ ask: 'look', draft, frame: '390', at: 'menu:e2', scale: 1 })).say.join(), /menu:e2 at menu 390/)
  // A page has its styles in it, and is not called by them.
  assert.match((await told({ ask: 'look', draft, frame: '390', at: 'menu:e1', state: 'hover', scale: 1 })).say.join('\n'), /menu:e1 main "Menu Rice soup Order"/)
  // A selector is asked of one page alone, too.
  for (const page of ['menu', 'thanks']) assert.match((await told({ ask: 'look', draft, frame: `${page} 390`, at: 'p', scale: 1 })).say.join('\n'), new RegExp(`"p" is ${page}:e3`))
  const look = { ask: 'look', draft, frame: '390', scale: 1 } as const
  for (const any of [await ask(look), await ask({ ...look, at: 'p' })]) assert.ok('no' in any && any.no.why === 'no_place')
})

test('pages that nobody saw on a phone are told of in one line', { ...drawing, timeout: 300_000 }, async t => {
  const { told, draft, hello } = await start(t)
  await hello()
  const { notes } = await told({ ask: 'draw', draft: await draft(SHOP), frames: ['1440', 'menu 390'], brief: '' }), [note = '', ...more] = notes.filter(line => line.includes('on a phone'))
  assert.match(note, /\bhome, order and thanks\b/)
  assert.deepEqual(more, [])
})
