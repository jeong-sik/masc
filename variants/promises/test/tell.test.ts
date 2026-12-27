import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { lackingIn } from '../src/tell.ts'

/** What an answer says is wrong with the texts of a draft, which is known before anything is drawn. */
const told = (html: string, parts: Readonly<Record<string, string>>) =>
  lackingIn({ shown: [], unmeasurable: [], unnamed: [], refused: [], ...compose({ html, lang: 'en', css: '', parts: Object.entries(parts).map(([name, html]) => ({ name, html })), assets: new Map() }) })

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
