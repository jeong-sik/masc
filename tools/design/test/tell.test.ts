import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { openHand } from '../src/studio.ts'
import { lackingIn, notesOn } from '../src/tell.ts'
import { idsIn } from './ids.ts'
import { browser, drawing } from './program.ts'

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

test('letters that no font has are told at the words that ask that font for them', { ...drawing, timeout: 300_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const html = '<p id="plain" style="font-family: Gothic A1">첫소리</p><p id="hanja" style="font-family: Gothic A1">初聲</p><p id="other" style="font-family: Dongle">初</p>', { markOf } = idsIn(html)
  const hand = openHand(eyes, { wear: async ({ stack: [first = ''] }) => ({ cuts: [], unfetched: [], lacking: [], unheld: first === 'Gothic A1' ? [{ first, last: first, letters: '初聲' }] : [] }) })
  const made = await hand.make({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [{ width: 390, height: 500, fixed: false, dark: false }] })
  const [line = '', ...more] = notesOn(made).filter(note => note.includes('初'))
  assert.deepEqual(more, [])
  assert.deepEqual(['plain', 'hanja', 'other'].filter(id => new RegExp(`\\b${markOf(id)}\\b`).test(line)), ['hanja'], line)
})
