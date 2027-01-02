// What a release has for apps: the tree that is read from a page on one phone,
// the font files that are made for it, and the code that is written from both.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { copyFile, mkdir, mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { build } from 'esbuild'
import ts from 'typescript'
import { OTHER } from '../src/carry/begin.ts'
import { nativeOf } from '../src/carry/native.ts'
import type { Kit, Start } from '../src/carry/starts.ts'
import { compose } from '../src/compose.ts'
import { heldFont, toWoff2 } from '../src/cut.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import type { Area, LayoutBox, Style, Words } from '../src/eyes/layout.ts'
import { draw } from '../src/eyes/look.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import type { Family } from '../src/faces.ts'
import { withCustomFound } from '../src/fonts.ts'
import type { Loss } from '../src/loss.ts'
import { isAlike } from '../src/native/alike.ts'
import { drawnFrom } from '../src/native/drawn.ts'
import { gradientOf, groundOf } from '../src/native/grounds.ts'
import { ownFont } from '../src/native/own-font.ts'
import { ungridded } from '../src/native/plain.ts'
import { isStack, type Node, nodesIn, nodesOf, type Screen, turned, withEach } from '../src/native/screen.ts'
import { isChoice, isCovered, isOpening, liftOf } from '../src/native/seen.ts'
import { spaceOf } from '../src/native/spaces.ts'
import { screenOf } from '../src/native/tree.ts'
import { OTHER_WIDTHS } from '../src/native/widths.ts'
import { dressed } from '../src/native/typeface.ts'
import { isWords } from '../src/native/words.ts'
import { type Font, openFont } from '../src/sfnt.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { missedIn, waysTo } from './guided.ts'
import { areas, AT, awayFrom, laidAgain } from './native/relaid.ts'
import { browser, drawing, noFonts, start } from './program.ts'

const PAGE = `<style>
  * { box-sizing: border-box; margin: 0 }
  body { font: 16px/1.5 sans-serif; background: #faf3e6 }
  main { display: grid; gap: 24px; padding: 20px }
  h1 { font-size: 30px; line-height: 1.2; letter-spacing: -.02em; text-wrap: balance }
  h1 + p { margin-top: 12px }
  .row { display: flex; gap: 12px; align-items: center }
  .row b { flex: 1 }
  .dot { width: 36px; height: 36px; border-radius: 50%; background: #b06c34 }
  .wraps { display: flex; flex-wrap: wrap; gap: 8px 12px }
  .wraps i { width: 96px; height: 24px; background: #dca }
  .cells { display: grid; grid-template-columns: 2fr 1fr; gap: 10px }
  .cells p { padding: 10px; background: #fff }
  .cells p:first-child { grid-column: 1 / 3 }
  .card { position: relative; width: 60%; min-height: 80px; margin: 0 auto; padding: 12px 16px; border: 2px solid #b06c34 }
  .card s { position: absolute; right: -8px; bottom: 10%; width: 24px; height: 24px; background: #2b1a10 }
  .bars { display: flex; gap: 6px; min-width: 0 }
  .bars i { width: 40px; height: 10px; background: #2b1a10 }
  .ends { display: flex; justify-content: space-between; align-items: baseline }
  .ends big { font-size: 28px }
  .film { aspect-ratio: 16 / 9; background: #2b1a10 }
  .loaf { padding: 14px; background: #fff }
  mark { padding: 6px 10px; border-radius: 99px; background: #dca }
  .late { width: 120px; margin-left: auto; text-align: right }
  pre { overflow-x: auto; padding: 16px; font: 13px/1.6 monospace; background: #2b1a10; color: #faf3e6 }
  table { width: 100%; border-collapse: collapse }
  td { padding: 6px 0; border-top: 1px solid #dca }
  td:last-child { width: 80px; text-align: right }
  details { padding: 12px 0; border-top: 1px solid #dca }
  summary { display: flex; justify-content: space-between; font-weight: 700 }
  details p { margin-top: 8px; padding-left: 12px; border-left: 3px solid #b06c34 }
  footer { padding: 20px; background: #2b1a10; color: #faf3e6 }
  .tall, .even { display: grid; grid-template-columns: 1fr 1fr; gap: 10px }
  .tall { grid-auto-rows: minmax(64px, auto) }
  .even { grid-auto-rows: 1fr }
  .head { display: grid; grid-template-rows: 48px auto }
  .both { display: grid; gap: 4px; height: 100px }
  fieldset { display: grid; gap: 8px; min-width: 0; padding: 12px; border: 1px solid #dca }
  .pick { display: flex; flex-wrap: wrap; padding: 0; border: 0 }
  legend { margin-bottom: 6px; padding: 0 }
  .chip, .tag { display: grid; place-items: center }
  .chip { height: 44px }
  .tag { min-height: 44px }
  .mid { display: grid; place-content: center; min-height: 120px }
  .half { align-content: center; height: 90px }
  button { min-height: 44px; padding: 0 16px; border: 0; font: inherit }
  .write { padding: 12px; border: 1px solid #dca; font: inherit }
  .send, .halves, .reel { display: flex; gap: 10px }
  .send .write { width: 100% }
  .send button { flex: none }
  .send i { width: 44px; background: #b06c34 }
  textarea.write { display: block; width: 100%; resize: none }
  .halves p { width: 50% }
  .reel { overflow: hidden }
  .reel p { flex: 0 0 100% }
  :is(.tall, .even, .head, .both, .mid, .half, .halves, .reel) p, .chip, .tag { background: #fff }
  .group { border: 1px solid #b06c34; background: #fff }
  .group ul { margin: 0 0 -4px; padding: 0 12px; list-style: none }
  .group li { padding: 10px 0; border-bottom: 1px solid #b06c34 }
  .sums { display: grid; grid-template-columns: 1fr auto auto; gap: 8px 16px }
  .sums b { text-align: right }
</style>
<main>
  <header><h1>밤새 부푼 빵을 아침 여덟 시에 엽니다</h1><p>오늘은 식빵 마흔 개와 바게트 스무 개를 구웠습니다. 남은 빵은 저녁에 반값으로 팝니다.</p></header>
  <div class="row"><i class="dot"></i><b>느린 화덕</b><span>열림</span></div>
  <div class="wraps"><i></i><i></i><i></i><i></i></div>
  <div class="cells"><p>식빵은 내일도 굽습니다</p><p>바게트는 화요일과 목요일에만 굽습니다</p><p>둘</p></div>
  <div class="card">한 사람이 세 개까지<s></s></div>
  <div class="bars">${'<i></i>'.repeat(8)}</div>
  <div class="ends"><big>4,500원</big><small>한 개에</small></div>
  <div class="film"></div>
  <p class="left">오늘 남은 빵 <mark>12개</mark></p>
  <div class="loaf"><svg width="48" height="32" viewBox="0 0 48 32"><path d="M0 0h48v32H0z"/></svg><p>느린 화덕에서 구웠습니다</p>내일도 <mark>두 번</mark> 굽습니다<p>모레는 쉽니다</p></div>
  <p class="late">오전 여덟 시부터</p>
  <pre>{
  "bread": "a loaf that takes the whole night to rise", "left": 12
}</pre>
  <table><tr><td>식빵</td><td>40</td></tr><tr><td>바게트</td><td>20</td></tr></table>
  <section>
    <details open><summary>몇 시에 여나요?<b>−</b></summary><p>아침 여덟 시에 엽니다.</p></details>
    <details><summary>맡아 두나요?<b>+</b></summary><p>오후 두 시까지 맡아 둡니다. 그 뒤에는 저녁 손님에게 반값으로 팝니다.</p><p>단체는 사흘 전에 알려 주세요.</p></details>
  </section>
  <div class="tall"><p>호밀빵</p><p>식빵</p><p>바게트</p></div>
  <div class="even"><p>하나</p><p>둘<br>셋</p><p>넷<br>다섯<br>여섯</p></div>
  <div class="head"><p>식빵</p><p>바게트</p></div>
  <div class="both"><p>하나</p><p>둘</p></div>
  <fieldset><p>받는 날</p><div class="row"><i class="dot"></i><b>오늘</b><span>오전</span></div><p>내일은 오후에만 받습니다. 모레는 쉽니다.</p></fieldset>
  <fieldset class="pick"><legend>받는 때</legend><button>아침 여덟 시</button><button>낮 열두 시</button><button>저녁 여섯 시</button></fieldset>
  <fieldset><legend>전할 말</legend><p>문 앞에 두세요</p><p>초인종은 누르지 마세요</p></fieldset>
  <div class="chip">오늘</div><div class="tag">내일</div><button>예약하기</button>
  <div class="mid"><p>가운데</p><p>그 아래</p></div>
  <div class="half"><p>가운데</p><p>그 아래</p></div>
  <div class="send"><input class="write"><button>보내기</button></div>
  <div class="send"><input class="write"><i></i></div>
  <div class="send"><select class="write"><option>느린 화덕에서 구운 호밀빵</option></select><button>고르기</button></div>
  <label class="row"><b>포장</b><select><option>종이봉투</option><option selected>상자</option></select></label>
  <textarea class="write" rows="3"></textarea>
  <div class="halves"><p>식빵</p><p>바게트</p></div>
  <div class="reel"><p>오늘</p><p>내일</p></div>
  <section class="group"><ul><li>월요일</li><li>화요일</li></ul></section>
  <div class="sums"><span>호밀빵 반죽</span><b>62%</b><i>오늘 밤</i><span>식빵 반죽</span><b>8%</b><i>내일</i></div>
</main><footer><p>화요일은 쉽니다</p></footer>`

const withoutGrids = (screen: Screen): Screen => {
  const plain = (node: Node): Node => withEach(node.is === 'grid' ? ungridded(node, () => undefined) : node, plain)
  return turned(screen, plain)
}
const jobOf = (html: string) => ({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] })

test('what was read on one phone lies on every other as the page does there', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  const { screen } = screenOf(await hand.layout(jobOf(PAGE), frame), { frame, pictureAt: () => undefined })
  assert.deepEqual([screen.ground, screen.ends], ['#faf3e6', '#2b1a10'])
  for (const [what, tree] of [['with grids', screen], ['of rows and columns alone', withoutGrids(screen)]] as const) for (const width of ['360', '390', '430']) {
    const was = areas(await hand.layout(jobOf(PAGE), frameOf(width)), box => box.mark), is = areas(await hand.layout(jobOf(laidAgain(tree, false)), frameOf(width)), box => box.attributes[AT])
    assert.ok(is.size > 30, `only ${is.size} elements of the page are in the tree`)
    assert.deepEqual(awayFrom(was, is), [], `${what}, on ${width}`)
  }
})

test('words in a column that is as wide as they are stay on their line on a phone with larger letters', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390'), SIZE = 16, LARGER = 1.3
  t.after(() => eyes.close())
  const page = `<style>* { box-sizing: border-box; margin: 0 } body { font: ${SIZE}px/1.5 sans-serif } main { display: grid; grid-template-columns: 1fr auto; gap: 8px; padding: 20px } b { text-align: right; justify-self: stretch } i { justify-self: center }</style><main><span>빵</span><b>모두 62%</b><span>빵</span><i>내일 밤</i></main>`
  const { screen } = screenOf(await hand.layout(jobOf(page), frame), { frame, pictureAt: () => undefined }), larger = (node: Node): Node => withEach(node.is === 'words' ? { ...node, runs: node.runs.map(run => ({ ...run, type: { ...run.type, size: run.type.size * LARGER, lead: run.type.lead * LARGER } })) } : node, larger)
  const tree = turned(withoutGrids(screen), larger), is = areas(await hand.layout(jobOf(laidAgain(tree, false)), frame), box => box.attributes[AT])
  assert.deepEqual(nodesOf(tree).flatMap(node => (node.is === 'words' ? [Math.round(is.get(`the words of ${node.mark}`)!.h / (SIZE * 1.5 * LARGER))] : [])), [1, 1, 1, 1])
})

/** The screen once somebody has turned everything on it that opens and closes. */
function turnedAbout(screen: Screen): Screen {
  const other = { open: 'closed', closed: 'open' } as const
  const inTitle = (node: Node): Node => { const { instead, ...own } = node; return instead ? { ...instead.node, instead: { while: other[instead.while], node: own as Node } } : withEach(node, inTitle) }
  const turn = (node: Node): Node => { const all = withEach(node, turn); return isStack(all) && all.folds ? { ...all, folds: other[all.folds], kids: all.kids.map((kid, i) => (i ? kid : inTitle(kid))) } : all }
  return turned(screen, turn)
}
const boxesIn = (box: LayoutBox): readonly LayoutBox[] => [box, ...box.kids.flatMap(kid => (isWords(kid) ? [] : boxesIn(kid)))]
const isTitle = (kid: LayoutBox | Words): boolean => !isWords(kid) && kid.tag === 'summary'
/** All that lies elsewhere than on the page where it is the other way, once somebody has turned everything on the screen. Nobody can see how something lies that is closed, or how far the words in there reach. */
async function awayOnceTurned(from: Screen, to: LayoutBox, lay: (html: string) => Promise<LayoutBox>, isLeftOut: (box: LayoutBox) => boolean = () => false): Promise<readonly string[]> {
  const isShut = ({ tag, attributes }: LayoutBox): boolean => tag === 'details' && attributes['open'] === undefined
  const unseen = new Set(boxesIn(to).filter(isShut).flatMap(({ kids }) => kids.filter(kid => !isTitle(kid))).flatMap(kid => (isWords(kid) ? [] : boxesIn(kid)))), isOut = (box: LayoutBox): boolean => unseen.has(box) || isLeftOut(box)
  const without = new Set(boxesIn(to).flatMap(box => [...(isOut(box) ? [box.mark] : []), ...(isOut(box) || boxesIn(box).some(isShut) ? [`the words of ${box.mark}`] : [])]))
  const is = areas(await lay(laidAgain(turnedAbout(from), false)), box => box.attributes[AT]), seen = new Map([...is].filter(([mark]) => !without.has(mark)))
  assert.ok(seen.size > 15, `only ${seen.size} elements of the page are in the tree`)
  return awayFrom(areas(to, box => box.mark), seen)
}

test('a page that was read with its parts closed is the same as one that was read with them open, once somebody opens them, and the other way', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  // The browser draws a triangle. Or the styles write a sign, turn an arrow, draw a line with room around it, show one of two words, let something come in, or keep other room free once it is open. Of two that have one name no more than one is open.
  const folds = (how: string, title: string, rest = '<p>아침 여덟 시에 엽니다.</p>', more = '') => `<details class="${how}"${more}><summary>${title}</summary>${rest}</details>`
  const page = (isOpen: boolean) => { const open = isOpen ? ' open' : '', shut = isOpen ? '' : ' open'; return jobOf(`<style>
    * { box-sizing: border-box; margin: 0 } body { font: 16px/1.5 sans-serif } main { display: grid; gap: 16px; padding: 20px } details:not(.plain) > summary { list-style: none }
    .sign > summary { display: flex; justify-content: space-between; align-items: center } .sign > summary::after { content: "+"; font-size: 22px } .sign[open] > summary::after { content: "−" }
    .arrow > summary { display: flex; gap: 12px; align-items: center } .arrow > summary::after { content: ""; width: 10px; height: 10px; border-right: 2px solid #b06c34; border-bottom: 2px solid #b06c34; transform: rotate(45deg); transition: transform .2s } .arrow[open] > summary::after { transform: rotate(225deg); margin-bottom: -4px }
    .lined { padding: 8px 8px 0; border: 1px solid #dca; border-radius: 4px } .lined > summary { margin: -8px -8px 0; padding: 8px; font-weight: 700 } .lined[open] { padding-bottom: 8px } .lined[open] > summary { margin-bottom: 8px; border-bottom: 1px solid #dca; background: #faf3e6 }
    .inset[open] { padding: 0 16px 16px } .roomy { padding: 12px 16px } .roomy[open] { padding: 4px 0 0 8px }
    .worded[open] .shut, .worded:not([open]) .open { display: none } .placed > summary { position: relative; padding-right: 32px } .placed > summary::after { content: "+"; position: absolute; top: 0; right: 4px } .placed[open] > summary::after { content: "−"; color: #b06c34 }
    @keyframes come { from { opacity: 0; translate: 0 8px } } .comes[open] > p, .comes[open] b { animation: come .3s } .comes b { color: #b06c34 } .comes[open] b { color: #2b1a10 } .closer > summary { margin-block: -6px } .closer[open] > summary { margin-bottom: 0 } .kept > p { margin-bottom: 14px }
  </style><main>
    ${folds('plain', '몇 시에 여나요?', undefined, open)}${folds('sign', '맡아 두나요?', '<p>오후 두 시까지 맡아 둡니다.</p><p>그 뒤에는 저녁 손님에게 반값으로 팝니다.</p>', open)}${folds('arrow', '오는 길', undefined, open)}${folds('lined', '지켜 주세요', undefined, open)}
    ${folds('worded', '<span class="shut">펼치기</span><span class="open">접기</span>', undefined, open)}${folds('placed', '남은 빵', undefined, open)}${folds('comes', '오늘의 <b>빵</b>', undefined, open)}${folds('closer', '쉬는 날', undefined, open)}${folds('kept', '예약', undefined, open)}${folds('inset', '알레르기', undefined, open)}${folds('roomy', '단체 주문', undefined, open)}
    ${folds('sign', '주문', folds('sign', '더 보기', undefined, open), open)}${folds('sign', '포장', undefined, ` name="one"${open}`)}${folds('sign', '배달', undefined, ` name="one"${shut}`)}
  </main>`) }
  const read = async (isOpen: boolean) => { const layout = await hand.layout(page(isOpen), frame), { screen, lost } = screenOf(layout, { frame, pictureAt: () => undefined }); return { layout, screen, lost } }
  const closed = await read(false), open = await read(true)
  for (const [from, to] of [[closed, open], [open, closed]] as const) {
    const about = turnedAbout(from.screen)
    assert.deepEqual(from.lost, [])
    assert.ok(isAlike(about.body, to.screen.body), JSON.stringify([about.body, to.screen.body], null, 1))
    assert.deepEqual(await awayOnceTurned(from.screen, to.layout, html => hand.layout(jobOf(html), frame)), [])
  }
})

test('what comes after a part is as far below it as on the page once that opens or closes', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  // What the last thing in a part keeps below itself goes through the end of that, unless there is a line. In the last part another one is at the end.
  const page = (isOpen: boolean) => { const open = isOpen ? ' open' : '', part = (how: string, more = '') => `<details class="${how}"${open}><summary>쉬는 날</summary><p>월요일</p>${more}</details><b>호밀빵</b>`; return jobOf(`<style>
    * { box-sizing: border-box; margin: 0 } body { font: 16px/1.5 sans-serif; padding: 20px } summary { list-style: none } b { display: block } p { margin-bottom: 14px }
    .far > summary { margin-bottom: 10px } .far > p { margin: 0 } .near > summary { margin-bottom: -6px } .near[open] > summary { margin-bottom: 4px } .lined { border-bottom: 1px solid #dca }
  </style>${part('plain')}${part('far')}${part('near')}${part('lined')}${part('deep', `<details${open}><summary>더 보기</summary><p>화요일</p></details>`)}`) }
  const closed = await hand.layout(page(false), frame), open = await hand.layout(page(true), frame)
  for (const [from, to] of [[closed, open], [open, closed]] as const) {
    const { screen, lost } = screenOf(from, { frame, pictureAt: () => undefined })
    assert.deepEqual(lost, [])
    // What goes through the end of a part is in it in an app.
    assert.deepEqual(await awayOnceTurned(screen, to, html => hand.layout(jobOf(html), frame), ({ tag }) => tag === 'details'), [])
  }
})

test('only what changes of a title is there twice, and somebody is told of what an app does not change with it', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390')
  t.after(() => eyes.close())
  const layout = await openHand(eyes, noFonts).layout(jobOf(`<style>
    * { margin: 0 } body { font: 16px/1.5 sans-serif } summary { list-style: none } details { position: relative } .signed > summary { display: flex; gap: 8px } .signed > summary::after { content: "+" } .signed[open] > summary::after { content: "−" }
    .hung > summary::after { content: "+"; position: absolute; right: 0 } .hung[open] > summary::after { content: "−" } .typed[open] > summary { background: #faf3e6 } .framed[open] { background: #faf3e6 } .edged { border: 4px solid #dca } .edged[open] { border: 0 } .moved[open] { margin: 0 8px }
  </style><details><summary>몇 시에 여나요?</summary><p>아침 여덟 시에 엽니다.</p></details><details class="signed"><summary><b>맡아 두나요?</b><i>오후 두 시까지</i></summary><p>네.</p></details>
  <details class="hung"><summary>오는 길</summary><p>버스 정류장 앞입니다.</p></details><details class="typed"><summary><input aria-label="이름"></summary><p>민지</p></details><details class="framed"><summary>쉬는 날</summary><p>월요일</p></details>
  <details class="edged"><summary>남은 빵</summary><p>세 개</p></details><details class="moved"><summary>포장</summary><p>종이 봉투</p></details>`), frame)
  const { screen, lost } = screenOf(layout, { frame, pictureAt: () => undefined }), titles = nodesOf(screen).filter(isStack).flatMap(({ folds, kids: [title] }) => (folds && title ? [title] : []))
  assert.deepEqual(titles.map(title => nodesIn(title).flatMap(({ instead }) => (instead ? [instead.node.is === 'words' && instead.node.runs.map(({ text }) => text).join('')] : []))), [[], ['−'], [], [], [], [], []])
  const told = boxesIn(layout).filter(({ tag, attributes }) => tag === 'details' && /^(?:hung|typed|framed|edged|moved)$/.test(attributes['class'] ?? '')).map(({ mark }) => mark)
  assert.deepEqual(lost.map(({ what }) => what.split(':')[0]), told)
})

/** The code for apps of a page with no pictures, and no fonts of its own. */
const codeOf = async (layout: LayoutBox, frame: ReturnType<typeof frameOf>) => (await nativeOf({ name: 'slow-bread', phone: { frame, layout, others: [], fonts: withCustomFound({ find: async () => undefined, licence: async () => undefined }, []) }, values: undefined, pictures: new Map(), svgs: new Map() })).files

test('what opens over a page is told from what stands on it, and lies where it does once it is open', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  const page = (open: string) => jobOf(`<style>
    * { margin: 0 } body { font: 16px/1.5 sans-serif } summary { list-style: none } header { display: flex; justify-content: space-between } details, .card { position: relative } header summary { width: 44px; height: 44px }
    nav { position: absolute; width: 140px; background: #fff } .said nav { top: 48px; right: 0 } .below nav { top: 100%; left: 0; margin-top: 4px } .reckoned nav { top: calc(100% + 6px); right: 0 } .above nav { bottom: 100%; left: 0; margin-bottom: 8px }
    .line { text-align: center } .line summary { display: inline-flex; padding: 0 8px } .card details { position: static } .card b { position: absolute; top: 0; right: 0 }
  </style><header>${['said', 'below', 'reckoned', 'above'].map(how => `<details class="${how}"${open}><summary>메뉴</summary><nav><p>빵 목록</p><p>오는 길</p></nav></details>`).join('')}</header>
  <section class="card"><details${open}><summary>남은 빵</summary><p>저녁에 반값입니다.</p><b>열두 개</b></details></section><section class="line"><details class="below"${open}><summary>오늘의 빵</summary><nav><p>밤빵</p></nav></details></section>`)
  const end = { px: 0 }, beyond = (and: number) => ({ part: 1, and }), menus = [{ top: { px: 48 }, right: end }, { top: beyond(4), left: end }, { top: beyond(6), right: end }, { bottom: beyond(8), left: end }].map(from => ({ opens: true, from })), ofLine = { opens: true, from: { top: beyond(4), left: end } }
  // What only its own part shows, and lies on something around that, is opened by nobody.
  for (const [open, others, outcome] of [['', [], 'dropped'], [' open', [{ opens: undefined, from: { top: { px: 0 }, right: { px: 0 } } }], 'approximated']] as const) {
    const layout = await hand.layout(page(open), frame), { screen, lost } = screenOf(layout, { frame, pictureAt: () => undefined })
    assert.deepEqual(nodesOf(screen).flatMap(({ over }) => over.map(({ opens, from }) => ({ opens, from }))), [...menus, ...others, ofLine])
    assert.deepEqual(lost.map(one => one.outcome), [outcome])
    // Nobody opens it beside a title that stands in a line.
    const inLine = nodesOf(screen).filter(isStack).findLast(isOpening)!
    assert.deepEqual([inLine.across, inLine.kids.map(({ width }) => width.is)], ['center', ['hug']])
    // Any of those beside each other lies over all that come after it, and they open as well. So does the header, and what is lifted in the last of them stays below that.
    const holding = (many: number) => nodesOf(screen).filter(isStack).find(one => one.kids.length === many)!, liftsOf = (many: number) => { const { kids } = holding(many); return kids.map((_, i) => liftOf(kids, i)) }
    assert.deepEqual([liftsOf(4), liftsOf(3)], [[3, 2, 1, 0], [1, undefined, 0]])
    // A menu hangs over the edges of what holds its title, unless all is cut off there.
    const header = holding(4)
    assert.deepEqual([header, { ...header, look: { ...header.look, cuts: true } }, { ...header, kids: [] }].map(isCovered), [true, false, false])
    // React Native takes a share for one of the room that a box was offered, so what is placed by one lies in what is just as large as its box.
    const native = (await codeOf(layout, frame)).get('react-native/SlowBreadScreen.tsx') as string, shares = [...native.matchAll(/^ {2}(\w+): \{[^}]*'[\d.]+%'/gm)].map(([, name]) => name!)
    assert.ok(shares.length > 0 && shares.every(name => new RegExp(`styles\\.cover}>\\s+<\\w+ style=\\{styles\\.${name}}`).test(native)), native)
  }
})

test('React Native has room for all the words of what hangs on something narrower', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390')
  t.after(() => eyes.close())
  const layout = await openHand(eyes, noFonts).layout(jobOf(`<style>* { margin: 0 } body { font: 15.3px/1.5 sans-serif } p { position: relative; width: 40px } b { position: absolute; top: 100%; right: 0 } .whole b { white-space: nowrap }</style>
    <p class="whole">bun<b>two small loaves</b></p><p>bun<b>gingerbread loaves</b></p>`), frame)
  const needs = nodesOf(screenOf(layout, { frame, pictureAt: () => undefined }).screen).flatMap(({ over }) => over.map(({ node }) => node.at!.w)), native = (await codeOf(layout, frame)).get('react-native/SlowBreadScreen.tsx') as string
  const lines = native.split('\n'), depth = (line: string) => line.search(/\S/), widthOf = (name: string) => Number(new RegExp(`^ {2}${name}: \\{[^}]*?\\b(?:minW|w)idth: ([\\d.]+)`, 'm').exec(native)?.[1])
  /** How wide the nearest thing around some words is, of those that say it. */
  const roomFor = (words: string): number | undefined => {
    const own = lines.findIndex(line => line.includes(`>${words}<`)), around = lines.slice(0, own).reduceRight((taken, line) => (depth(line) < depth(taken.at(-1)!) ? [...taken, line] : taken), [lines[own]!])
    return around.map(line => widthOf(/styles\.(\w+)/.exec(line)?.[1] ?? '')).find(width => width > 0)
  }
  // Android asks for whole pixels, and leaves out the last of some words that have less than that.
  const rooms = ['two small loaves', 'gingerbread loaves'].map(roomFor)
  assert.deepEqual(rooms.map((room, i) => room !== undefined && Number.isInteger(room) && room > needs[i]!), [true, true], `${rooms.join(', ')} for ${needs.join(', ')}\n${native}`)
})

test('a line goes along the words that have it, and along no space beside them', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390')
  t.after(() => eyes.close())
  const read = await openHand(eyes, noFonts).layout(jobOf('<p><a href="#">빵 목록</a> <s style="text-decoration-color: #b06c34">4,500원</s> 4,000원</p>'), frame), runs: unknown[] = []
  const see = (node: Node): Node => { if (node.is === 'words') for (const { text, type } of node.runs) runs.push([text, type.lined?.is, type.lined?.ink]); return withEach(node, see) }
  turned(screenOf(read, { frame, pictureAt: () => undefined }).screen, see)
  assert.deepEqual(runs, [['빵 목록', 'under', undefined], [' ', undefined, undefined], ['4,500원', 'through', '#b06c34'], [' 4,000원', undefined, undefined]])
})

test('what the styles draw before and after words is as large as its edges make it', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  // Where nobody asks for `border-box`, an edge comes beside the size that was asked for.
  const read = await hand.layout(jobOf(`<style>
    * { margin: 0 } body { font: 16px/1.5 sans-serif; padding: 20px } h2::before { content: ""; display: block; width: 40px; margin-bottom: 8px; border-top: 6px solid #b06c34 }
    p { display: flex; gap: 12px; align-items: center } p::after { content: ""; width: 10px; height: 10px; border: solid #b06c34; border-width: 0 2px 2px 0; transform: rotate(45deg) }
  </style><h2>호밀빵</h2><p>오는 길</p>`), frame), { screen } = screenOf(read, { frame, pictureAt: () => undefined }), again = await hand.layout(jobOf(laidAgain(screen, false)), frame)
  assert.deepEqual(awayFrom(areas(read, box => box.mark), areas(again, box => box.attributes[AT])), [])
  // An arrow turns about its middle.
  assert.deepEqual(nodesOf(screen).flatMap(({ look }) => (look.turn ? [look.turn.about] : [])), [{ x: 0.5, y: 0.5 }])
})

test('words that go on in another line begin beside what stands before them', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  const seen = (box: LayoutBox): readonly Words[] => box.kids.flatMap(kid => (isWords(kid) ? (kid.at ? [kid] : []) : seen(kid)))
  const page = jobOf('<style>p { font: 16px/1.5 sans-serif } i { display: inline-block; width: 8px; height: 8px; margin-right: 6px; background: #b06c34 }</style><p><i></i>점 하나로 시작하는 긴 글이에요. 줄이 바뀌면 둘째 줄은 점 아래에서 시작해요.</p>'), read = await hand.layout(page, frame)
  const [was] = seen(read), [is] = seen(await hand.layout(jobOf(laidAgain(screenOf(read, { frame, pictureAt: () => undefined }).screen, false)), frame))
  assert.ok(was!.rows > 1 && was!.from! > was!.at!.x + 8, 'the page has a line below the dot')
  assert.deepEqual([is!.at!.x, is!.at!.y].map(Math.round), [was!.from!, was!.at!.y].map(Math.round))
})

/** The drawings of a page, as they go to the apps. */
const drawn = (box: LayoutBox): readonly string[] => [...(box.drawing === undefined ? [] : [box.drawing]), ...box.kids.flatMap(kid => (isWords(kid) ? [] : drawn(kid)))]

test('how much one sees of a colour of a drawing is said beside it', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const read = await openHand(eyes, noFonts).layout(jobOf('<svg viewBox="0 0 40 40" width="40" height="40" style="color: rgba(176, 108, 52, .4)"><g fill="currentColor"><circle r="16"/><circle r="8" fill-opacity=".5"/></g><path d="M8 20H32" stroke="rgba(43, 26, 16, .6)"/></svg>'), frameOf('390'))
  // A stroke has from its group what it does not say itself.
  assert.deepEqual(drawn(read).flatMap(svg => [...svg.matchAll(/\s((?:fill|stroke)(?:-opacity)?)="([^"]+)"/g)].map(([, what, is]) => `${what}: ${is}`)), ['fill: #b06c34', 'fill-opacity: 0.4', 'fill-opacity: 0.2', 'stroke: #2b1a10', 'stroke-opacity: 0.6'])
})

test('the dashes of a line are as long as one sees them, however long its author takes it to be', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const read = await openHand(eyes, noFonts).layout(jobOf(`<style>.drawn { stroke-dasharray: 1; stroke-dashoffset: .25 }</style><svg viewBox="0 0 40 20" width="80" height="40" fill="none" stroke="#2b1a10"><path class="drawn" pathLength="1" d="M0 5H40"/><g stroke-dasharray="25 5"><path pathLength="100" d="M0 15H40"/></g></svg>`), frameOf('390'))
  assert.deepEqual(drawn(read).flatMap(svg => [...svg.matchAll(/<path[^>]*>/g)].map(([path]) => [...path.matchAll(/(pathLength|dash\w+)="([^"]+)"/g)].map(([, what, is]) => `${what}: ${is}`))), [['dasharray: 30, 40'], ['dasharray: 10, 2']])
})

test('a line that draws itself is there once it has, and nothing of it before', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!)
  t.after(() => eyes.close())
  const svg = (inside: string) => `<svg viewBox="0 0 40 40" width="40" height="40" fill="none" stroke="#2b1a10" stroke-linecap="round">${inside}</svg>`, tick = 'M4 12L9 17L20 6', bow = 'M4 20A16 16 0 0 1 36 20'
  const all = drawn(await openHand(eyes, noFonts).layout(jobOf([
    ...[tick, bow].map(d => svg(`<path pathLength="1" stroke-dasharray="1" d="${d}"/>`)),
    ...[tick, bow].map(d => svg(`<path pathLength="1" stroke-dasharray="1" stroke-dashoffset="1" d="${d}"/>`)),
    svg(`<g stroke-dasharray="22.6274" stroke-dashoffset="22.6274"><path d="${tick}"/><path stroke-dashoffset="0" d="${tick}"/></g>`),
    svg(`<path pathLength="100" stroke-dasharray="72 28" d="${bow}"/>`),
  ].join('')), frameOf('390')))
  assert.deepEqual(all.slice(0, 5).map(svg => drawnFrom(svg).shapes.map(({ path }) => path)), [[tick], [bow], [], [], [tick]])
  // The rest of the last one is a gap, however long a toolkit takes the line to be.
  assert.equal(drawnFrom(all[5]!).shapes[0]!.path.match(/M/g)!.length, 1)
})

test('a drawing is as large as the place where it is drawn, whatever room and edge it has around it', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), stills: Pixels[] = [], line = '<path d="M0 0H20V10H0z"'
  t.after(() => eyes.close())
  const { screen } = screenOf(await openHand(eyes, noFonts).layout(jobOf(`<style>svg { padding: 4px 10px 6px 22px; border: 2px solid #b06c34; width: 60%; box-sizing: content-box } .whole { box-sizing: border-box; height: 60px } .fired { filter: url(#clay) }</style>
    <svg viewBox="0 0 20 10">${line}/></svg><svg class="whole" viewBox="0 0 20 10">${line}/></svg><svg class="whole">${line}/></svg>
    <svg viewBox="0 0 20 10"><filter id="clay"><feFlood flood-color="#b06c34"/></filter>${line} class="fired"/></svg>`), frame), { frame, pictureAt: address => { stills.push(readPng(Buffer.from(address.split(',')[1]!, 'base64'))); return 'clay.png' } })
  const shown = nodesOf(screen).filter(node => node.is === 'drawing' || node.is === 'picture'), own = (svg: string, side: string) => Number(new RegExp(`\\s${side}="([\\d.]+)"`).exec(svg)![1])
  const places = shown.map(({ at, pad }) => [at!.w - pad.left - pad.right, at!.h - pad.top - pad.bottom]), sizes = shown.flatMap(node => (node.is === 'drawing' ? [[own(node.svg, 'width'), own(node.svg, 'height')]] : stills.map(({ width, height }) => [width / 3, height / 3])))
  assert.equal(places.length, 4)
  for (const [i, place] of places.entries()) assert.ok(place.every((side, k) => Math.abs(side - sizes[i]![k]!) < 0.4), `${place} is where one of ${sizes[i]} is drawn`)
  // Without a viewBox a px of the drawing is one of the page.
  assert.deepEqual(/viewBox="([^"]+)"/.exec((shown[2] as { readonly svg: string }).svg)![1]!.split(' ').slice(2).map(Number), sizes[2])
})

test('a drawing has with it what it takes from another one of the page', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), found: string[] = []
  t.after(() => eyes.close())
  const walk = (box: LayoutBox): void => { if (box.drawing !== undefined) found.push(box.drawing); for (const kid of box.kids) if (!isWords(kid)) walk(kid) }
  walk(await openHand(eyes, noFonts).layout(jobOf(`<svg width="0" height="0"><path id="loaf" d="M10 5H30V35H10z"/><clipPath id="inLoaf"><use href="#loaf" x="5"/></clipPath></svg>
    <svg viewBox="0 0 40 40" width="40" height="40"><g clip-path="url(#inLoaf)"><path d="M0 0H40V40H0z"/></g></svg>`), frameOf('390')))
  const alone = await draw(eyes, `<!doctype html><style>body { margin: 0 } svg { display: block }</style>${found.at(-1)!}`)
  await alone.wants(frameOf('390'))
  const { data, channels, width } = await alone.pixels({ x: 0, y: 0, width: 40, height: 40 })
  // The clip lies from 15 to 35. Without it all would be black, and with nothing in it all would be white.
  assert.deepEqual([5, 20, 30, 38].map(x => data[(20 * width + x) * channels]! < 128), [false, true, true, false])
})

/** The first point at which two pictures are not the same. Node writes out all that differs in what it holds against each other, and of two pictures that is more than a machine has room for. */
const firstApart = ({ data, channels, width }: Pixels, other: Pixels): readonly number[] | undefined => { const at = Math.floor(data.findIndex((one, i) => one !== other.data[i]) / channels); return at < 0 ? undefined : [at % width, Math.floor(at / width)] }

test('a drawing looks alone as it does on its page, whatever the styles do to its strokes and to those that come again', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), found: string[] = [], bare = '<style>body { margin: 0 } svg { display: block }</style>'
  t.after(() => eyes.close())
  const page = `${bare}<style>
    .rows use { stroke-width: 4; transform: translateX(2px) } .rows use:nth-of-type(odd) { stroke: #b06c34 } .rows use:nth-of-type(even) { stroke: #5c7a3d }
    .hand { transform: rotate(90deg); transform-origin: 50% 50% } .lid { rotate: 90deg; transform-box: fill-box; transform-origin: center } .foot { transform: none }</style>
    <svg viewBox="0 0 40 40" width="80" height="80"><defs><path id="row" d="M0 4H16"/></defs><g class="rows"><use href="#row"/><use href="#row" y="6"/><use href="#row" y="12"/></g>
    <path class="hand" d="M22 2H38V6H22z"/><path class="lid" d="M4 26H16V30H4z"/><path class="foot" transform="translate(9 9)" d="M22 32H28V38H22z"/><path transform="rotate(45 24 24)" d="M20 20H28V28H20z"/>
    <svg x="18" y="2" width="12" height="12" viewBox="0 0 6 6"><path class="hand" d="M0 0H4V2H0z"/></svg></svg>`
  const walk = (box: LayoutBox): void => { if (box.drawing !== undefined) found.push(box.drawing); for (const kid of box.kids) if (!isWords(kid)) walk(kid) }
  walk(await openHand(eyes, noFonts).layout(jobOf(page), frame))
  const seen = await Promise.all([page, `${bare}${found[0]!}`].map(async html => { const one = await draw(eyes, `<!doctype html>${html}`); await one.wants(frame); return one.pixels({ x: 0, y: 0, width: 80, height: 80 }) }))
  assert.deepEqual(firstApart(seen[0]!, seen[1]!), undefined)
  // Somebody who reads the file finds a turn as it was written, unless the styles say another.
  assert.deepEqual([...found[0]!.matchAll(/ transform="([^"]+)"/g)].map(m => m[1]!).filter(turn => !turn.startsWith('matrix')).toSorted(), ['rotate(45 24 24)', 'translate(0 12)', 'translate(0 6)'])
})

test('what is drawn again has the colour of the place where it is drawn, however deep it lies, and nothing is drawn within itself', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), found: string[] = [], bare = '<style>body { margin: 0; color: #2b1a10 } svg { display: block }</style>'
  t.after(() => eyes.close())
  // A loaf of its own colour among some that have it from a row, one that is seen and drawn again, and one that something is filled with. A symbol says itself how it is drawn, and the page by its name what is in it. What moves one does so in the room where it is drawn.
  const page = `${bare}<style>#lined { translate: 0 2px } #lined > use { color: #5c7a3d } #gone { display: none }</style><svg viewBox="0 0 60 60" width="120" height="120"><defs><path id="crust" fill="currentColor" d="M0 0H8V8H0z"/><g id="loaf"><use href="#crust"/><path fill="#faf3e6" d="M3 3H5V5H3z"/></g>
      <g id="row"><use href="#loaf" color="#b06c34"/><use href="#loaf" x="12" color="#5c7a3d"/><use href="#loaf" x="24"/></g><symbol id="round" viewBox="0 0 8 8"><use href="#loaf"/></symbol>
      <pattern id="shelf" color="#5c7a3d" width="12" height="12" patternUnits="userSpaceOnUse"><use href="#loaf"/></pattern>
      <path id="dot" fill="currentColor" d="M0 0H2V2H0z"/><symbol id="lined" viewBox="0 0 8 8" fill="none" stroke="currentColor"><path d="M1 1H7V7H1z"/><use href="#dot" x="3" y="3"/></symbol>
      <symbol id="nest" viewBox="0 0 8 8" transform="translate(2 2)"><g id="egg"><path fill="#8a3b12" d="M0 0H2V2H0z"/><use href="#egg" x="4"/></g></symbol><symbol id="gone"><use href="#crust"/></symbol></defs>
    <use href="#row"/><use href="#row" y="12" color="#8a3b12"/><g id="seen"><use href="#loaf" y="24"/></g><use href="#seen" x="12" color="#b06c34"/><use href="#round" x="36" width="16" height="16" color="#8a3b12"/>
    <use href="#lined" x="30" y="20" width="12" height="12" color="#b06c34"/><use href="#nest" x="44" y="20" width="12" height="12"/><use href="#gone" x="30" y="6"/>
    <path color="#8a3b12" fill="url(#shelf)" d="M0 36H60V60H0z"/></svg>`
  const knot = '<svg viewBox="0 0 9 9" width="9" height="9"><symbol id="knot"><path d="M0 0h1"/><use href="#knot"/><use href="#knot" x="1"/></symbol><use href="#knot"/><g id="braid"><path d="M0 2h1"/><use href="#braid" x="1"/></g></svg>'
  const walk = (box: LayoutBox): void => { if (box.drawing !== undefined) found.push(box.drawing); for (const kid of box.kids) if (!isWords(kid)) walk(kid) }
  walk(await openHand(eyes, noFonts).layout(jobOf(`${page}${knot}`), frame))
  const seen = await Promise.all([page, `${bare}${found[0]!}`].map(async html => { const one = await draw(eyes, `<!doctype html>${html}`); await one.wants(frame); return one.pixels({ x: 0, y: 0, width: 120, height: 120 }) })), { data, channels, width } = seen[0]!
  assert.deepEqual(firstApart(seen[0]!, seen[1]!), undefined)
  assert.deepEqual([[2, 2], [26, 2], [50, 2], [2, 26], [50, 26], [2, 50], [26, 50], [74, 2], [2, 74], [72, 47], [72, 56], [94, 46], [106, 46]].map(([x, y]) => `#${Buffer.from(data.subarray((y! * width + x!) * channels, (y! * width + x!) * channels + 3)).toString('hex')}`), ['#b06c34', '#5c7a3d', '#2b1a10', '#b06c34', '#8a3b12', '#2b1a10', '#b06c34', '#8a3b12', '#5c7a3d', '#b06c34', '#5c7a3d', '#8a3b12', '#ffffff'])
  assert.equal(found[1]!.match(/<path/g)!.length, 2)
})

test('a drawing with what not every phone draws is a picture of what the browser shows, also where a style sheet asks for that', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), pictures: Pixels[] = []
  t.after(() => eyes.close())
  // Each of the two strokes would be black without its filter, and the last drawing empty without its pattern.
  const read = await openHand(eyes, noFonts).layout(jobOf(`<style>.fired { filter: url(#clay) }</style>
    <svg viewBox="0 0 40 20" width="80" height="40"><filter id="clay" x="0" y="0" width="1" height="1" color-interpolation-filters="sRGB"><feFlood flood-color="#b06c34"/></filter><path filter="url(#clay)" d="M0 0H10V20H0z"/><path class="fired" d="M30 0H40V20H30z"/></svg>
    <svg viewBox="0 0 9 9" width="24" height="24"><path d="M1 1h7"/></svg>
    <svg viewBox="0 0 40 20" width="80" height="40"><pattern id="stripes" width="30" height="20" patternUnits="userSpaceOnUse"><path d="M0 0H10V20H0z" fill="#b06c34"/></pattern><path d="M0 0H40V20H0z" fill="url(#stripes)"/></svg>`), frame)
  const { screen, lost } = screenOf(read, { frame, pictureAt: address => { pictures.push(readPng(Buffer.from(address.split(',')[1]!, 'base64'))); return 'clay.png' } })
  assert.deepEqual(nodesOf(screen).flatMap(node => (node.is === 'picture' ? [`${node.picture} ${node.fit}`] : node.is === 'drawing' ? ['drawing'] : [])), ['clay.png fill', 'drawing', 'clay.png fill'])
  assert.equal(pictures.length, 2)
  for (const { width, height, channels, data } of pictures) {
    const at = (x: number, y: number) => [...data.subarray((y * width + x) * channels, (y * width + x + 1) * channels)]
    assert.deepEqual([width, height, at(30, 60), at(120, 60), at(210, 60)], [240, 120, [176, 108, 52, 255], [0, 0, 0, 0], [176, 108, 52, 255]])
  }
  assert.deepEqual(lost.map(({ what }) => what.replace(/^\w+: /, '')), ['a drawing with a filter', 'a drawing with a pattern'])
})

test('a control keeps its name and its state, and words that nobody sees are said by what they are for or told of', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), marks = new Map<string, string>()
  t.after(() => eyes.close())
  const read = await openHand(eyes, noFonts).layout(jobOf(`<style>.unseen { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%) } input::placeholder { color: #b06c34; opacity: .4; transition: color 1s }</style>
    <label for="many">빵 개수</label><input id="many" type="range" min="5" max="40" step="5" value="20"><label><input type="checkbox" checked>포장</label>
    <p id="phone">전화번호</p><input aria-labelledby="phone" placeholder="010-0000-0000"><button><span class="unseen">장바구니에서</span>빼기</button><details><summary aria-label="빵 메뉴" style="list-style: none">···</summary><p>호밀빵</p></details>
    <section><h2 class="unseen">화덕</h2><p>오늘은 쉽니다</p></section><video width="320" height="180"></video><progress></progress><input type="password" title="비밀번호">`), frame)
  const walk = (box: LayoutBox): void => { marks.set(box.tag, box.mark!); if (box.attributes['type'] === 'range') marks.set('range', box.mark!); for (const kid of box.kids) if (!isWords(kid)) walk(kid) }
  walk(read)
  const { screen, lost } = screenOf(read, { frame, pictureAt: () => undefined }), nodes = nodesOf(screen)
  assert.deepEqual(nodes.flatMap(node => (node.is === 'field' ? [[node.kind, node.means.label, node.value, node.on, node.ends]] : [])), [['range', '빵 개수', '20', false, [5, 40]], ['check', '포장', 'on', true, undefined], ['text', '전화번호', '', false, undefined], ['password', '비밀번호', '', false, undefined]])
  assert.deepEqual(nodes.flatMap(node => (node.is === 'field' && node.hint ? [[node.hint, node.hintInk]] : [])), [['010-0000-0000', '#b06c3466']])
  // What opens something is pressed as a button is, and nothing in it is read beside its name either.
  assert.deepEqual(nodes.flatMap(({ means }) => (means.button || means.whole ? [means.label] : [])), ['장바구니에서 빼기', '빵 메뉴'])
  // The steps of the slider, a title that no other says, a film, and a bar that goes to and fro.
  assert.deepEqual(lost.map(({ what }) => what.split(':')[0]).toSorted(), ['range', 'h2', 'video', 'progress'].map(tag => marks.get(tag)!).toSorted())
})

test('a list has what somebody can choose of it, and the room and the arrow that a browser gives it, and what lets a touch through says so', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), tags = new Map<string, string>(), wide = new Map<string, number>()
  t.after(() => eyes.close())
  const read = await openHand(eyes, noFonts).layout(jobOf(`<style>* { box-sizing: border-box; margin: 0 } body { font: 16px/24px sans-serif } select { font: inherit; color: #2b1a1080 } main, .pick { position: relative } .own { appearance: none; padding: 4px 30px 4px 12px; border: 1px solid #b06c34 }
      svg, s { position: absolute; inset: 0; pointer-events: none } main::after { content: ''; position: absolute; inset: 0; border: 2px solid #b06c34; pointer-events: none } s b { pointer-events: auto } .beside { position: absolute; left: 0; right: 0; pointer-events: none }</style>
    <main><label>빵 <select><option>호밀빵</option><option selected label="긴 빵">바게트</option><option disabled>식빵</option><option hidden>과자</option></select></label>
      <div class="pick"><select class="own" aria-label="때"><option>느린화덕빵</option><optgroup label="밤" disabled><option>밤</option></optgroup></select><svg width="12" height="12"><path d="M2 4l4 4 4-4"/></svg></div>
      <select multiple aria-label="모두"><option>버터</option></select><input aria-label="이름"><p><u>호밀빵</u><ins>느린화덕빵</ins></p><s>가루</s><s><b>여기</b></s><div class="beside"><p>가루 조금</p></div></main>`), frame)
  const walk = (box: LayoutBox): void => { tags.set(box.mark!, box.tag); if (box.at) wide.set(box.tag, box.at.w); for (const kid of box.kids) if (!isWords(kid)) walk(kid) }
  walk(read)
  const { screen, lost } = screenOf(read, { frame, pictureAt: () => undefined }), nodes = nodesOf(screen), fields = nodes.flatMap(node => (node.is === 'field' ? [node] : [])), lists = fields.filter(isChoice)
  assert.deepEqual(fields.map(({ kind, means, value, offers }) => [kind, means.label, value, offers?.map(one => one.text)]), [['choice', '빵', '긴 빵', ['호밀빵', '긴 빵']], ['choice', '때', '느린화덕빵', ['느린화덕빵']], ['other', '모두', '', undefined], ['text', '이름', '', undefined]])
  // What a group of them is called, and what one that lies open offers, are told of.
  assert.deepEqual(lost.map(({ what }) => what.replace(/^.*?: /, '')).filter(what => /\blist\b/.test(what)).toSorted(), ['a list that lies open', 'the names of groups in a list'])
  // The longest of its words fit in just what it keeps free, which a browser rounds up. A line of them does in every control, also where only its font says how high that is.
  const spare = lists.map(({ at, pad }, i) => at!.w - pad.left - pad.right - wide.get(i ? 'ins' : 'u')!), over = fields.filter(({ kind }) => kind !== 'other').map(({ at, pad, type }) => at!.h - pad.top - pad.bottom - type.lead)
  assert.ok(spare.every(px => px > -0.02 && px <= 1) && over.every(px => Math.abs(px) < 0.1), JSON.stringify({ spare, over }))
  // A browser draws the arrow of the first one alone, in the colour of its words.
  assert.deepEqual(lists.map(({ over }) => over.flatMap(({ node }) => nodesIn(node)).flatMap(node => (node.is === 'drawing' ? [/stroke="[^"]+" stroke-opacity="[^"]+"/.exec(node.svg)?.[0]] : []))), [['stroke="#2b1a10" stroke-opacity="0.502"'], []])
  // Somebody can touch what stands in one of them. The last one is nothing but room around its words, which say it in its place.
  assert.deepEqual(nodes.filter(node => node.through).map(({ mark, look, through }) => `${mark === undefined ? (look.edges.top ? 'a line around it' : 'an arrow') : tags.get(mark)}: ${through}`).toSorted(), ['a line around it: all', 'an arrow: all', 'p: all', 's: all', 's: itself', 'svg: all'])
})

test('what goes with the width of the screen, where no row or column says so, is told', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390'), marks: string[] = []
  t.after(() => eyes.close())
  const job = jobOf(`<style>* { box-sizing: border-box; margin: 0 } h1 { font-size: clamp(20px, 10vw, 60px) } section { padding: 5vw } ul { display: grid; grid-template-columns: repeat(auto-fill, minmax(190px, 1fr)); padding: 0 } p { width: 50%; margin: 0 auto; background: linear-gradient(90deg, #dca 40%, #fff 0) }
    hr { height: 8px; border: 0; background: linear-gradient(90deg, #b06c34 calc(100% - 20px), #2b1a10 0) }</style>
    <h1>느린 빵</h1><section>오늘은 쉽니다</section><ul><li>식빵</li><li>바게트</li></ul><p>목요일에 엽니다</p><hr>`)
  const [read, ...others] = await Promise.all([frame.width, ...OTHER_WIDTHS].map(width => hand.layout(job, { ...frame, width }))), walk = (box: LayoutBox): void => { if (/^(h1|section|ul|hr)$/.test(box.tag)) marks.push(box.mark!); for (const kid of box.kids) if (!isWords(kid)) walk(kid) }
  walk(read!)
  assert.deepEqual(screenOf(read!, { frame, pictureAt: () => undefined, others }).lost.map(({ what }) => what.split(':')[0]).toSorted(), marks.toSorted())
})

/** How many rows of Flutter share a width that nobody says. Each of them is an error there, in the place of the screen. */
function endless(dart: string): number {
  const open: { readonly name: string; isWide: boolean }[] = []
  let found = 0
  for (const [token, name] of dart.replace(/^ *\/\/.*$/gm, '').matchAll(/'(?:[^'\\]|\\.)*'|(\w*)\(|\)|\bwidth:/g)) {
    if (token === ')') open.pop()
    else if (token === 'width:') { const holds = open.at(-1); if (holds) holds.isWide = true }
    else if (name !== undefined) {
      const isShare = /^(?:Flexible|Expanded)$/.test(name), around = isShare && open.at(-1)?.name === 'Row' ? open.slice(0, -1).findLast(one => one.isWide || one.name === 'Row') : undefined
      if (around && !around.isWide) found++
      open.push({ name, isWide: isShare || name === 'IntrinsicWidth' })
    }
  }
  return found
}
test('what gives way in a row of Flutter stands where somebody says how wide that is, also on a narrower phone', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390')
  t.after(() => eyes.close())
  // All three have room on this phone. On the narrowest one the first gives way to the others, and in it the words do, which stand in a row of their own.
  const layout = await openHand(eyes, noFonts).layout(jobOf(`<style>* { margin: 0 } main { padding: 20px; font: 16px monospace } div, label { display: flex; gap: 10px }</style>
    <main><div>${['rye loaf', 'oat loaf', 'bun tray'].map(one => `<label><input type="checkbox">${one}</label>`).join('')}</div></main>`), frame)
  const code = (await codeOf(layout, frame)).get('lib/src/slow_bread_screen.dart') as string
  assert.deepEqual([code.split('Tick(').length - 1, code.split('Flexible(').length - 1, endless(code)], [3, 2, 0], code)
})

test('something that stands freely is on every phone as wide as the page has it, where its margins send it, and is told of in the middle', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390')
  t.after(() => eyes.close())
  const html = `<style>* { box-sizing: border-box; margin: 0 } main { position: relative; height: 300px; border: 5px solid #2b1a10 } main > * { position: absolute; inset: 20px; width: 120px; height: 40px; background: #b06c34 }
    .end { margin-left: auto } .low { margin-top: auto } .start { top: 80px } .all { inset: 0; width: 100%; height: 100% } .on { inset: 8px auto auto 14px; width: 100% } .back { inset: auto 10% 8px auto; width: 100% } .most { inset: 90px 12px auto auto; width: 100%; max-width: 90px }
    .middle { top: 160px; margin: 0 auto }</style><main>${'all end low start on back most middle'.replace(/\w+/g, '<i class="$&"></i>')}</main>`
  const { screen, lost } = screenOf(await hand.layout(jobOf(html), frame), { frame, pictureAt: () => undefined }), again = jobOf(laidAgain(screen, false))
  assert.equal(lost.length, 1)
  for (const width of ['360', '390', '440']) {
    const [was, is] = [areas(await hand.layout(jobOf(html), frameOf(width)), box => box.mark), areas(await hand.layout(again, frameOf(width)), box => box.attributes[AT])]
    // The last of them, in the middle, is right on the phone that was read.
    const all = [...was].slice(0, width === '390' ? undefined : -1)
    assert.deepEqual([...is].slice(0, all.length), all, `on ${width}`)
  }
})

test('the colours of a gradient stand where the page has them, and its box ends them', () => {
  const at = (image: string) => { const paint = gradientOf(image, { w: 400, h: 100 }); return paint && 'stops' in paint ? paint.stops.map(stop => [stop.at, stop.colour]) : paint }
  assert.deepEqual(at('linear-gradient(90deg, #00000000 14px, #b06c34 14px 20px, #00000000 20px calc(100% - 20px), #b06c34 calc(100% - 20px))'), [[0.035, '#00000000'], [0.035, '#b06c34'], [0.05, '#b06c34'], [0.05, '#00000000'], [0.95, '#00000000'], [0.95, '#b06c34']])
  // None stands before the one ahead of it.
  assert.deepEqual(at('linear-gradient(90deg, #b06c34 30%, #2b1a10 0px)'), [[0.3, '#b06c34'], [0.3, '#2b1a10']])
  assert.deepEqual(at('linear-gradient(90deg, #000000 -50%, #ffffff 150%)'), [[0, '#404040'], [1, '#bfbfbf']])
  assert.deepEqual(at('linear-gradient(90deg, #ffffff00, #000000 200%)'), [[0, '#ffffff00'], [1, '#00000080']])
  // All of the box lies before the first one.
  assert.deepEqual(at('linear-gradient(90deg, #b06c34 500px, #2b1a10 600px)'), [[0, '#b06c34'], [1, '#b06c34']])
})

/** What lies behind things and beside them: a band at one end, a cloth with lines along its sides, lines and points that come again, a light that begins somewhere, bars that are filled as far as something is, a line around something, and what a browser puts before the things of a list. */
const GROUNDS = `<style>
  * { box-sizing: border-box; margin: 0 }
  main { display: grid; gap: 12px; padding: 20px }
  i { height: 72px }
  .band { border: 2px solid #b06c34; border-radius: 18px; background: linear-gradient(90deg, #b06c34, #2b1a10) 100% 0 / 40% 8px no-repeat, #faf3e6 }
  .cloth { width: 300px; background: linear-gradient(90deg, #0000 14px, #b06c34 14px 24px, #0000 24px calc(100% - 24px), #b06c34 calc(100% - 24px) calc(100% - 14px), #0000 calc(100% - 14px)), #faf3e6 }
  .paper { background: linear-gradient(#0000 23px, #b06c34 23px) 0 5px / 100% 24px, #faf3e6 }
  .dots { border: 3px solid #2b1a10; background: radial-gradient(circle at 3px 3px, #b06c34 2px, #0000 2px) 5px 7px / 16px 16px }
  .marks { background: linear-gradient(90deg, #2b1a10 1px, #0000 1px) 0 0 / 25% 100% }
  .light { background: radial-gradient(circle at 20% 30%, #b06c34, #faf3e6 60%) }
  .strip { background: repeating-linear-gradient(45deg, #dca 0 6px, #fff 6px 12px) }
  progress { width: 100%; height: 72px }
  .own { appearance: none; border: 2px solid #2b1a10; border-radius: 20px; overflow: hidden }
  .own::-webkit-progress-bar { background: #dca }
  .own::-webkit-progress-value { border-radius: 0 20px 20px 0; background: linear-gradient(90deg, #b06c34, #2b1a10) }
  .ring { border-radius: 30px; outline: 5px solid #b06c34; outline-offset: -20px; background: #faf3e6 }
  .wide { display: flex; align-items: center }
  .wide::before, .wide::after { content: ""; flex: 1; block-size: 40px; border-inline-start: 6px solid #2b1a10; background: linear-gradient(#b06c34, #b06c34) center / 100% 4px no-repeat }
  .under { position: relative; background: #dca }
  .under::after { content: ""; position: absolute; inset: auto 30px 10px auto; inline-size: 90px; block-size: 20px; background: #2b1a10 }
  li { height: 72px; margin-left: 150px; font: 84px/72px sans-serif; color: #dca }
  li::marker { color: #2b1a10 }
  .in { margin: 0; list-style-position: inside }
</style><main>${'band cloth paper dots marks light strip wide under'.replace(/\w+/g, '<i class="$&"></i>')}<progress class="own" max="50" value="31"></progress><progress class="own"></progress><progress max="50" value="31"></progress><progress style="color-scheme: dark" value=".4"></progress><i class="ring"></i>${['disc', 'circle; padding-left: 20px', 'disclosure-closed', 'decimal', 'decimal; padding-left: 20px'].map(kind => `<li style="list-style-type: ${kind}">a</li>`).join('')}${['square', 'disclosure-open', 'upper-alpha'].map(kind => `<li class="in" style="list-style-type: ${kind}">a</li>`).join('')}</main>`

test('automatic sizes need a measurement, and nested URLs do not shift the file of another layer', () => {
  const room = { w: 100, h: 80 }
  const read = (images: string, size: string, files: NonNullable<LayoutBox['files']>) => {
    const misses: string[] = []
    const style = { 'background-image': images, 'background-size': size, 'background-color': '#abc123' }
    const { ground } = groundOf({ style, files }, room, [0, 0, 0, 0], url => url, what => misses.push(what))
    return { misses, ground }
  }
  const lost = read('url("grain")', '16px auto', [{ w: 0, h: 0 }])
  assert.deepEqual(lost.ground, [{ is: 'colour', colour: '#abc123' }])
  assert.equal(lost.misses.length, 1)
  const explicit = read('url("grain")', '100% 100%', [])
  assert.deepEqual(explicit.misses, [])
  assert.deepEqual(explicit.ground[0], { is: 'picture', picture: 'grain', fit: 'fill' })
  const mixed = read('image-set(url("one") 1x, url("two") 2x), url("three")', 'auto', [null, { w: 8, h: 8 }, { w: 13, h: 7 }])
  const tile = mixed.ground[0]
  assert.ok(tile?.is === 'tiles')
  assert.deepEqual(tile.of, { is: 'picture', picture: 'three', fit: 'fill' })
  assert.deepEqual(tile.file, { w: 13, h: 7 })
})

test('what lies behind things and beside them is laid on every phone as the page has it there', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390'), job = jobOf(GROUNDS)
  t.after(() => eyes.close())
  const { screen, lost } = screenOf(await hand.layout(job, frame), { frame, pictureAt: () => undefined }), THINGS = 22, TOP = 20, HIGH = 72, EVERY = 84, SEEN = 32
  assert.deepEqual(lost, [])
  const pointsOf = async (html: string, width: number): Promise<Pixels> => {
    const drawn = await draw(eyes, html)
    try { await drawn.wants(frameOf(`${width}`)); return await drawn.pixels({ x: 0, y: 0, width, height: TOP + THINGS * EVERY }) } finally { await drawn.close() }
  }
  for (const width of [360, 390, 430]) {
    const [was, is] = await Promise.all([pointsOf(compose({ ...job, css: '' }).leaving(''), width), pointsOf(laidAgain(screen, true), width)]), row = width * was.channels
    assert.equal(is.data.length, was.data.length)
    // One thing after the other, so that none of them hides among the others.
    const away = Array.from({ length: THINGS }, (_, i) => { const from = (TOP + i * EVERY) * row, to = from + HIGH * row; return was.data.subarray(from, to).reduce((n, one, at) => n + (Math.abs(one - is.data[from + at]!) > SEEN ? 1 : 0), 0) / (to - from) })
    assert.ok(away.every(share => share < 0.01), `on ${width}, of each of them so much has another colour: ${away.map(share => share.toFixed(3)).join(', ')}`)
  }
  // Draw a damaged image between two good ones. A native screen keeps
  // both measured tiles, reports the missing layer and keeps its colour.
  const dot = (w: number) => 'data:image/svg+xml;base64,' + Buffer.from(
    `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="3"><rect width="2" height="2"/></svg>`,
  ).toString('base64')
  const first = dot(7), last = dot(11), broken = 'data:image/png;base64,AAAA'
  const inline = "data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' width='8' height='8'><rect width='8' height='8' fill='rgb(1,2,3)'/></svg>"
  const read = await hand.layout(jobOf(`<style>
    html { background-image: linear-gradient(red,blue) }
    body { background: url("${inline}") center / cover no-repeat, url("${first}"), url("${broken}"), url("${last}") rgb(171,193,35) }
    </style><p>네 겹</p>`), frame)
  const body = read.kids[0]
  assert.ok(body && !isWords(body))
  assert.deepEqual(body.files, [{ w: 8, h: 8 }, { w: 7, h: 3 }, null, { w: 11, h: 3 }])
  const shown = screenOf(read, { frame, pictureAt: url => {
    if (decodeURIComponent(url).includes("fill='rgb(1,2,3)'")) return 'original.svg'
    return url === first ? 'front.svg' : url === last ? 'back.svg' : 'broken.png'
  } })
  assert.deepEqual(shown.screen.body.look.ground[0], { is: 'picture', picture: 'original.svg', fit: 'cover' })
  const tiles = shown.screen.body.look.ground.filter(paint => paint.is === 'tiles')
  assert.deepEqual(tiles.map(tile => [tile.of.is === 'picture' && tile.of.picture, tile.file?.w]), [['front.svg', 7], ['back.svg', 11]])
  assert.equal(shown.screen.ground, '#abc123')
  assert.ok(shown.lost.some(loss => loss.outcome === 'dropped' && loss.what.endsWith('background image 3')))
  assert.ok(shown.lost.some(loss => loss.outcome === 'dropped' && loss.what.endsWith('background image of the document')))
})

/** A font of a few tables, each by its bytes. */
function fontOf(tables: Readonly<Record<string, Buffer>>): Buffer {
  const all = Object.entries(tables).toSorted(([a], [b]) => (a < b ? -1 : 1)), head = Buffer.alloc(12 + 16 * all.length)
  head.writeUInt32BE(0x00010000, 0); head.writeUInt16BE(all.length, 4)
  let from = head.length
  const held = all.map(([tag, data], i) => { head.write(tag, 12 + 16 * i, 'latin1'); head.writeUInt32BE(from, 12 + 16 * i + 8); head.writeUInt32BE(data.length, 12 + 16 * i + 12); const whole = Buffer.concat([data, Buffer.alloc(-data.length & 3)]); from += whole.length; return whole })
  return Buffer.concat([head, ...held])
}
const words = (...all: number[]): Buffer => { const data = Buffer.alloc(2 * all.length); all.forEach((n, i) => { data.writeUInt16BE(n & 0xffff, 2 * i) }); return data }
const tag = (name: string): number[] => [name.charCodeAt(0) << 8 | name.charCodeAt(1), name.charCodeAt(2) << 8 | name.charCodeAt(3)]
const EM = 1000, LETTER = 500
/** A glyph for nothing, a space, the space of Korean, and then its letters. */
const NOTHING = 0, SPACE = 1, KOREAN_SPACE = 2, FIRST = 3
interface Kind { readonly letters: string; readonly above: number; readonly below: number; readonly space: number; readonly koreanSpace: number; readonly postscript?: string }
const POSTSCRIPT = 6, FAMILY = 16, STYLE = 17, LICENCE = 13
/** What a font says of itself, in English for Windows. */
function nameTable(all: Readonly<Record<number, string>>): Buffer {
  const rows = Object.entries(all).map(([id, text]) => ({ id: Number(id), text: Buffer.from(text, 'utf16le').swap16() }))
  let from = 0
  return Buffer.concat([words(0, rows.length, 6 + 12 * rows.length, ...rows.flatMap(({ id, text }) => { const row = [3, 1, 0x409, id, text.length, from]; from += text.length; return row })), ...rows.map(({ text }) => text)])
}
function namesIn({ bytes, tables }: Font): ReadonlyMap<number, string> {
  const name = tables.get('name')!, at = (offset: number) => bytes.readUInt16BE(name + offset)
  return new Map(Array.from({ length: at(2) }, (_, i) => { const row = 6 + 12 * i, from = name + at(4) + at(row + 10); return [at(row + 6), Buffer.from(bytes.subarray(from, from + at(row + 8))).swap16().toString('utf16le')] as const }))
}
const fontWith = ({ letters, above, below, space, koreanSpace, postscript }: Kind): Font => {
  const widths = [LETTER, space, koreanSpace, ...Array<number>(letters.length).fill(LETTER)], told = [{ code: 0x20, glyph: SPACE }, ...[...letters].map((letter, i) => ({ code: letter.codePointAt(0)!, glyph: FIRST + i }))].toSorted((a, b) => a.code - b.code), codes = [...told.map(one => one.code), 0xffff]
  return openFont(fontOf({
    // A table of format 4, with a row for each letter.
    'cmap': words(0, 1, 3, 1, 0, 12, 4, 16 + 8 * codes.length, 0, 2 * codes.length, 0, 0, 0, ...codes, 0, ...codes, ...told.map(({ code, glyph }) => glyph - code), 1, ...codes.map(() => 0)),
    'head': Buffer.concat([words(1, 0, 1, 0, 0, 0, 0x5f0f, 0x3cf5, 0, EM), Buffer.alloc(34)]), 'OS/2': Buffer.alloc(96), 'hhea': words(1, 0, above, -below, 0, LETTER, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, widths.length), 'hmtx': words(...widths.flatMap(width => [width, 0])),
    'name': nameTable({ ...(postscript === undefined ? {} : { [POSTSCRIPT]: postscript }), [LICENCE]: 'OFL!' }),
    // For Korean the feature `locl` sets the one space in the place of the other.
    'GSUB': words(
      1, 0, 10, 36, 50, 1, ...tag('hang'), 8, 0, 1, ...tag('KOR '), 10, 0, 0xffff, 1, 0,
      1, ...tag('locl'), 8, 0, 1, 0, 1, 4, 1, 0, 1, 8, 1, 6, KOREAN_SPACE - SPACE, 1, 1, SPACE,
    ),
  }))
}
/** Of letters that a page sets at one px: how large they come out, how far a line goes over and under them, and how wide a space is. */
function setAtOne({ bytes, tables }: Font): readonly string[] {
  const read = (name: string, offset: number) => bytes.readInt16BE(tables.get(name)! + offset), em = read('head', 18)
  return [EM / em, read('hhea', 4) / em, read('hhea', 6) / em, read('OS/2', 68) / em, read('OS/2', 70) / em, read('hmtx', 4 * SPACE) / em, read('hmtx', 4 * NOTHING) / EM].map(n => n.toFixed(2))
}

test('a file for a phone is called by its weight, has the space of Korean, stands as high as the page has it, and is a whole font', () => {
  const font = fontWith({ letters: '', above: 900, below: 300, space: 224, koreanSpace: 280 })
  assert.deepEqual([spaceOf(font, true), spaceOf(font, false)], [0.28, 0.224])
  const made = openFont(ownFont(font, { names: { family: 'Slow Bread', style: 'Bold', postscript: 'SlowBread-Bold' }, scale: 1.1, above: 0.99, below: 0.33, space: 0.28 })), { bytes } = made, names = namesIn(made)
  assert.deepEqual(setAtOne(made), ['1.10', '0.99', '-0.33', '0.99', '-0.33', '0.28', '0.50'])
  // The licence stays what it was.
  assert.deepEqual([POSTSCRIPT, FAMILY, STYLE, LICENCE].map(id => names.get(id)), ['SlowBread-Bold', 'Slow Bread', 'Bold', 'OFL!'])
  let sum = 0
  for (let from = 0; from < bytes.length; from += 4) sum = (sum + bytes.readUInt32BE(from)) >>> 0
  assert.equal(sum, 0xb1b0afba, 'the sum of a font is told in its head')
})

test('a font that weighs as much as the largest ones keeps its letters when it is held at one weight', async () => {
  // One letter that is a box, and as many bytes beside it as thousands of others would have.
  const box = words(1, 0, 0, LETTER, LETTER, 3, 0, 0x0101, 0x0101, 0, LETTER, 0, -LETTER, 0, 0, LETTER, 0), code = 'A'.codePointAt(0)!, heavy = 40 * 2 ** 20
  const whole = fontOf({
    'cmap': words(0, 1, 3, 1, 0, 12, 4, 32, 0, 4, 0, 0, 0, code, 0xffff, 0, code, 0xffff, 1 - code, 1, 0, 0), 'glyf': box, 'loca': words(0, 0, box.length / 2), 'maxp': Buffer.concat([words(1, 0, 2, 4, 1), Buffer.alloc(22)]),
    'head': Buffer.concat([words(1, 0, 1, 0, 0, 0, 0x5f0f, 0x3cf5, 0, EM), Buffer.alloc(34)]), 'hhea': words(1, 0, 800, -200, 0, LETTER, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 2), 'hmtx': words(LETTER, 0, LETTER, 0), 'more': Buffer.alloc(heavy),
  })
  const { bytes, tables } = openFont(await heldFont(whole, {}))
  assert.deepEqual([bytes.length > heavy, bytes.subarray(tables.get('glyf')!).subarray(0, box.length)], [true, box])
})

/** A page of paragraphs without a browser, each in a list of fonts. */
function pageOf(all: readonly (readonly [fonts: string, text: string])[]): LayoutBox {
  const at: Area = { x: 0, y: 0, w: 390, h: 24 }, box = (tag: string, style: Style, kids: LayoutBox['kids']): LayoutBox => ({ tag, at, style, asked: {}, attributes: tag === 'html' ? { lang: 'ko' } : {}, kids })
  return box('html', {}, [box('body', {}, all.map(([fonts, text]) => box('p', { 'font-family': fonts, 'font-size': '16px', 'line-height': '24px', 'color': '#2b1a10' }, [{ text, rows: 1, at, tall: 24 }])))])
}
/** Every piece of words in a screen, with the font that draws it. */
const drawnIn = (screen: Screen) => nodesOf(screen).flatMap(node => (node.is === 'words' ? node.runs.map(({ text, type }) => [text, type.families[0]]) : []))

test('words in the second font of a list stand in lines of the first one, with its spaces between them', async () => {
  const family = (name: string, level: Family['level']): Family => ({ family: name, category: 'sans serif', korean: false, italic: false, weights: [400], axes: {}, level })
  const all = new Map([
    ['Rye', { family: family('Rye', undefined), font: fontWith({ letters: 'a', above: 800, below: 200, space: 300, koreanSpace: 300 }) }],
    ['Loaf', { family: family('Loaf', { hangul: 0.43, capital: 0.4, middle: 0.2 }), font: fontWith({ letters: '빵', above: 900, below: 300, space: 224, koreanSpace: 280 }) }],
  ])
  const { screen } = screenOf(pageOf([['Rye, Loaf', '빵 빵 a']]), { frame: frameOf('390'), pictureAt: () => undefined }), licence = Buffer.from('OFL')
  const { faces, screen: said } = await dressed(screen, { familyOf: name => all.get(name)?.family, find: async ({ family: name }) => { const font = all.get(name)?.font; return font && { font, licence } } }, () => new Map())
  const files = new Map([...faces.values()].map(face => [face.family, setAtOne(face.font)]))
  assert.deepEqual(files.get('Loaf'), ['2.00', '0.80', '-0.20', '0.80', '-0.20', '0.30', '0.50'])
  assert.deepEqual(drawnIn(said), [['빵 빵 ', 'Loaf'], ['a', 'Rye']])
})

test('each font of the code for apps is a file that a phone opens, under a name that it may have, and with its licence', async () => {
  const kind = { above: 800, below: 200, space: 300, koreanSpace: 300 }, uploaded = (family: string, letters: string, postscript: string) => ({ family, type: 'font/ttf', weight: '400', data: fontWith({ ...kind, letters, postscript }).bytes } as const)
  // One came in the form for web pages, one calls itself what is a path out of the folder, two call themselves the same, and one says no name.
  const own = [{ family: 'Woven', type: 'font/woff2', weight: '400', data: toWoff2(fontWith({ ...kind, letters: 'a' }).bytes) } as const, uploaded('Seed', 'e', 'Seed-Regular'), uploaded('Crumb', 'a', '../../Crumb'), uploaded('Crust', 'b', 'Loaf-Regular'), uploaded('Loaf', 'c', 'Loaf-Regular'), { ...uploaded('Rind', 'd', ''), data: Buffer.from(fontWith({ ...kind, letters: 'd' }).bytes.toString('latin1').replace('name', 'none'), 'latin1') }]
  const reserved = Buffer.from("Copyright 2021, with Reserved Font Names 'Suit',\n'Pretendard'.\n\nThis Font Software is licensed."), fonts = withCustomFound({ find: async () => fontWith({ ...kind, letters: '빵' }), licence: async ({ family }) => (family === 'Pretendard' ? reserved : undefined) }, own)
  const page = pageOf([['Woven, Crumb', 'a'], ['Crust', 'b'], ['Loaf', 'c'], ['Rind', 'd'], ['Pretendard Variable', '빵'], ['Gowun Batang, Pretendard', '빵']]), [body] = page.kids as readonly LayoutBox[]
  const seal: LayoutBox = { tag: 'svg', at: { x: 0, y: 144, w: 24, h: 24 }, style: {}, asked: {}, attributes: {}, drawing: '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24"><text x="0" y="16" font-family="Seed" font-size="16">e</text></svg>', kids: [] }
  const { files, takes, asks, lost } = await nativeOf({ name: 'slow-bread', phone: { frame: frameOf('390'), layout: { ...page, kids: [{ ...body!, kids: [...body!.kids, seal] }] }, others: [], fonts }, values: undefined, pictures: new Map(), svgs: new Map() }), screen = JSON.parse(files.get('screen.json') as string) as Screen
  assert.deepEqual(drawnIn(screen), [['a', 'Crumb'], ['b', 'Crust'], ['c', 'Loaf'], ['d', 'Rind'], ['빵', 'Pretendard'], ['빵', 'Pretendard']])
  const made = [...files].filter(([file]) => file.startsWith('fonts/') && !file.endsWith('.txt')), called = made.map(([, data]) => namesIn(openFont(data as Buffer)))
  assert.deepEqual([made.length, asks.filter(file => !files.has(file)), made.filter(([file]) => !/^fonts\/[\w-][\w.-]*\.ttf$/.test(file))], [5, [], []])
  assert.deepEqual(called.map(names => names.get(POSTSCRIPT)).filter(name => !name), [])
  // Whoever builds by the tree has every file that it names, and nobody gets the font of a drawing, which needs none.
  const there = made.map(([file]) => file).toSorted()
  assert.deepEqual([screen.fonts.map(({ file }) => `fonts/${file}`).toSorted(), there.filter(file => !takes.get('other')!.has(file)), called.filter(names => names.get(POSTSCRIPT) === 'Seed-Regular')], [there, [], []])
  // Its letters were made level with the others, so it is another font than the one of that name.
  assert.deepEqual([called.filter(names => /pretendard/i.test([...names.values()].join(' '))), files.get('fonts/pretendard.licence.txt')], [[], reserved])
  assert.deepEqual(['crumb', 'crust', 'loaf', 'rind'].filter(family => !files.has(`fonts/${family}.licence.txt`)), [])
  // One stays for its form, and one because nobody knows its licence.
  assert.deepEqual(lost.filter(one => one.in === 'fonts/').map(({ what }) => what).toSorted(), ['Gowun Batang 400', 'Woven 400'])
})

/** What a picture in a page asks for is written by whoever made it. */
test('a drawing that never ends holds back no other one and none of the files, and is told of', { timeout: 30_000 }, async () => {
  const at: Area = { x: 0, y: 0, w: 24, h: 24 }, svg = (inside: string) => `<svg viewBox="0 0 9 9" width="9" height="9">${inside}</svg>`, stroke = 'fill="none" stroke="#2b1a10"'
  const drawings = {
    knot: svg('<g id="a"><path d="M0 1h1"/><use href="#b"/><use href="#b" x="1"/></g><g id="b"><path d="M0 2h1"/><use href="#a"/><use href="#a" x="1"/></g>'),
    // Each of these has ten of the one before it, down to a single stroke.
    heap: svg(`<defs><path id="heap0" d="M0 0h1"/>${Array.from({ length: 30 }, (_, i) => `<g id="heap${i + 1}">${`<use href="#heap${i}"/>`.repeat(10)}</g>`).join('')}</defs><use href="#heap30"/>`),
    coast: svg(`<linearGradient id="sea"><stop stop-color="#ffffff"/><stop offset="1" stop-color="#000000"/></linearGradient><path fill="url(#sea)" d="M0 0${'l1 1'.repeat(150_000)}"/>`),
    dust: svg(`<path ${stroke} stroke-dasharray=".00001" d="M0 3H9"/>`),
    parts: svg(`<path ${stroke} stroke-dasharray="1" pathLength="4" d="M0 4H8"/>`),
    plain: svg('<path d="M0 5h1"/>'),
  }
  const [page] = pageOf([]).kids as readonly LayoutBox[], kids = Object.entries(drawings).map(([name, drawing]): LayoutBox => ({ tag: 'svg', at, style: {}, asked: {}, attributes: { 'aria-label': name }, drawing, kids: [] }))
  const { files, lost } = await nativeOf({ name: 'slow-bread', phone: { frame: frameOf('390'), layout: { ...pageOf([]), kids: [{ ...page!, kids }] }, others: [], fonts: withCustomFound({ find: async () => undefined, licence: async () => undefined }, []) }, values: undefined, pictures: new Map(), svgs: new Map() })
  assert.deepEqual(['swift/SlowBreadScreen.swift', 'react-native/SlowBreadScreen.tsx', 'compose/SlowBreadScreen.kt', 'compose/Drawings.kt'].filter(file => !files.has(file)), [])
  assert.deepEqual(lost.filter(one => one.in === 'compose/Drawings.kt').map(({ what }) => what), ['knot: a part that is drawn within itself', 'heap: all of the drawing', 'dust: dashes that are too fine to count, and are one line here'])
  const drawn = new Map((files.get('compose/Drawings.kt') as string).split(/^ +(?=val \w+ by lazy)/m).slice(1).map(one => [/^val (\w+)/.exec(one)![1]!, [...one.split('private fun', 1)[0]!.matchAll(/path\(\s*"([^"]*)"/g)].map(([, path]) => path!)]))
  assert.deepEqual([drawn.get('heap'), drawn.get('dust'), drawn.get('parts'), drawn.get('plain')], [[], ['M0 3H9'], ['M0 4L2 4M4 4L6 4'], ['M0 5h1']])
  // Of a knot both parts are drawn, each as often as it is asked for before it comes to itself.
  assert.deepEqual([drawn.get('knot')!.length, drawn.get('coast')!.length], [6, 1])
})

const LOAF = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 32" onload="alert(1)"><path d="M4 28C4 12 12 4 24 4s20 8 20 24z" fill="#b06c34"/></svg>'
/** Three pictures of one dot each. */
const DOTS = ['iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mP4+PgYAAVjApsuyil5AAAAAElFTkSuQmCC', 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mPYkGMCAAMgAVHnnAfHAAAAAElFTkSuQmCC', 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mNgYGAAAAAEAAHI6uv5AAAAAElFTkSuQmCC'].map(dot => Buffer.from(dot, 'base64')) as [Buffer, Buffer, Buffer]
test('the code for apps comes with every file that it asks for, and none of it runs what an author wrote', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, kept, drawn } = await start(t), folder = await mkdtemp(join(tmpdir(), 'design-app-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  await hello()
  const sheet = `<style>.paper { padding: 20px; background: url(asset:grain.png) } button { border: 0 } .pick { background: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 9 9'%3E%3Cpath d='M1 1h7'/%3E%3C/svg%3E") }</style>
<main class="paper"><h1>"느린" \\(빵) \${x} {y}</h1><img src="asset:loaf.svg" alt="빵 하나"><img src="asset:oven.png" alt="화덕"><svg width="24" height="24" viewBox="0 0 9 9" id="종"><path d="M1 1h7"/></svg><button class="pick">예약하기</button>${['Public', 'Internal', 'Name', 'Set name', '면적(m²)'].map(label => `<label><input type="checkbox">${label}</label>`).join('')}<label><input type="radio" name="bag">봉투</label><label>받는 날<input type="date"></label><select aria-label="크기"><option>작게</option><option>크게</option></select><p>자세한 것은 <a href="#more">여기</a>에 있어요</p><section class="slow-bread-screen">${'<p>빵</p>'.repeat(45)}</section><loaf-row name="식빵">4,500원</loaf-row><loaf-row name="바게트">3,800원</loaf-row></main>
<nav class="till" style="position: fixed; right: 0; bottom: 0; left: 0"><input aria-label="Note"><label><input type="radio" name="bag">상자</label>${'<p>빵</p>'.repeat(12)}</nav>`, row = '<!-- 빵 한 줄이에요 */ stop() /* -->\n<a href="#" style="display: flex"><b>{name}</b><slot></slot></a>'
  const picture = async (name: string, type: string, data: string | Buffer) => ({ name, type, bytes: await kept.put(data) })
  const draft = { lang: 'ko', order: [], sheet: await kept.put(sheet), parts: [{ name: 'loaf-row', text: await kept.put(row) }], pictures: [await picture('loaf.svg', 'image/svg+xml', LOAF), await picture('grain.png', 'image/png', DOTS[0]), await picture('oven.png', 'image/png', DOTS[1]), await picture('unused.png', 'image/png', DOTS[2])] }
  const { page, frames } = await told({ ask: 'draw', draft, frames: ['390', '1440'], brief: '' })
  const { tar } = await told({ ask: 'carry', draft, page, pictures: frames.map(({ frame, picture: bytes }) => ({ frame, picture: bytes })), name: 'slow-bread', version: '1.0.0', story: [] })
  await writeFile(join(folder, 'release.tar'), (await drawn.get(tar))!)
  await promisify(execFile)('tar', ['-xf', join(folder, 'release.tar'), '-C', folder])
  const release = join(folder, 'slow-bread'), files = new Set(await readdir(release, { recursive: true })), read = (file: string) => readFile(join(release, file), 'utf8'), all = (text: string, what: RegExp) => [...text.matchAll(what)].map(([, one]) => one!)
  const { begin, lost } = JSON.parse(await read('release.json')) as { begin: readonly Start[]; lost: readonly Loss[] }, startOf = (kit: Kit) => begin.find(one => one.kit === kit)!, missedBy = (kit: Kit, asked: readonly string[]) => asked.filter(file => !startOf(kit).takes.includes(file))
  const manifest = await read('Package.swift'), swift = await read('swift/SlowBreadScreen.swift'), compose = await read('compose/SlowBreadScreen.kt'), native = await read('react-native/SlowBreadScreen.tsx'), flutter = await read('lib/src/slow_bread_screen.dart')
  // The package takes each file or leaves it out by name, and says nothing of one that is not there.
  const taken = all(manifest, /\.process\("([^"]+)"\)/g), left = all(manifest.slice(manifest.indexOf('let others'), manifest.indexOf('filter')), /"([^"]+)"/g)
  assert.deepEqual([missedBy('swiftui', taken.filter(file => file.includes('.') && !file.endsWith('.xcassets'))), [...taken, ...left].filter(file => !files.has(file))], [[], []])
  assert.deepEqual([...files].filter(file => file.includes('.') && !file.startsWith('swift/') && !file.startsWith('Package') && ![...taken, ...left].some(one => file === one || file.startsWith(`${one}/`))), [])
  for (const file of all(swift, /Image\(file: "([^"]+)"/g)) assert.ok(taken.includes(`pictures/${file}`), `${file} is not in the package`)
  for (const name of all(swift, /Image\("([^"]+)", bundle/g)) assert.ok(files.has(`swift/Design.xcassets/${name}.imageset/${name}.svg`), `${name} is not in the catalog`)
  // The module lays every file that its code opens where the code looks for it.
  const module = await read('build.gradle.kts'), laid = [...module.matchAll(/from\("(\w+)"\) \{\s+include\(([^)]*)\)/g)].flatMap(([, from, some]) => all(some!, /"([^"]+)"/g).map(file => `${from}/${file}`))
  const opens = [...all(compose, /\bpicture\("([^"]+)"\)/g).map(file => `pictures/${file}`), ...all(await read('compose/Theme.kt'), /\bFace\("([^"]+)"/g).map(file => `fonts/${file}`)]
  assert.deepEqual([laid.toSorted(), missedBy('compose', laid)], [[...new Set(opens)].toSorted(), []])
  assert.ok(taken.includes('pictures/oven.png') && taken.includes('pictures/grain.png') && !taken.includes('pictures/unused.png'))
  // Flutter has the pictures and the fonts of a package that are named there, and no others.
  const pubspec = await read('pubspec.yaml'), given = new Map([...pubspec.matchAll(/- family: (\S+)\s+fonts:\s+- asset: (\S+)/g)].map(([, family, file]) => [family!, file!] as const)), pictured = all(pubspec, /^ +- (pictures\/\S+)$/gm)
  assert.deepEqual([[...given.keys()].toSorted(), pictured.toSorted(), missedBy('flutter', [...given.values(), ...pictured])], [[...new Set(files.has('lib/src/theme.dart') ? all(await read('lib/src/theme.dart'), /'([\w-]+)'/g) : [])].toSorted(), all(await read('lib/src/pictures.dart'), /AssetImage\(\s*'([^']+)'/g).toSorted(), []])
  const app = startOf('react-native').writes.at(-1)!.code
  assert.deepEqual(begin.map(({ kit, opens, takes }) => [kit, takes.includes(opens), takes.filter(file => !files.has(file))]), ['web', 'react', 'swiftui', 'compose', 'react-native', 'flutter', 'other'].map(kit => [kit, true, []]))
  assert.deepEqual(missedIn(await read('DESIGN.md'), begin, [...files]), [])
  // A row leads somewhere, and so do some words in a sentence. Whoever builds the page by the guide hears by what name the tree has each.
  const leading = waysTo(new Set(['#', '#more']), JSON.parse(await read('screen.json'))), toOthers = (await read('DESIGN.md')).split(/^(?=##+ )/m).find(section => section.startsWith(`${OTHER}\n`))!
  assert.deepEqual([[...new Set(leading.map(way => way.at(-1)))].toSorted(), leading.filter(way => !way.slice(-2).some(name => toOthers.includes(`\`${name}\``)))], [['link', 'to'], []])
  // Whoever reads screen.json by what screen.d.ts says finds all of that there, and nothing that it does not tell of.
  const reader = join(folder, 'reader.ts')
  await writeFile(reader, `import type { Screen } from './slow-bread/screen'\nexport const it: Screen = ${await read('screen.json')}`)
  const wrong = ts.getPreEmitDiagnostics(ts.createProgram([reader], { strict: true, exactOptionalPropertyTypes: true, noEmit: true, module: ts.ModuleKind.ESNext, moduleResolution: ts.ModuleResolutionKind.Bundler, types: [] }))
  assert.deepEqual(wrong.map(one => ts.flattenDiagnosticMessageText(one.messageText, '\n')), [])
  // TypeScript reads whatever lies in a site or an app. Whoever takes one kind of code alone has files that find each other, and that ask for no package of another kind.
  const besides = async (kit: Kit) => {
    const own = startOf(kit).takes, at = join(folder, kit)
    for (const file of own) { await mkdir(dirname(join(at, file)), { recursive: true }); await copyFile(join(release, file), join(at, file)) }
    const { metafile } = await build({ absWorkingDir: at, entryPoints: own.filter(file => /\.tsx?$/.test(file)), outdir: 'out', bundle: true, write: false, metafile: true, packages: 'external', jsx: 'automatic', loader: { '.ttf': 'empty', '.png': 'empty' }, logLevel: 'silent' })
    return [...new Set(Object.values(metafile.inputs).flatMap(({ imports }) => imports.filter(one => one.external).map(one => one.path)))].toSorted()
  }
  assert.deepEqual([await besides('react'), await besides('react-native')], [['react/jsx-runtime'], ['react', 'react-native', 'react-native-safe-area-context', 'react-native-svg', 'react/jsx-runtime']])
  // Somebody writes in this page, and Android says how high the keyboard is over it only to an activity that asks.
  assert.ok(startOf('compose').writes.some(({ at, code }) => typeof at === 'object' && at.file.endsWith('AndroidManifest.xml') && code.includes('adjustResize')))
  // An app that begins as it is told to has every file of ours, and each of them finds what it takes from the others.
  const { metafile } = await build({ absWorkingDir: release, stdin: { contents: app, resolveDir: folder, loader: 'tsx' }, bundle: true, write: false, metafile: true, packages: 'external', jsx: 'automatic', loader: { '.ttf': 'empty', '.png': 'empty' }, logLevel: 'silent' })
  const isCode = (file: string) => /^react-native.*\.tsx?$/.test(file)
  assert.deepEqual(Object.keys(metafile.inputs).filter(isCode).toSorted(), [...files].filter(isCode).toSorted())
  const reached = new Set(['lib/slow_bread_design.dart'])
  for (const file of reached) for (const next of all(await read(file), /^(?:import|export) '(?!\w+:)([^']+)'/gm)) reached.add(join(dirname(file), next))
  assert.deepEqual([[...reached].toSorted(), missedBy('flutter', [...reached])], [[...files].filter(file => file.endsWith('.dart')).toSorted(), []])
  for (const file of files) if (/\.(svg|swift|kts?|tsx?|dart|json)$/.test(file) && file !== 'release.json') assert.doesNotMatch(await read(file), /alert\(1\)/, file)
  // A label that is a word of the language, or that is called like what changes another, and a long piece that is called like the page, have other names there. What an app cannot do by itself yet is told.
  assert.match(swift, /@State private var internalView = false/)
  assert.match(native, /const \[publicView, setPublicView\] = useState\(false\)/)
  assert.match(native, /^function SlowBreadScreen2\(\) \{$/m)
  const inNative = 'react-native/SlowBreadScreen.tsx'
  const untold = ([[inNative, 'a field with a picker'], ['screen.json', 'one of several to choose from']] as const).filter(([file, what]) => !lost.some(one => one.in === file && one.what.endsWith(`: ${what}`)))
  assert.deepEqual(untold, [])
  // What stays on the screen while the page moves is in a view of its own, which has all that it shows and keeps.
  for (const view of swift.split(/^(?=(?:public )?struct )/m).slice(1)) {
    const has = new Set(all(view, /private var (\w+)/g)), uses = [...all(view, /\$(\w+)/g), ...all(view, /^ +([a-z]\w*)$/gm)]
    assert.deepEqual([uses.length > 0, uses.filter(one => !has.has(one))], [true, []], view.split('\n', 1)[0])
  }
  // What is written in the page is a string in the code, whatever its letters mean there.
  assert.ok(swift.includes('"\\"느린\\" \\\\(빵) ${x} {y}"'), 'the title is another in Swift')
  assert.ok(compose.includes('"\\"느린\\" \\\\(빵) \\${x} {y}"'), 'the title is another in Kotlin')
  assert.ok(flutter.includes('\'"느린" \\\\(빵) \\${x} {y}\''), 'the title is another in Dart')
})
