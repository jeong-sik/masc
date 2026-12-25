import assert from 'node:assert/strict'
import { test } from 'node:test'
import { edit, type Edit, elements, read, stamp } from '../src/nodes.ts'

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
const unstamp = (text: string) => text.replace(/ data-n="[^"]*"/g, '')
const { source, highest } = stamp(page)
const markOf = (text: string, tag: string) => elements(text).find(e => e.tag === tag)!.mark!
const done = (edits: Edit[], from = source) => { const r = edit(from, edits, highest); assert.ok(r.ok, JSON.stringify(r)); return r.value.source }
const refused = (edits: Edit[]) => { const r = edit(source, edits, highest); assert.ok(!r.ok); return r }

test('marks are the only letters that stamping adds, and stamping again adds none', () => {
  assert.equal(unstamp(source), page)
  assert.deepEqual(stamp(source, highest), { source, highest })
  assert.deepEqual(elements(source).map(e => e.tag), ['main', 'h1', 'ul', 'li', 'li', 'li', 'p', 'b', 'img', 'svg'])
})

test('a change leaves every other letter as it was', () => {
  const p = markOf(source, 'p')
  const swapped = done([{ kind: 'swap', in: p, old: '60', new: '48' }])
  assert.equal(unstamp(swapped), page.replace('60', '48'))
  const moved = done([{ kind: 'move', mark: markOf(source, 'img'), where: 'before', of: markOf(source, 'h1') }])
  assert.equal(unstamp(moved), page.replace('\n  <img src="asset:loaf.png" alt="빵">', '\n  ').replace('  <h1>', '  <img src="asset:loaf.png" alt="빵"><h1>'))
  assert.equal(unstamp(done([{ kind: 'swap', in: undefined, old: 'h1{color:var(--ink)}', new: 'h1{color:var(--accent)}' }])), page.replace('--ink', '--accent'))
})

test('a mark that was removed is not given to something else', () => {
  const gone = markOf(source, 'svg')
  const after = done([{ kind: 'remove', mark: gone }, { kind: 'put', html: '<hr>', where: 'last', of: markOf(source, 'main') }])
  assert.equal(read(after, gone), undefined)
  assert.equal(markOf(after, 'hr'), `e${highest + 1}`)
})

test('a copy gets marks of its own and the original keeps its marks', () => {
  const h1 = markOf(source, 'h1'), copy = read(source, h1)!
  const after = done([{ kind: 'put', html: copy.replace('느린빵', '둘째'), where: 'before', of: h1 }])
  assert.match(read(after, h1)!, /느린빵/)
  assert.equal(new Set(elements(after).map(e => e.mark)).size, elements(after).length)
})

test('nothing is changed when one of the changes cannot be made', () => {
  const p = markOf(source, 'p')
  assert.equal(refused([{ kind: 'swap', in: p, old: '60', new: '48' }, { kind: 'remove', mark: 'e999' }]).edit, 1)
  assert.match(refused([{ kind: 'swap', in: undefined, old: '<li', new: '<li class="x"' }]).why, /more than once/)
  assert.match(refused([{ kind: 'move', mark: markOf(source, 'main'), where: 'first', of: p }]).why, /inside itself/)
  assert.match(refused([{ kind: 'put', html: 'x', where: 'last', of: markOf(source, 'img') }]).why, /nothing goes inside/)
})

test('markup that would carry its neighbours along is refused', () => {
  const h1 = markOf(source, 'h1'), main = markOf(source, 'main')
  assert.match(refused([{ kind: 'put', html: '<div>', where: 'after', of: h1 }]).why, /does not close/)
  assert.match(refused([{ kind: 'swap', in: main, old: '연남동</p>', new: '연남동</p></main>' }]).why, /does not close/)
  assert.match(refused([{ kind: 'swap', in: undefined, old: '}\n</style>', new: '}\n' }]).why, /would be gone/)
  // Wrapping what it names is a change like any other.
  const wrapped = done([{ kind: 'swap', in: undefined, old: read(source, h1)!, new: `<header>${read(source, h1)!}</header>` }])
  assert.equal(elements(wrapped).find(e => e.mark === h1)!.parent!.tag, 'header')
})
