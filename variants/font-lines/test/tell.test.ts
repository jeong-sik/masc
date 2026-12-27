import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { ofMachine } from '../src/studio.ts'
import { lackingIn } from '../src/tell.ts'
import { decided } from './decided.ts'

/** What an answer says is wrong with the texts of a draft, which is known before anything is drawn. */
const told = (html: string, parts: Readonly<Record<string, string>>) =>
  lackingIn({ shown: [], unnamed: [], refused: [], ...compose({ html, lang: 'en', css: '', parts: Object.entries(parts).map(([name, html]) => ({ name, html })), assets: new Map() }) })

test('what is wrong in the text of a part is told once, by its place there', () => {
  const lines = told('<week-list></week-list><week-list></week-list>', { 'week-list': '<p><day-box>60</day-box></p>', 'day-box': '<div>Thu</div>' })
  assert.equal(lines.length, 2, lines.join('\n'))
  for (const line of lines) assert.match(line, /\bweek-list\/e2\b/)
})

test('where nothing has a mark, as in a drawing, a fault is told by the name of the part', () => {
  const lines = told('<svg><foreignObject><day-card tone="red"></day-card></foreignObject></svg>', { 'day-card': '<p><slot>Thu</p>' })
  assert.equal(lines.length, 2, lines.join('\n'))
  assert.match(lines[0]!, /\btone on day-card\b/)
  assert.match(lines[1]!, /\bday-card\/e2\b/)
})

test('the same fault in several places is one line, which names them all', () => {
  const lines = told('<day-box class="a"></day-box>'.repeat(3), { 'day-box': '<div>Thu</div>' })
  assert.equal(lines.length, 1, lines.join('\n'))
  // A part that takes nothing says so, or its author would look for what it takes.
  for (const said of ['class', 'e1', 'e2', 'e3', 'day-box', 'no attribute']) assert.ok(lines[0]!.includes(said), said)
})

test('a list that begins with the font of the machine is told with the one that drew it here, but not one of a product', () => {
  const { values } = decided('foundation shop\ntype\n  text.face = system-ui, "Noto Sans KR"\n  label.face = text.face\n  title.face = "Gowun Batang", serif\n  code.face = own(ui-monospace, monospace)')
  const drawn = [
    { asked: 'system-ui', drew: ['Noto Sans KR', '.SF NS'], here: ['.SF NS'] },
    { asked: 'Gowun Batang', drew: ['Gowun Batang', 'Times'], here: ['Times'] },
    { asked: 'ui-monospace', drew: ['Menlo'], here: ['Menlo'] },
  ]
  assert.deepEqual(ofMachine(values, drawn), { names: ['text.face'], drew: ['.SF NS'] })
  // On a machine that has no such font the next one of the list draws, and that one goes with the page.
  assert.deepEqual(ofMachine(values, drawn.map(one => ({ ...one, here: [] }))), { names: [], drew: [] })
})
