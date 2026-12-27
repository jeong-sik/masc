import assert from 'node:assert/strict'
import { test } from 'node:test'
import { compose } from '../src/compose.ts'
import { LOST, MARK, TooMuch } from '../src/expand.ts'

type Parts = Readonly<Record<string, string>>
const CSS = ':root{--ink:#111}'
const made = (html: string, parts: Parts = {}) => compose({
  html, lang: 'ko', css: CSS, parts: Object.entries(parts).map(([name, html]) => ({ name, html })),
  assets: new Map([['loaf.png', { name: 'loaf.png', type: 'image/png', data: Buffer.from('A') }]]),
})
/** What stands in the body of the page that leaves. */
const body = (html: string, parts?: Parts) => /<body[^>]*>([^]*)<\/body>/.exec(made(html, parts).leaving(''))![1]!
/** A drawing without what stands in it for whoever reads it: marks, what each part was given, and what is lost. */
const bare = (drawn: string) => drawn.replaceAll(/ data-design-\w+="[^"]*"/g, '')
const marks = (html: string, parts?: Parts) => [...made(html, parts).drawn.matchAll(new RegExp(`<([\\w-]+)[^>]* ${MARK}="([^"]*)"`, 'g'))].map(([, tag, mark]) => `${tag} ${mark}`)

test('what leaves is what was drawn, without the marks and under a rule of its own', () => {
  const { drawn, leaving } = made('<style>p{}</style><p data-n="7">하루 <day-card day="목">60개</day-card><img src="https://there.example/a.png" alt="빵"></p><pre>\n\n두 줄</pre>', { 'day-card': '<b>{day}</b><slot></slot>' })
  const RULE = /<head>\n<meta http-equiv="Content-Security-Policy" content="default-src 'none';[^"]*">/
  assert.equal(leaving('').replace(RULE, '<head>'), bare(drawn))
  assert.match(leaving(''), /<p data-n="7">/)
  assert.deepEqual([drawn, leaving('')].map(page => page.includes('there.example')), [true, false])
  assert.match(leaving('@font-face{}'), /<style data-from="fonts">@font-face\{\}<\/style>/)
})

test('a part takes what its place gives it', () => {
  const card = '<h2 class="{kind}" title="{day=아무 날}">{day}</h2><slot name="price">무료</slot><slot></slot>'
  assert.equal(body('<day-card day="목"><b slot="price">3천원</b>60개</day-card>', { 'day-card': card }), '<h2 title="목">목</h2><b>3천원</b>60개')
  assert.equal(body('<day-card></day-card>', { 'day-card': card }), '<h2 title="아무 날"></h2>무료')
  assert.equal(body('<day-card><i>글</i></day-card>', { 'day-card': '<p><slot></slot></p><p><slot></slot></p>' }), '<p><i>글</i></p><p><i>글</i></p>')
  // One hands on what it was given, also to a slot of another name.
  assert.equal(body('<out-er>안<u slot="top">위</u></out-er>', { 'out-er': '<in-ner><slot name="top" slot="head"></slot><slot></slot></in-ner>', 'in-ner': '<header><slot name="head"></slot></header><slot></slot>' }), '<header><u>위</u></header>안')
})

test('an attribute that a part has no hole for is told, with those that it takes', () => {
  const card = '<style>b { color: {tone} }</style><b title="{day}">{Price}</b>'
  assert.deepEqual(made('<day-card day="목" pric="3천원" tone="red" slot="x" data-meant="contrast: 연하게"></day-card>', { 'day-card': card }).parts.untaken,
    [{ at: 'e1', part: 'day-card', names: ['pric', 'tone'], takes: ['day', 'price'] }])
})

test('a part or a slot that another tag closes is told, in the text where that happens', () => {
  const parts = { 'day-row': '<tr><td>{day}</td></tr>', 'day-card': '<article><slot name="price"><h3>{day}</h3></article>' }
  assert.deepEqual(made('<table><tbody><day-row day="목"><td>60개</td></day-row></tbody></table><section><day-card day="금"></section><day-card day="토">', parts).parts.unclosed, [
    { at: 'e3', tag: 'day-row', by: '<td>' }, { at: 'e6', tag: 'day-card', by: '</section>' }, { at: 'e7', tag: 'day-card', by: '' }, { at: 'day-card/e2', tag: 'slot', by: '</article>' },
  ])
  assert.deepEqual(made('<slot><day-row day="목"></day-row><day-row/>', parts).parts.unclosed, [])
})

test('a style that asks for the element of a part, or for what its place gives it, is told', () => {
  const styled = (css: string) => `<style>${css}</style>`, card = styled('day-card { margin: 8px } /* {note} */ .a { color: {tint} }')
  // The same name can be that of a class, of an animation or in words.
  const sheet = styled('main > :is(ul, Day-Card):hover { gap: 4px } .x { a, day-row + p { color: red } } .day-box, [data-of="day-box"], p::part(day-box) { color: red } @keyframes day-box { to { scale: 1 } } un-used { color: red }')
  const parts = { 'day-card': `${card}<p class="a">글</p>`, 'day-row': '<p>글</p>', 'day-box': '<p>글</p>', 'un-used': '<p>글</p>' }
  assert.deepEqual(made(`${sheet}<main><day-card></day-card><day-row></day-row><day-box></day-box></main>`, parts).vain, [
    { asks: 'element', name: 'day-card', of: 'day-card' }, { asks: 'hole', name: 'tint', of: 'day-card' }, { asks: 'element', name: 'day-card', of: undefined }, { asks: 'element', name: 'day-row', of: undefined },
  ])
})

test('a part can stand in itself through its slot, and not in its own markup', () => {
  assert.equal(body('<box-y><box-y>글</box-y></box-y>', { 'box-y': '<div><slot></slot></div>' }), '<div><div>글</div></div>')
  assert.deepEqual(made('<box-y></box-y>', { 'box-y': '<div><box-y></box-y></div>' }).parts.circular, ['box-y'])
})

test('a part can be a row of a table, and one that closes itself holds nothing', () => {
  const row = { 'day-row': '<tr><td>{day}<td><slot>쉽니다</slot></tr>' }
  assert.equal(body('<table><tbody><day-row day="목"/><day-row day="금">60개</day-row></tbody></table><p>끝', row),
    '<table><tbody><tr><td>목</td><td>쉽니다</td></tr><tr><td>금</td><td>60개</td></tr></tbody></table><p>끝</p>')
  assert.deepEqual(made('<table><day-row day="목"/></table>', row).misplaced, [])
  // So it is with a slot, which can stand for the rows of a table that is a part.
  assert.equal(body('<day-table><b slot="of">영업</b><day-row day="목"/></day-table>', { ...row, 'day-table': '<h2><slot name="of"/>시간</h2><table><tbody><slot/></tbody></table>' }),
    '<h2><b>영업</b>시간</h2><table><tbody><tr><td>목</td><td>쉽니다</td></tr></tbody></table>')
})

test('a part that does not close takes nothing of what follows it', () => {
  for (const open of ['<div><b>글', '<style>.a{}', '<!-- 글 <i>', '<template>', '</template></div>']) assert.ok(body('<bad-one></bad-one><p>뒤</p>', { 'bad-one': open }).endsWith('<p>뒤</p>'), open)
})

test('a part whose tags close in no order is drawn too', () => {
  // What is not closed opens again in what follows, which here stands before it on the page, or outside of its drawing.
  assert.equal(body('<a-b>글</a-b>', { 'a-b': '<tbody><pre><b>빵</pre><slot><img>' }), '<tbody>글</tbody><pre><b>빵</b></pre>')
  assert.equal(body('<a-b></a-b>', { 'a-b': '<svg><foreignObject><b><a>빵</b></svg><p>글</p>' }), '<svg><foreignObject><b><a>빵</a></b></foreignObject></svg><p><a>글</a></p>')
})

test('what a part draws is marked by its place, and what is given to it keeps its own mark', () => {
  assert.deepEqual(marks('<main><day-card><i>글</i></day-card></main>', { 'day-card': '<h2>목</h2><p>하루 <b>60</b> <slot></slot></p>' }),
    ['main e1', 'h2 e2', 'p e2', 'b e2/e3', 'i e3'])
  // When a part is nothing but another one, a mark goes through both, as somebody would look for it.
  assert.deepEqual(marks('<last-row></last-row>', { 'last-row': '<day-row>글</day-row>', 'day-row': '<p>하루 <b><slot></slot></b></p>' }), ['p e1', 'b e1/e1/e2'])
})

test('what a browser would move, and what is drawn nowhere, is told with its place', () => {
  const parts = { 'day-box': '<div>블록</div>', 'day-row': '<tr><td>칸</td></tr>' }, { misplaced, parts: told } = made('<p>글 <day-box></day-box> <b>뒤</b></p><div><day-row>글</day-row></div><svg><day-box/></svg><my-map></my-map>', parts)
  assert.deepEqual(misplaced, [{ at: 'e2', tag: 'div', holder: { at: 'e1', tag: 'p' } }, { at: 'e5', tag: 'tr', holder: { at: 'e4', tag: 'div' } }])
  // Every outermost element of a part is looked at, not only its first.
  assert.deepEqual(made('<p><two-tops></two-tops></p>', { 'two-tops': '<b>굵게</b><div>블록</div>' }).misplaced, [{ at: 'e2', tag: 'div', holder: { at: 'e1', tag: 'p' } }])
  assert.deepEqual(told.unplaced, [{ at: 'e5', part: 'day-row', slot: '' }])
  assert.deepEqual([told.inDrawing, told.unknown], [['day-box'], ['my-map']])
})

test('nothing that would run is drawn or leaves', () => {
  const { drawn, stilled } = made(`<head><meta http-equiv="refresh" content="0;url=about:blank"><script>1</script></head>
    <body onload="x"><noscript>없음</noscript><run-ner to=" java\nscript:x()"></run-ner><svg><script>2</script><a xlink:href="javascript:x"></a></svg><template><p>글</p></template></body>`, { 'run-ner': '<a href="{to}" onclick="x">가기</a>' })
  assert.doesNotMatch(bare(drawn), /script|refresh|onload|onclick|없음|template/)
  for (const kind of ['script', 'refresh', 'noscript', 'template', 'onload', 'onclick', 'href']) assert.ok(stilled.some(told => told.includes(kind)), kind)
  // An address can bring a page along, and an animation can put one into a link.
  const { drawn: quiet, stilled: more } = made('<iframe src="data:text/html,글"></iframe><svg><a href="#a"><set attributeName="href" to="javascript:x"/><animate attributeName="opacity" values="0;1"/></a></svg>')
  assert.deepEqual(more, ['src of e1', 'set of href'])
  assert.match(bare(quiet), /<iframe><\/iframe><svg><a href="#a"><animate attributeName="opacity"/)
  const { drawn: framed, stilled: within } = made(`<iframe srcdoc="<p>글</p><script>1</script><iframe srcdoc='<b onclick=x>안</b>'></iframe>"></iframe><iframe srcdoc="<p>그대로"></iframe>`)
  assert.deepEqual(within, ['script in e1', 'onclick of b in iframe in e1'])
  assert.doesNotMatch(framed, /script|onclick/)
  assert.match(framed, /글.*안.*"&lt;p&gt;그대로"/)
})

test('what a page would fetch by itself is left out and told, and what waits for somebody stays', () => {
  const AT = 'https://there.example', { drawn, outside } = made(`<head><link rel="stylesheet" href="${AT}/1"><base href="${AT}/2">
    <style>@import url(${AT}/3;x) screen; .a { background: #eee url("${AT}/4)") } /* ${AT}/comment */ @namespace svg url(${AT}/name); .a::after { content: "url(${AT}/words)" }</style></head>
    <body background="${AT}/5"><img src="${AT}/6"><img srcset="asset:loaf.png 1x, ${AT}/7 2x"><video poster="${AT}/8"></video><iframe src="${AT}/9"></iframe><iframe srcdoc="<img src=${AT}/10>"></iframe><object data="${AT}/11"></object>
    <svg><image xlink:href="${AT}/12"/><use href="#own"/></svg><p style="background: image-set('${AT}/13' 1x)"></p><loaf-pic file="${AT}/14"></loaf-pic><img src="15.png"><a href="${AT}/link"></a><form action="${AT}/form"></form>`, { 'loaf-pic': '<img src="{file}">' })
  assert.deepEqual(outside.map(address => parseInt(address.replace(`${AT}/`, ''), 10)).sort((a, b) => a - b), Array.from({ length: 15 }, (_, i) => i + 1))
  assert.deepEqual([...bare(drawn).matchAll(/there\.example\/(\w+)/g)].map(m => m[1]), ['comment', 'name', 'words', 'link', 'form'])
  assert.match(drawn, /#eee url\("data:,"\).*<use href="#own"/s)
  // Whatever is empty without its picture says which one it was.
  assert.deepEqual([...drawn.matchAll(new RegExp(`<(\\w+)[^>]* ${LOST}="(?:${AT}/)?(\\d+)`, 'g'))].map(([, tag, address]) => `${tag} ${address}`), ['img 6', 'img 7', 'video 8', 'img 14', 'img 15'])
})

test('a rule for a font that is not here goes as a whole, so that the one that has the font is the only one', () => {
  const AT = 'https://there.example', rule = (family: string, src: string) => `@font-face { font-family: ${family}; /* it's {here} */ font-weight: 400; src: ${src}; }`
  const { drawn, outside } = made(`<style>${rule('gone', `local("Rye"), url("${AT}/1") format("woff2"), url(${AT}/2)`)} .a { color: red }
    ${rule('brought', `url(${AT}/3), url(data:font/woff2;base64,AAAA)`)} ${rule('installed', 'local("Rye")')}</style>`)
  assert.deepEqual(outside, [1, 2, 3].map(n => `${AT}/${n}`))
  assert.deepEqual([...drawn.matchAll(/font-family: (\w+)|\.a (\{[^}]*\})/g)].map(([, family, style]) => family ?? style), ['{ color: red }', 'brought', 'installed'])
})

test('in its head the foundation comes first, then the parts, then what the author wrote', () => {
  const { drawn } = made('<!-- <head> --><html><head><title>빵</title><style>.sheet{}</style></head><body><day-card></day-card><day-card></day-card>', { 'un-used': '<style>.unused{}</style>', 'day-card': '<style>.part{}</style><p>글</p>' })
  const at = [CSS, 'data-from="fonts"', '.part{}', '.sheet{}', '</head>'].map(text => drawn.indexOf(text))
  assert.ok(at.every((place, i) => place > (at[i - 1] ?? 0)), JSON.stringify(at))
  assert.equal(drawn.split('.part{}').length, 2)
  assert.doesNotMatch(drawn, /unused/)
})

test('a page is read by the rules of today, and keeps the language it names', () => {
  // By the older rules a table stands inside the paragraph before it.
  for (const page of ['<p>글<table>', '<html><body><p>글<table>', '<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 3.2 Final//EN"><p>글<table>']) {
    assert.match(made(page).drawn, /^<!doctype html>\n<html lang="ko"/)
    assert.equal(body(page), '<p>글</p><table></table>')
  }
  assert.match(made('<html lang="en"><p>bread').drawn, /<html lang="en"/)
})

test('a picture goes where an address stands, and not into the words', () => {
  const { drawn, missing } = made('<style>p{background:url(asset:loaf.png)}</style><loaf-pic file="loaf.png"></loaf-pic><p>asset:loaf.png</p><img src="asset:crust.png">', { 'loaf-pic': '<img src="asset:{file}">' })
  assert.equal(drawn.split('data:image/png;base64,QQ==').length, 3)
  assert.match(drawn, />asset:loaf\.png</)
  assert.deepEqual(missing, ['crust.png'])
})

test('a photograph that is written out for a part is known by how it begins, however large it is', () => {
  const photo = `data:image/jpeg;base64,${'A'.repeat(8_000_000)}`, { drawn, parts } = made(`<loaf-pic file="${photo}"></loaf-pic>`, { 'loaf-pic': '<img src="{file}">' })
  assert.ok(drawn.includes(photo))
  assert.ok(parts.built.places['e1']!.given['file']!.length < 100)
})

test('a few parts that ask for more than a machine holds are refused, with the one that brings the most', () => {
  const NESTED = 40, CHAIN = 12, DEEP = 5000
  const refused = (html: string, parts: Parts, most: RegExp) => { assert.throws(() => made(html, parts), (problem: unknown) => problem instanceof TooMuch && most.test(problem.message)) }
  const chain = (length: number, holds: (next: string) => string) => Object.fromEntries(Array.from({ length }, (_, i) => [`a-${i}`, i + 1 < length ? holds(`a-${i + 1}`) : '<i>끝</i>']))
  refused('<two-of>'.repeat(NESTED), { 'two-of': '<p><slot></slot><slot></slot></p>' }, /\btwo-of\b/)
  refused('<a-0 t="빵"></a-0>', chain(CHAIN, next => `<${next} t="${'{t}'.repeat(10)}"></${next}>`), /\ba-\d/)
  // What is handed on and drawn nowhere takes room too, and so does a text without a hole.
  refused('<a-0><b>빵</b></a-0>', chain(NESTED, next => `<${next}><slot></slot><slot></slot></${next}>`), /\ba-\d/)
  refused('<day-card></day-card>'.repeat(400), { 'day-card': `<p>${'빵 '.repeat(30_000)}</p>` }, /\bday-card\b/)
  // Slots can stand in each other deeper than a function can call itself.
  assert.equal(body('<a-b></a-b>', { 'a-b': `<c-d>${'<slot>'.repeat(DEEP)}글${'</slot>'.repeat(DEEP)}</c-d>`, 'c-d': '<i><slot></slot></i>' }), '<i>글</i>')
})
