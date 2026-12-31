import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { promisify } from 'node:util'
import { edit, elements, read } from '../src/nodes.ts'
import type { SheetEdit } from '../src/protocol.ts'
import { readEdits } from '../src/serve/questions.ts'
import { decided } from './decided.ts'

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

test('elements are counted in the order they are written, in a page and in a part', () => {
  assert.deepEqual(elements(page).map(e => e.tag), ['main', 'h1', 'ul', 'li', 'li', 'li', 'p', 'b', 'img', 'svg'])
  // A part can begin with what a page has in a table alone, and one that closes itself ends there.
  const row = '<tr><td><day-name/>60개</td></tr>'
  assert.deepEqual(elements(row, 'day-row').map(e => [e.mark, row.slice(e.from, e.to)]), [['day-row/e1', row], ['day-row/e2', '<td><day-name/>60개</td>'], ['day-row/e3', '<day-name/>']])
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
  // A form in a table ends where it begins, so its removal would take nothing out.
  assert.ok(!edit('<table><form action="/a"><tr><td>x</td></tr></form></table>', [], [{ remove: 'e2' }]).ok)
})

test('a refusal tells what stands there instead, and which element holds it', () => {
  const why = (one: SheetEdit) => refused(one).why, asked = (old: string) => why({ old, new: '' }), names = (said: string, tag: string) => new RegExp(`\\b${markOf(tag)}\\b`).test(said)
  // A value that is another one by now, a rule on other lines, and words with a tag between them, which whoever only reads the page does not see.
  for (const [old, has] of [['h1{color:var(--accent)}', 'h1{color:var(--ink)}'], ['h1 {\n  color: var(--ink)\n}', 'h1{color:var(--ink)}'], ['하루 60개만', '하루 <b>60</b>개만']] as const) assert.ok(asked(old).includes(has), asked(old))
  assert.ok(names(asked('하루 60개만'), 'p'))
  // Where nothing is like it, no other place is named, and neither where three are as near.
  for (const old of ['내일은 문을 닫아요', '<li>일']) assert.doesNotMatch(asked(old), /\be\d/)
  // All that hold it, where it is there more than once, and the one that does, where another was named.
  assert.deepEqual(['h1', 'li', 'p'].filter(tag => names(asked('<li'), tag)), ['li'])
  assert.ok(names(why({ in: markOf('h1'), old: '60', new: '48' }), 'b'))
  // Two texts that are apart by a sign that does not show would read the same.
  const hidden = edit('<p>저녁\u00a06시</p>', [], [{ old: '저녁 6시', new: '' }])
  assert.ok(!hidden.ok && hidden.why.includes('\\u00a0'))
})

test('a text that is given by its values is told as the page has it, and stays as it is', () => {
  const { values } = decided(`foundation bakery
colour
  ink = #311b10 | dark: #f6efe2
type
  lead.size = 18px
  title.size = 40px..88px
  face = "Gowun Batang", serif
space
  gap = 12px
  edge = 12px
`)
  const intro = '.intro { font-size: var(--lead-size); font-family: var(--face); }', style = 'style="color:var(--ink);"'
  const sheet = `<style>
    ${intro}
    h1 { font-size: var(--title-size); margin: var(--gap) }
    hr { border: 1px solid rgb(from var(--ink) r g b / 12%); margin: var(--edge) }
  </style><h1 ${style}>느린빵</h1><p class="intro">빵</p><hr>`
  const near = (old: string) => { const r = edit(sheet, [], [{ old, new: '' }], values); assert.ok(!r.ok, old); return r.why }
  for (const [old, has] of [
    // Typed anew, in other units, and without a semicolon that says nothing.
    [".intro {\n  font-size: 1.125rem;\n  font-family: 'Gowun Batang', serif\n}", intro],
    // As it is on a wide screen, and in the dark.
    ['font-size: 88px', 'font-size: var(--title-size)'], ['style="color: #F6EFE2"', style],
    ['1px solid rgba(49, 27, 16, .12)', '1px solid rgb(from var(--ink) r g b / 12%)'],
    // A name that the page had before.
    ['font-size: 18px; font-family: var(--serif)', 'font-size: var(--lead-size); font-family: var(--face)'],
  ] as const) assert.ok(near(old).includes(`"${has}"`), near(old))
  // Two names have this value, and which of them is meant is not known.
  assert.doesNotMatch(near('margin: 12px'), /var\(/)
})

test('a change that is not written as one is refused, and does not put the page in twice', () => {
  const put = { put: '<p>x</p>', where: 'last', of: 'e1' }, { where, ...nowhere } = put
  assert.deepEqual(readEdits([put]), [put])
  for (const [odd, why] of [[{ ...put, where: 'end' }, /edits\[0\]\.where/], [nowhere, /edits\[0\] .*"where"/], [{ ...put, extra: where }, /edits\[0\] .*"extra"/]] as const) assert.throws(() => readEdits([odd]), why)
  assert.match(refused({ ...put, where: 'end' as never }).why, /"end" is not a place/)
})

test('an opening tag can be written anew around what it holds', () => {
  const after = done({ old: '<ul class="days"><li>목', new: '<ul class="week"><li>월<li class="open">목요일' }, { in: markOf('ul'), old: '토', new: '토요일' })
  assert.match(after, /<ul class="week"><li>월<li class="open">목요일<li>금<li>토요일<\/ul>/)
  assert.match(refused({ old: '<ul class="days">', new: '<ol class="days">' }).why, /closes too little or too much/)
  assert.match(refused({ old: '<ul class="days">', new: '<div><ul class="days">' }).why, /would hold what follows/)
})

test('markup that would carry its neighbours along is refused', () => {
  const h1 = markOf('h1')
  assert.match(refused({ put: '<div>', where: 'after', of: h1 }).why, /closes too little or too much/)
  assert.match(refused({ in: markOf('main'), old: '연남동</p>', new: '연남동</p></main>' }).why, /closes too little or too much/)
  assert.match(refused({ old: '}\n</style>', new: '}\n' }).why, /would be gone/)
  // A b that is still open goes on in what follows, and words that stand alone can be carried along too.
  const loose = '<main><p>하루 <b>60</b>개</p>\n연남동</main>'
  const open: SheetEdit[] = [
    { put: '<b>', where: 'last', of: 'e2' }, { old: '</b>', new: '' }, { in: 'e3', old: '60', new: '6</b>0' }, { put: '<div>빵</div>', where: 'after', of: 'e3' },
    { old: '</p>', new: '' }, { put: '</main>', where: 'after', of: 'e2' }, { put: '<!-- ', where: 'after', of: 'e2' }, { put: '<style>', where: 'after', of: 'e2' },
  ]
  for (const one of open) { const r = edit(loose, [], [one]); assert.ok(!r.ok, JSON.stringify(one)); assert.match(r.why, /closes too little or too much/) }
  // Here no element ends elsewhere: a later comment ends the open one, and the first p has no end tag to miss.
  const words = '<main><p>하나 <b>둘</b> 셋<p>넷</p>다섯 <!-- 여섯 --></main>'
  for (const one of [{ put: '<!-- ', where: 'after', of: 'e4' }, { put: '</p>', where: 'after', of: 'e3' }] satisfies SheetEdit[]) assert.ok(!edit(words, [], [one]).ok, one.put)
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
  assert.deepEqual(made({ old: '<main>', new: '<body class="dark"><main>' }).edited, ['<page>'])
  // A tag that is written at another place puts what it passes into something else.
  const passed = edit('<main><section><h2>목</h2></section><p>금</p></main>', [], [{ old: '</section><p>금</p>', new: '<p>금</p></section>' }])
  assert.deepEqual(passed.ok && passed.value.edited, ['e4'])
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
  assert.match(why({ in: 'e4', old: '예약하기', new: '예약' }), /"in":"day-row"/)
  assert.match(why({ move: 'e1', where: 'first', of: 'day-row/e1' }), /\be1\b.*\bday-row\/e1\b/)
  assert.match(why({ remove: 'e1/e2' }), /e1 is a h1, which is not a part/)
  assert.match(why({ in: 'day-row', old: '<h1>', new: '<h2>' }), /\bpage\b.*"in"/)
  // Whoever has a name wrong reads which ones there are, and of the parts only where it can have been one.
  const names = (one: SheetEdit) => ['week-row', 'e9', 'e1', 'e4', 'day-row'].filter(name => new RegExp(`(?<![\\w/-])${name}(?![\\w/-])`).test(why(one)))
  assert.deepEqual(names({ in: 'week-row', old: '목', new: '금' }), ['week-row', 'e1', 'e4', 'day-row'])
  assert.deepEqual(names({ remove: 'e9' }), ['e9', 'e1', 'e4'])
})

test('a refusal repeats no half of a letter', () => {
  // The sixtieth unit, where what it repeats is cut, is the first half of the bread.
  const long = `${'가'.repeat(59)}🍞 굽기`, gone = edit(`<main><p>하나</p>${long}<!-- 끝 --></main>`, [], [{ put: '<!-- ', where: 'after', of: 'e2' }])
  for (const r of [refused({ old: long, new: '' }), gone]) assert.ok(!r.ok && r.why.includes('가…') && r.why.isWellFormed())
})

test('a page that nests deeper than a function can call itself is read and changed', () => {
  const DEEP = 5000, deep = `${'<div>'.repeat(DEEP)}빵${'</div>'.repeat(DEEP)}`
  assert.equal(elements(deep).at(-1)!.mark, `e${DEEP}`)
  const r = edit(deep, [], [{ in: 'e2', old: read(deep, 'e2')!, new: read(deep, 'e2')!.replace('빵', '느린빵') }])
  assert.ok(r.ok)
  assert.deepEqual(r.value.edited, [`e${DEEP}`])
})

test('a text that is awkward to read is read once, however long it is', async () => {
  // Nothing else is answered meanwhile, and no limit of a drawing can end it.
  await promisify(execFile)(process.execPath, [fileURLToPath(new URL('./awkward.ts', import.meta.url))], { timeout: 120_000 })
})
