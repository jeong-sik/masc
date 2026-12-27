// What a browser says of a page to somebody who does not see it, written out.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { aloud } from '../../src/aloud.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { browser as program } from '../program.ts'
import { column, CROSS, OVEN, see } from './hearing.ts'

/** The line that begins with this mark, and how far in it stands. */
const at = (text: string, mark: string): { readonly nth: number; readonly line: string; readonly deep: number } => {
  const lines = text.split('\n'), nth = lines.findIndex(line => line.trimStart().startsWith(`${mark} `)), line = lines[nth] ?? ''
  return { nth, line, deep: line.length - line.trimStart().length }
}

test('a page is written out as it is read, each thing at its mark, in its place and once', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const text = aloud(await see(browser, `<main><h1>Slow bread</h1><nav aria-label="Pages"><a href="#">Days</a> <a href="#">Shop</a></nav><p>Baked at <b>night</b>.</p>
      <label>Loaves <input type="number" value="2" required></label><p aria-hidden="true">Sixty of them</p>${column('<p>Second</p><p style="order:-1">First</p>')}<p lang="ko">빵</p></main>`))
    const told = [['e2', ['heading', '1', 'Slow bread']], ['e3', ['Pages']], ['e4', ['link', 'Days']], ['e5', ['link', 'Shop']], ['e6', ['Baked at night.']], ['e9', ['Loaves', '2']], ['e12', ['Second']], ['e13', ['First']], ['e14', ['빵', 'ko']]] as const
    for (const [mark, words] of told) for (const word of words) assert.ok(at(text, mark).line.includes(word), `${mark}: ${word}\n${text}`)
    assert.deepEqual(told.map(([mark]) => at(text, mark).nth), told.map(([mark]) => at(text, mark).nth).toSorted((a, b) => a - b))
    assert.ok(at(text, 'e4').deep > at(text, 'e3').deep && at(text, 'e3').deep > at(text, 'e1').deep, text)
    // The words of a label are read as the name of its field, and what nobody hears is told after all that is heard.
    assert.equal(text.split('Loaves').length - 1, 1)
    assert.ok(text.indexOf('Sixty of them') > text.indexOf('빵'), text)
  } finally { await browser.close() }
})

test('a poster can be read too, for the words that go out with its picture', { skip: !program }, async () => {
  const browser = await startBrowser(program!)
  try {
    const text = aloud(await see(browser, `<h3>A night of bread</h3><button>${CROSS}</button><img src="${OVEN}" alt="The oven">`, { fixed: true })), places = ['A night of bread', 'The oven'].map(words => text.indexOf(words))
    assert.ok(places[0]! >= 0 && places[1]! > places[0]!, text)
  } finally { await browser.close() }
})
