import assert from 'node:assert/strict'
import { test } from 'node:test'
import { edit, type Edit, elements, marked, read } from '../src/nodes.ts'

const page = `<style>
h1{color:var(--ink)}
</style>
<main>
  <h1>느린빵</h1>
  <ul class="days"><li>목<li>금<li>토</ul>
  <p>하루 <b>60</b>개만 굽습니다.<br>연남동</p>
  <img src="asset:loaf.png" alt="빵">
  <svg viewBox="0 0 2 2"><path d="M0 0h1"/></svg>
</main>
`
const markOf = (tag: string, source = page) => elements(source).find(e => e.tag === tag)!.mark
const done = (...edits: Edit[]) => { const r = edit(page, edits); assert.ok(r.ok, JSON.stringify(r)); return r.source }
const refused = (...edits: Edit[]) => { const r = edit(page, edits); assert.ok(!r.ok); return r }

test('elements are counted in the order they are written, and only the drawn copy says so', () => {
  assert.deepEqual(elements(page).map(e => e.tag), ['main', 'h1', 'ul', 'li', 'li', 'li', 'p', 'b', 'img', 'svg'])
  assert.equal(marked(page).replace(/ data-n="[^"]*"/g, ''), page)
  assert.match(marked(page), /<li data-n="e5">금/)
})

test('a change leaves every other letter as it was', () => {
  assert.equal(done({ kind: 'swap', in: markOf('p'), old: '60', new: '48' }), page.replace('60', '48'))
  assert.equal(done({ kind: 'move', mark: markOf('img'), where: 'before', of: markOf('h1') }),
    page.replace('\n  <img src="asset:loaf.png" alt="빵">', '\n  ').replace('  <h1>', '  <img src="asset:loaf.png" alt="빵"><h1>'))
  assert.equal(done({ kind: 'swap', in: undefined, old: 'h1{color:var(--ink)}', new: 'h1{color:var(--accent)}' }), page.replace('--ink', '--accent'))
})

test('later changes still name elements by the marks of the text they started from', () => {
  const [, , , first, second, third] = elements(page).map(e => e.mark) as string[]
  const after = done(
    { kind: 'remove', mark: first! },
    { kind: 'put', html: '<li>일', where: 'after', of: third! },
    { kind: 'swap', in: second, old: '금', new: '금요일' },
    { kind: 'move', mark: markOf('svg'), where: 'first', of: markOf('main') },
    { kind: 'swap', in: markOf('svg'), old: 'M0 0h1', new: 'M0 0h2' },
  )
  assert.match(after, /<ul class="days"><li>금요일<li>토<li>일<\/ul>/)
  assert.match(after, /<main><svg viewBox="0 0 2 2"><path d="M0 0h2"\/><\/svg>/)
  assert.match(refused({ kind: 'remove', mark: first! }, { kind: 'swap', in: first, old: '목', new: '월' }).why, /no element/)
})

test('nothing is changed when one of the changes cannot be made', () => {
  assert.equal(refused({ kind: 'swap', in: markOf('p'), old: '60', new: '48' }, { kind: 'remove', mark: 'e999' }).edit, 1)
  assert.match(refused({ kind: 'swap', in: undefined, old: '<li', new: '<li class="x"' }).why, /more than once/)
  assert.match(refused({ kind: 'move', mark: markOf('main'), where: 'first', of: markOf('p') }).why, /inside itself/)
  assert.match(refused({ kind: 'put', html: 'x', where: 'last', of: markOf('img') }).why, /nothing goes inside/)
})

test('an opening tag can be written anew around what it holds', () => {
  const after = done({ kind: 'swap', in: undefined, old: '<ul class="days"><li>목', new: '<ul class="week"><li>월<li class="open">목요일' }, { kind: 'swap', in: markOf('ul'), old: '토', new: '토요일' })
  assert.match(after, /<ul class="week"><li>월<li class="open">목요일<li>금<li>토요일<\/ul>/)
  assert.match(refused({ kind: 'swap', in: undefined, old: '<ul class="days">', new: '<ol class="days">' }).why, /does not close/)
  assert.match(refused({ kind: 'swap', in: undefined, old: '<ul class="days">', new: '<div><ul class="days">' }).why, /would hold what follows/)
})

test('markup that would carry its neighbours along is refused', () => {
  const h1 = markOf('h1')
  assert.match(refused({ kind: 'put', html: '<div>', where: 'after', of: h1 }).why, /does not close/)
  assert.match(refused({ kind: 'swap', in: markOf('main'), old: '연남동</p>', new: '연남동</p></main>' }).why, /does not close/)
  assert.match(refused({ kind: 'swap', in: undefined, old: '}\n</style>', new: '}\n' }).why, /would be gone/)
  // Wrapping what it names is a change like any other.
  const wrapped = done({ kind: 'swap', in: undefined, old: read(page, h1)!, new: `<header>${read(page, h1)!}</header>` })
  const all = elements(wrapped), h1In = all.find(e => e.tag === 'h1')!.holder
  assert.equal(all.find(e => e.mark === h1In)!.tag, 'header')
})

test('an element that is in both texts is told by both of its marks, and what was edited by the later one', () => {
  const made = (...edits: Edit[]) => {
    const r = edit(page, edits)
    assert.ok(r.ok, JSON.stringify(r))
    const before = elements(page), after = elements(r.source), said = (all: typeof after, source: string, mark: string) => { const e = all.find(x => x.mark === mark)!; return source.slice(e.from, e.to) }
    return { now: (mark: string) => r.marks.find(([b]) => b === mark)?.[1], gone: before.filter(e => !r.marks.some(([b]) => b === e.mark)).map(e => e.tag), edited: r.edited.map(m => said(after, r.source, m)) }
  }
  const [thursday, friday] = elements(page).filter(e => e.tag === 'li').map(e => e.mark), b = markOf('b'), svg = markOf('svg')

  const put = made({ kind: 'put', html: '<li>일<li>월', where: 'before', of: thursday! })
  assert.equal(put.now(thursday!), 'e6')
  assert.deepEqual(put.edited, ['<li>일', '<li>월'])
  // The smallest element that holds what was written, however much of the text around it was sent.
  assert.deepEqual(made({ kind: 'swap', in: undefined, old: '<p>하루 <b>60</b>개만', new: '<p>하루 <b>48</b>개만' }).edited, ['<b>48</b>'])
  // One that was written out again whole, with a class, is still the same one, and so is what it holds.
  const again = made({ kind: 'swap', in: undefined, old: read(page, markOf('ul'))!, new: read(page, markOf('ul'))!.replace('class="days"', 'class="week"') })
  assert.deepEqual([again.now(markOf('ul')), again.now(friday!), again.gone], [markOf('ul'), friday, []])
  // Later changes move what earlier ones have written.
  const twice = made({ kind: 'swap', in: b, old: '60', new: '48' }, { kind: 'move', mark: markOf('p'), where: 'first', of: markOf('main') }, { kind: 'remove', mark: thursday! })
  assert.deepEqual(twice.gone, ['li'])
  assert.deepEqual(twice.edited, ['<p>하루 <b>48</b>개만 굽습니다.<br>연남동</p>', '<b>48</b>'])
  assert.equal(twice.now(svg), 'e9')
  assert.deepEqual(made({ kind: 'swap', in: undefined, old: 'var(--ink)', new: 'red' }).edited, [])
})
