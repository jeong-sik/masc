import assert from 'node:assert/strict'
import { test } from 'node:test'
import { edit, elements, marked, read } from '../src/nodes.ts'
import type { SheetEdit } from '../src/protocol.ts'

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
const made = (...edits: SheetEdit[]) => { const r = edit(page, [], edits); assert.ok(r.ok, JSON.stringify(r)); return r.value }
const done = (...edits: SheetEdit[]) => made(...edits).sheet
const refused = (...edits: SheetEdit[]) => { const r = edit(page, [], edits); assert.ok(!r.ok); return r }

test('elements are counted in the order they are written, and only the drawn copy says so', () => {
  assert.deepEqual(elements(page).map(e => e.tag), ['main', 'h1', 'ul', 'li', 'li', 'li', 'p', 'b', 'img', 'svg'])
  assert.equal(marked(page).replace(/ data-n="[^"]*"/g, ''), page)
  assert.match(marked(page), /<li data-n="e5">금/)
})

test('a change leaves every other letter as it was', () => {
  assert.equal(done({ in: markOf('p'), old: '60', new: '48' }), page.replace('60', '48'))
  assert.equal(done({ move: markOf('img'), where: 'before', of: markOf('h1') }),
    page.replace('\n  <img src="asset:loaf.png" alt="빵">', '\n  ').replace('  <h1>', '  <img src="asset:loaf.png" alt="빵"><h1>'))
  assert.equal(done({ old: 'h1{color:var(--ink)}', new: 'h1{color:var(--accent)}' }), page.replace('--ink', '--accent'))
})

test('later changes still name elements by the marks of the text they started from', () => {
  const [, , , first, second, third] = elements(page).map(e => e.mark) as string[]
  const after = done(
    { remove: first! },
    { put: '<li>일', where: 'after', of: third! },
    { in: second!, old: '금', new: '금요일' },
    { move: markOf('svg'), where: 'first', of: markOf('main') },
    { in: markOf('svg'), old: 'M0 0h1', new: 'M0 0h2' },
  )
  assert.match(after, /<ul class="days"><li>금요일<li>토<li>일<\/ul>/)
  assert.match(after, /<main><svg viewBox="0 0 2 2"><path d="M0 0h2"\/><\/svg>/)
  assert.match(refused({ remove: first! }, { in: first!, old: '목', new: '월' }).why, /no element/)
})

test('nothing is changed when one of the changes cannot be made', () => {
  assert.equal(refused({ in: markOf('p'), old: '60', new: '48' }, { remove: 'e999' }).edit, 1)
  assert.match(refused({ old: '<li', new: '<li class="x"' }).why, /more than once/)
  assert.match(refused({ move: markOf('main'), where: 'first', of: markOf('p') }).why, /inside itself/)
  assert.match(refused({ put: 'x', where: 'last', of: markOf('img') }).why, /nothing goes inside/)
})

test('an opening tag can be written anew around what it holds', () => {
  const after = done({ old: '<ul class="days"><li>목', new: '<ul class="week"><li>월<li class="open">목요일' }, { in: markOf('ul'), old: '토', new: '토요일' })
  assert.match(after, /<ul class="week"><li>월<li class="open">목요일<li>금<li>토요일<\/ul>/)
  assert.match(refused({ old: '<ul class="days">', new: '<ol class="days">' }).why, /does not close/)
  assert.match(refused({ old: '<ul class="days">', new: '<div><ul class="days">' }).why, /would hold what follows/)
})

test('markup that would carry its neighbours along is refused', () => {
  const h1 = markOf('h1')
  assert.match(refused({ put: '<div>', where: 'after', of: h1 }).why, /does not close/)
  assert.match(refused({ in: markOf('main'), old: '연남동</p>', new: '연남동</p></main>' }).why, /does not close/)
  assert.match(refused({ old: '}\n</style>', new: '}\n' }).why, /would be gone/)
  // Wrapping what it names is a change like any other.
  const wrapped = done({ old: read(page, h1)!, new: `<header>${read(page, h1)!}</header>` })
  const all = elements(wrapped), h1In = all.find(e => e.tag === 'h1')!.holder
  assert.equal(all.find(e => e.mark === h1In)!.tag, 'header')
})

test('an element that is in both texts is told by both of its marks', () => {
  const [thursday, friday] = elements(page).filter(e => e.tag === 'li').map(e => e.mark) as [string, string], ul = markOf('ul')
  const now = ({ marks }: ReturnType<typeof made>, mark: string) => marks.find(([b]) => b === mark)?.[1]
  assert.deepEqual(made().marks, elements(page).map(e => [e.mark, e.mark]))
  assert.equal(now(made({ put: '<li>일<li>월', where: 'before', of: thursday }), thursday), 'e6')
  // One that was written out again whole, with a class or in a new holder, is still the same one, and so is what it holds.
  const again = made({ old: read(page, ul)!, new: read(page, ul)!.replace('class="days"', 'class="week"').replace('목', '목요일') })
  assert.deepEqual([now(again, ul), now(again, thursday), now(again, friday), again.edited], [ul, thursday, friday, [ul, thursday]])
  const held = made({ old: read(page, ul)!, new: `<nav>${read(page, ul)!}</nav>` })
  assert.deepEqual([now(held, ul), now(held, friday), held.edited], ['e4', 'e6', ['e3']])
})

test('what was written is told as the difference will name it', () => {
  const [thursday] = elements(page).filter(e => e.tag === 'li').map(e => e.mark), p = markOf('p')
  // The smallest element that holds what was written, however much of the text around it was sent.
  assert.deepEqual(made({ old: '<p>하루 <b>60</b>개만', new: '<p>하루 <b>48</b>개만' }).edited, [markOf('b')])
  assert.deepEqual(made({ in: p, old: '<br>', new: ' ' }).edited, [p])
  assert.deepEqual(made({ old: 'var(--ink)', new: 'red' }).edited, ['<style>'])
  assert.deepEqual(made({ old: '<main>', new: '<body class="dark"><main>' }).edited, ['page'])
  // Marks after the change, and before it for what is gone.
  const all = made({ in: p, old: '60', new: '48' }, { move: p, where: 'first', of: markOf('main') }, { remove: thursday! }, { put: '<li>일', where: 'last', of: markOf('ul') })
  assert.deepEqual(all.edited, ['e2', 'e3', 'e8', `was ${thursday}`])
  assert.deepEqual(elements(all.sheet).filter(e => all.edited.includes(e.mark)).map(e => read(all.sheet, e.mark)), ['<p>하루 <b>48</b>개만 굽습니다.<br>연남동</p>', '<b>48</b>', '<li>일'])
})

test('a part is changed by its name, or by an element that it draws', () => {
  const sheet = '<h1>예약</h1><ul><day-row day="목"></day-row><day-row day="금"></day-row></ul>', row = '<style>.day{gap:8px}</style>\n<li class="day"><b>{day}</b><i>예약하기</i></li>'
  const parts = [{ name: 'day-row', text: row }], made = (...edits: SheetEdit[]) => { const r = edit(sheet, parts, edits); assert.ok(r.ok, JSON.stringify(r)); return r.value }, why = (one: SheetEdit) => { const r = edit(sheet, parts, [one]); assert.ok(!r.ok); return r.why }
  const wide = made({ in: 'day-row', old: 'gap:8px', new: 'gap:16px' })
  assert.deepEqual([wide.sheet, wide.parts, wide.edited], [sheet, [{ name: 'day-row', text: row.replace('8px', '16px') }], ['<day-row>']])
  // e4/e3 is the third element of the part that e4 asks for, wherever it is drawn.
  const named = made({ put: '<em>곧 마감</em>', where: 'before', of: 'e4/e3' }, { in: 'day-row/e3', old: '예약하기', new: '예약' }, { in: 'e4', old: '금', new: '토' })
  assert.match(named.parts[0]!.text, /<em>곧 마감<\/em><i>예약<\/i>/)
  assert.deepEqual([named.marks.filter(([b]) => b.startsWith('day-row')), named.edited], [[['day-row/e1', 'day-row/e1'], ['day-row/e2', 'day-row/e2'], ['day-row/e3', 'day-row/e4']], ['e4', '<day-row>']])
  assert.match(why({ in: 'e4', old: '예약하기', new: '예약' }), /not in e4; it is in day-row/)
  assert.match(why({ move: 'e1', where: 'first', of: 'day-row/e1' }), /e1 stands in the sheet and day-row\/e1 in day-row/)
  assert.match(why({ remove: 'e1/e2' }), /e1 is a h1, which is not a part/)
})

test('unclosed formatting tags that parse5 reconstructs into later elements are refused', () => {
  const two = '<main><p>하루</p>\n<p>연남동</p></main>'
  const first = elements(two).find(e => e.tag === 'p')!.mark
  for (const bad of [
    { put: '<b>', where: 'last', of: first },
    { put: '<a href="#x">', where: 'last', of: first },
    { in: first, old: '하루', new: '하루<b>' },
    { old: '하루</p>', new: '하루<em></p>' },
  ] satisfies SheetEdit[]) {
    const r = edit(two, [], [bad])
    assert.ok(!r.ok, JSON.stringify(bad))
    assert.match(r.why, /does not close/)
  }
  // Removing a closing tag so an existing formatting element leaks into the next paragraph is also refused.
  const bold = '<main><p>하루 <b>60</b></p>\n<p>연남동</p></main>'
  const unclosed = edit(bold, [], [{ in: elements(bold).find(e => e.tag === 'p')!.mark, old: '60</b>', new: '60' }])
  assert.ok(!unclosed.ok)
  assert.match(unclosed.why, /does not close/)
  // Elements whose omitted end tag is not reconstructed (such as <li>) still pass.
  const ul = '<main><ul><li>목<li>금</ul></main>'
  const ok = edit(ul, [], [{ put: '<li>일', where: 'last', of: elements(ul).find(e => e.tag === 'ul')!.mark }])
  assert.ok(ok.ok, JSON.stringify(ok))
})

test('a page that nests deeper than a function can call itself is read and changed', () => {
  const DEEP = 5000, deep = `${'<div>'.repeat(DEEP)}빵${'</div>'.repeat(DEEP)}`
  assert.equal(elements(deep).at(-1)!.mark, `e${DEEP}`)
  const r = edit(deep, [], [{ in: 'e2', old: read(deep, 'e2')!, new: read(deep, 'e2')!.replace('빵', '느린빵') }])
  assert.ok(r.ok)
  assert.deepEqual(r.value.edited, [`e${DEEP}`])
})
