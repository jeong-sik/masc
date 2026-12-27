// What is written of a page as it is heard, from trees that are made by hand.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { aloud } from '../src/aloud.ts'
import type { Heard } from '../src/eyes/hear.ts'

const thing = (at: string, role: string, name: string, inside: readonly Heard[] = [], more: Partial<Heard> = {}): Heard =>
  ({ at, role, name, inside, by: undefined, tag: 'div', asks: undefined, lang: 'en', level: undefined, reached: false, is: [], value: undefined, ...more })
const text = (at: string, words: string, more?: Partial<Heard>) => thing(at, 'StaticText', words, [], more)
const linesOf = (...heard: readonly Heard[]) => aloud({ heard, lines: [] }).split('\n')
const deep = (line: string | undefined) => /^ */.exec(line ?? '')![0].length

test('of many things of one kind the first are told and the last, and how many there are', () => {
  const lines = linesOf(thing('e1', 'list', 'Bread', Array.from({ length: 500 }, (_, i) => thing(`e${i + 2}`, 'listitem', '', [text(`e${i + 2}`, `Loaf ${i + 1}`)]))))
  assert.ok(lines.length < 10, lines.join('\n'))
  assert.deepEqual(['Loaf 1"', 'Loaf 250"', 'Loaf 500"', ' 500 '].map(words => lines.some(line => line.includes(words))), [true, false, true, true])
})

test('the words that name something are told once', () => {
  const day = (at: string, name: string, is: readonly string[]) => thing(`${at}/e1`, 'LabelText', '', [thing(`${at}/e2`, 'radio', name, [], { is }), text(`${at}/e1`, name)])
  const lines = linesOf(thing('e1', 'group', 'When', [thing('e2', 'Legend', '', [text('e2', 'When')]), day('e3', 'Friday', ['checked']), day('e4', 'Sunday', [])]))
  for (const [mark, name] of [['e1', 'When'], ['e3/e2', 'Friday'], ['e4/e2', 'Sunday']] as const) assert.deepEqual(lines.filter(line => line.includes(name)).map(line => line.trim().split(' ')[0]), [mark])
  assert.deepEqual(lines.filter(line => line.includes('checked')).map(line => line.trim().split(' ')[0]), ['e3/e2'])
})

test('a row of a table is one line, with the marks of what can be pressed in it', () => {
  const row = (at: string, name: string) => thing(at, 'row', '', [thing(`${at}1`, 'cell', '', [text(`${at}1`, name)]), thing(`${at}2`, 'cell', '', [thing(`${at}3`, 'link', 'Order', [text(`${at}3`, 'Order')], { by: 'contents' })])])
  const rye = linesOf(thing('e1', 'table', '', [row('e2', 'Rye'), row('e3', 'Spelt')])).filter(line => line.includes('Rye'))
  assert.equal(rye.length, 1)
  assert.match(rye[0]!, /\be2\b.*Rye.*\be23\b.*Order/)
})

test('what holds one thing and has no name gives way to it, and what has a name stays around it', () => {
  const held = (name: string) => linesOf(thing('e1', 'region', name, [thing('e2', 'button', 'Order')])).find(line => line.trimStart().startsWith('e2 '))
  assert.equal(deep(held('')), 0)
  assert.ok(deep(held('Friday')) > 0)
})

test('words in another language than that of the page are told with it', () => {
  const said = (at: string, words: string, lang: string) => thing(at, 'paragraph', '', [text(at, words, { lang })], { lang })
  const lines = linesOf(said('e1', 'Slow bread', 'en'), said('e2', '느린빵', 'ko'), said('e3', '목요일에 엽니다', 'ko'))
  assert.deepEqual(['Slow bread', '느린빵', '목요일'].map(words => /"(en|ko)"/.exec(lines.find(line => line.includes(words))!)?.[1]), ['en', undefined, undefined])
})
