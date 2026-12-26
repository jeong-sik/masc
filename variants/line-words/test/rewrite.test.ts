// The rules that make other words of the words of a page.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { lengthOf, longer, type Said, shorter } from '../src/rewrite.ts'

const said = (text: string, more: Partial<Said> = {}): Said => ({ text, block: 0, thing: null, size: 16, pressed: false, here: true, ...more })
/** So long is a long name, in Latin letters. */
const NAME = 39
/** What becomes of one text that stands alone. */
const alone = (text: string) => ({ longer: longer([said(text)], 'ko').texts[0] ?? text, shorter: shorter([said(text)], 'ko').texts[0] ?? text })
/** A card as a shop has it: a badge, a name in larger letters, a word about it, a price and a button. */
const card = (thing: number, name: string, here = true): Said[] =>
  ([['NEW', 11], [name, 20], ['천천히 발효한 호밀빵', 14], ['8,500원', 20], ['장바구니에 담기', 20]] as const).map(([text, size], i) => said(text, { size, thing, block: 10 * thing + i, pressed: i === 4, here }))

test('other words need no letter that the page has no font for', () => {
  const all = ['김하늘', 'Country sourdough', '내일 구울 빵을 오늘 저녁 6시까지 받습니다.', '👩‍🍳 요리', '8,500원', '₩12', 'USD 40', 'Größe 38'].map((text, i) => said(text, { block: i, thing: i }))
  for (const { texts } of [longer(all, 'ko'), shorter(all, 'ko')]) texts.forEach((text, i) => {
    const has = new Set(`${all[i]!.text}0123456789, `)
    assert.deepEqual([...text ?? ''].filter(letter => !has.has(letter)), [], text ?? '')
  })
})

test('an amount grows and falls to nothing with what stands around it, and what is measured or counted stays', () => {
  for (const [text, more, none] of [['8,500원', '8,500,000원', '0원'], ['8500원', '8500000원', '0원'], ['총 ₩12', '총 ₩12,000', '총 ₩0'], ['$4.20', '$4,000.20', '$0'], ['USD 40', 'USD 40,000', 'USD 0'], ['1,284명', '1,284,000명', '0명'], ['186', '186,000', '0']] as const)
    assert.deepEqual(alone(text), { longer: more, shorter: none }, text)
  for (const text of ['09:00', '2026', '2026년 12월', '3층', '38%', 'SEV1', 'SEV 40', 'v4.18.2', '21', '03']) assert.deepEqual(alone(text), { longer: text, shorter: text }, text)
})

test('the name of a thing in a list is as long as a long name, and its badge and its button only as long as a translation', () => {
  const names = ['김하늘', '통밀 사워도우', 'Rye'], { texts, ...made } = longer(names.flatMap((name, i) => card(i, name)), 'ko')
  names.forEach((name, i) => {
    const [badge, long, , , button] = texts.slice(5 * i)
    assert.ok(lengthOf(long!) >= NAME && long!.replaceAll(' ', '').startsWith(name.replaceAll(' ', '')), long!)
    for (const other of [badge, button]) assert.ok(lengthOf(other!) < NAME, other!)
  })
  assert.deepEqual([made.names, made.amounts], [3, 3])
  assert.ok(names.some((_, i) => !texts[5 * i + 1]!.includes(' ')), 'one of them has no space')
  // Of a card that is looked at alone the name is still the name, and the others stay.
  const one = longer([...card(0, '김하늘', false), ...card(1, 'Rye')], 'ko')
  assert.deepEqual([one.names, one.texts.findIndex(text => text !== null)], [1, 5])
})

test('a day and the first letter of a name are never as long as a name', () => {
  const row = (first: string, size: number) => longer([said(first, { thing: 0, size }), said('예약 받는 중', { thing: 0, block: 1 })], 'ko')
  for (const sign of ['목', '김', 'JD']) {
    const { texts: [first, beside], names } = row(sign, 40)
    assert.deepEqual([first, names], [null, 0], sign)
    assert.ok(beside && lengthOf(beside) < NAME, 'what stands beside it is no name for that')
    // With the same letters as its name, the first letter of somebody stands beside it.
    assert.ok(lengthOf(longer([said(sign, { thing: 0 }), said('김하늘', { thing: 0, block: 1 })], 'ko').texts[1]!) >= NAME, sign)
  }
  for (const [day, lang] of [['목요일', 'ko'], ['Thursday', 'ko'], ['SAT', 'ko-KR'], ['木曜日', 'ja'], ['Févr.', 'fr']] as const) {
    const { texts: [first], names } = longer([said(day, { thing: 0 })], lang)
    assert.ok(names === 0 && first && lengthOf(first) < NAME, day)
  }
})

test('a short text keeps whole letters, and one that was written for its place stays', () => {
  assert.deepEqual(['👩‍🍳👨‍🍳 요리', 'Country sourdough'].map(text => alone(text).shorter), ['👩‍🍳👨‍🍳', 'Co'])
  const lead = '하루 예순 덩이만 굽습니다. 남으면 저녁에 이웃과 나눕니다.'
  assert.equal(alone(lead).shorter, lead)
  assert.notEqual(shorter([said(lead, { thing: 0 })], 'ko').texts[0], null, 'in a list somebody else writes one of a word')
})
