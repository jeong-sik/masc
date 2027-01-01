// Deterministic `brief` fact-fidelity verification tests:
// flags unbriefed external URLs, email addresses, phone numbers, and explicit
// currency prices, while allowing matched entities, `data-meant="brief: ..."`,
// empty briefs, and specimen sheets.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { checkBriefFidelity, extractFactualTokens } from '../src/brief.ts'
import { meantIn } from '../src/eyes/meant.ts'

const BRIEF = `동네 빵집 느린빵 첫 화면.
사워도우 12,000원, 치아바타 1.5만원, 바게트 5,000원, 커피 $4.50, 선물세트 €28, 말차라떼 ¥680.
예약 문의: hello@slowbread.kr, 전화 010-1234-5678, 가게 02-345-6789, 안내 https://slowbread.kr/`

test('matched URLs, emails, phone numbers and currency prices pass across formatting variants', () => {
  const html = `<main>
    <h1>느린빵</h1>
    <p data-design-mark="e1">사워도우 <b>₩12,000</b> · 치아바타 <b>₩1.5만원</b> · 바게트 <b>₩5천원</b> · <b>15,000</b><span>원</span></p>
    <p data-design-mark="e2">커피 $4.5 · 선물세트 €28.00 · 말차라떼 ¥680</p>
    <p data-design-mark="e3">문의 HELLO@slowbread.kr · +82-10-1234-5678 · (02) 345-6789</p>
    <p data-design-mark="e4">웹사이트 https://slowbread.kr</p>
    <p data-design-mark="e5">영업일 2026-12-27 오전 09:00-18:00</p>
  </main>`
  assert.deepEqual(checkBriefFidelity(html, BRIEF), [])

  // Foreign currency prefixes do not absorb trailing 원 into KRW, and ₩ with 만원/천원 stays KRW.
  assert.deepEqual(
    extractFactualTokens('₩1.5만원 ₩5천원 $10원').map(t => [t.raw, t.key]),
    [['₩1.5만원', 'price:KRW:15000'], ['₩5천원', 'price:KRW:5000'], ['$10', 'price:USD:10']],
  )
})

test('invented URLs, emails, phone numbers and prices not in brief are flagged deterministically', () => {
  const html = `<main>
    <p data-design-mark="e1">주문 https://fake-shop.example/order</p>
    <p data-design-mark="e2">이메일 press@fake-shop.example</p>
    <p data-design-mark="e3">대표번호 1588-9999 / 해외 (555) 234-5678</p>
    <p data-design-mark="e4">특가 18,000원 · ₩9,500 · $29 · €19 · ¥1,200</p>
  </main>`
  const findings = checkBriefFidelity(html, BRIEF)
  assert.deepEqual(findings.map(f => [f.kind, f.at, f.raw]), [
    ['url', 'e1', 'https://fake-shop.example/order'],
    ['email', 'e2', 'press@fake-shop.example'],
    ['phone', 'e3', '1588-9999'],
    ['phone', 'e3', '(555) 234-5678'],
    ['price', 'e4', '₩9,500'],
    ['price', 'e4', '$29'],
    ['price', 'e4', '€19'],
    ['price', 'e4', '¥1,200'],
    ['price', 'e4', '18,000원'],
  ])
  for (const f of findings) assert.match(f.say, /is not in the brief/)
})

test('words of two elements beside each other are read apart, and what goes on at a sign is read as one', () => {
  const brief = 'Hobby $0 for 500 pages, Team $49.99. 배송 5,000원. hello@slowbread.kr, https://slowbread.kr/menu, 010-1234-5678'
  const told = (inside: string) => checkBriefFidelity(`<p data-design-mark="e1">${inside}</p>`, brief).map(f => [f.kind, f.raw])
  for (const inside of [
    '<span>$0</span><span>500 pages a month</span>',
    '<span>$</span><b>49</b><small>.99</small>',
    '<b>5</b><small>,000</small><span>원</span>',
    '<b>5,000</b><sup>1</sup>원',
    '한 자씩 그려요.<sup><a href="#n3">3</a></sup> 원리만 보면 같아요.',
    '<b>Mail</b><a>hello@slow<wbr>bread.kr</a><a>https://slowbread.kr/menu</a><i>and the shop</i>',
    '<b>010</b><b>1234</b><b>5678</b>',
  ]) assert.deepEqual(told(inside), [], inside)
  assert.deepEqual(told('<b>+ $90</b><span>50,000 pages</span>'), [['price', '$90']])
  assert.deepEqual(told('<b>Mail</b><a>press@fake-shop.example</a>'), [['email', 'press@fake-shop.example']])
})

test('data-meant="brief: ..." exempts intentional placeholders while still checking unmarked siblings', () => {
  assert.deepEqual(meantIn('brief: sample price until menu is final'), { kinds: ['brief'], why: 'sample price until menu is final' })
  assert.equal(meantIn('a11y: unsupported kind'), undefined)

  const html = `<main>
    <section data-meant="brief: placeholder pricing until confirmed">
      <p data-design-mark="e1">예시 가격 99,000원 · https://placeholder.example</p>
    </section>
    <div data-design-meant='["brief: sample contact from part"]'>
      <p data-design-mark="e2">sample@placeholder.example · 010-0000-0000</p>
    </div>
    <p data-design-mark="e3">진짜 누락 가격 25,000원</p>
  </main>`
  const findings = checkBriefFidelity(html, '동네 빵집 소개')
  assert.deepEqual(findings.map(f => [f.kind, f.at, f.raw]), [['price', 'e3', '25,000원']])
})

test('empty briefs, specimen sheets, hidden elements, and non-entity numbers produce zero findings', () => {
  const html = `<style>/* https://css.example $99 */</style>
    <main>
      <p>https://invented.example · $99 · 010-9999-0000 · a@b.com</p>
      <p hidden>₩50,000</p>
      <p aria-hidden="true">₩60,000</p>
    </main>`
  assert.deepEqual(checkBriefFidelity(html, ''), [])
  assert.deepEqual(checkBriefFidelity(html, '   '), [])
  assert.deepEqual(checkBriefFidelity(html, '간단한 소개', { specimen: true }), [])

  // Hidden/aria-hidden/style text is skipped even when brief is active.
  const onlyHidden = '<style>.x{content:"$99"}</style><main><p hidden>₩50,000</p><p aria-hidden="true">a@b.com</p><p>2026-12-27 09:00-18:00 직원 5명</p></main>'
  assert.deepEqual(checkBriefFidelity(onlyHidden, '동네 빵집 소개'), [])

  // Direct extractor ignores ISO dates, times, and Korean words ending in 원 without a leading number.
  assert.deepEqual(extractFactualTokens('2026-12-27 09:00-18:00 공원 직원 병원 1.0.0'), [])
})
