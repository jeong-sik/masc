import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { lackingIn } from '../src/tell.ts'

/** What an answer says is wrong with the texts of a draft, which is known before anything is drawn. */
const told = (html: string, parts: Readonly<Record<string, string>>) =>
  lackingIn({ shown: [], unnamed: [], refused: [], ...compose({ html, lang: 'en', css: '', parts: Object.entries(parts).map(([name, html]) => ({ name, html })), assets: new Map() }) })

test('what is wrong in the text of a part is told once, by its place there', () => {
  const lines = told('<week-list></week-list><week-list></week-list>', { 'week-list': '<p><day-box>60</day-box></p>', 'day-box': '<div>Thu</div>' })
  assert.equal(lines.length, 2, lines.join('\n'))
  for (const line of lines) assert.match(line, /\bweek-list\/e2\b/)
})
