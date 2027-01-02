// What somebody ticks, chooses and writes in the code for apps. The code for
// React Native runs here, with only so much of React as keeps what was
// touched, and is touched in the same turn as its page in a browser.
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { test } from 'node:test'
import { build } from 'esbuild'
import { componentsOf } from '../src/carry/components/part.ts'
import { nativeOf } from '../src/carry/native.ts'
import { compose } from '../src/compose.ts'
import type { Part } from '../src/expand.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import type { LayoutBox } from '../src/eyes/layout.ts'
import { draw } from '../src/eyes/look.ts'
import { withCustomFound } from '../src/fonts.ts'
import { piecesOf } from '../src/native/compose/pieces.ts'
import { isUnseen, meansOf } from '../src/native/means.ts'
import { ungridded } from '../src/native/plain.ts'
import { heldBy, type Node, nodesOf, turned, withEach } from '../src/native/screen.ts'
import { isLinked } from '../src/native/seen.ts'
import { lettingThrough } from '../src/native/touches.ts'
import { screenOf } from '../src/native/tree.ts'
import { displayOf, isWords } from '../src/native/words.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { AT, laidAgain } from './native/relaid.ts'
import { browser, drawing, noFonts } from './program.ts'

type Props = Readonly<Record<string, unknown>>
interface Made { readonly type: string | ((props: Props) => unknown); readonly props: Props }
/** Everything that a screen has on it now, or a part that is given this, as React Native is told of it. A value stays for as long as what keeps it is drawn at the same place. */
async function running(file: string, screen: string, given: Props = {}): Promise<() => readonly Props[]> {
  const { outputFiles: [code] } = await build({ entryPoints: [file], bundle: true, write: false, packages: 'external', format: 'cjs', jsx: 'automatic', logLevel: 'silent' })
  const kept = new Map<string, unknown>(), make = (type: Made['type'], props: Props): Made => ({ type, props })
  const drawn = new Set<string>()
  let at = '', nth = 0
  const useState = (first: unknown) => {
    const name = `${at} ${nth++}`
    drawn.add(name)
    if (!kept.has(name)) kept.set(name, first)
    return [kept.get(name), (next: unknown) => { kept.set(name, next) }]
  }
  // Each view of React Native is its name here.
  const views = new Proxy({ StyleSheet: { create: (styles: unknown) => styles } }, { get: (own, name) => Reflect.get(own, name) ?? name })
  const Children = { toArray: (kids: unknown) => [kids].flat(Infinity).filter(one => one !== null && typeof one === 'object') }
  const packages: Readonly<Record<string, unknown>> = { react: { useState, Children }, 'react/jsx-runtime': { jsx: make, jsxs: make, Fragment: 'Fragment' }, 'react-native': views, 'react-native-svg': views, 'react-native-safe-area-context': { useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 0, left: 0 }) } }
  const module: { exports: Readonly<Record<string, Made['type']>> } = { exports: {} }
  new Function('require', 'module', code!.text)((name: string) => packages[name], module)
  const shown = (one: unknown, place: string): readonly Props[] => {
    if (Array.isArray(one)) return one.flatMap((kid, i) => shown(kid, `${place}/${i}`))
    if (one === null || typeof one !== 'object') return []
    const { type, props } = one as Made
    if (typeof type === 'string') return [props, ...(props['visible'] === false ? [] : shown(props['children'], `${place}>`))]
    ;[at, nth] = [place, 0]
    return shown(type(props), `${place}>`)
  }
  return () => {
    drawn.clear()
    const all = shown(make(module.exports[screen]!, given), '')
    for (const name of kept.keys()) if (!drawn.has(name)) kept.delete(name)
    return all
  }
}

/** All that is on a page, and the page with one of it turned on. */
const boxesIn = (box: LayoutBox): readonly LayoutBox[] => [box, ...box.kids.flatMap(kid => (isWords(kid) ? [] : boxesIn(kid)))]
function turnedOn(box: LayoutBox, one: LayoutBox): LayoutBox {
  const { disabled, ...others } = box.attributes
  return { ...box, attributes: box === one ? others : box.attributes, kids: box.kids.map(kid => (isWords(kid) ? kid : turnedOn(kid, one))) }
}

/** The code for apps of a page with these parts. */
const codeOf = (html: string, parts: readonly Part[], layout: LayoutBox) => nativeOf({ name: 'slow-bread', phone: { frame: frameOf('390'), layout, others: [], fonts: withCustomFound({ find: async () => undefined, licence: async () => undefined }, []) }, source: { sheet: html, lang: 'ko', parts, components: componentsOf(parts, html).components }, values: undefined, pictures: new Map(), svgs: new Map() })
/** The screen of that code in React Native, as it runs. */
async function runningFrom(folder: string, files: Awaited<ReturnType<typeof codeOf>>['files']): Promise<() => readonly Props[]> {
  for (const [file, data] of files) if (file.startsWith('react-native/')) { await mkdir(dirname(join(folder, file)), { recursive: true }); await writeFile(join(folder, file), data) }
  return running(join(folder, 'react-native/SlowBreadScreen.tsx'), 'SlowBreadScreen')
}

/** Which of all that one can tick are on, after somebody has touched this one of them. */
function ticked(touched: number): readonly boolean[] {
  const all = [...document.querySelectorAll<HTMLInputElement>('input[type="radio"], input[type="checkbox"]')]
  all[touched]?.click()
  return all.map(one => one.checked)
}

/** What every list shows, after somebody has chosen this one of what it offers. */
function chosen(touched: number, nth: number): readonly string[] {
  const all = [...document.querySelectorAll('select')], one = all[touched]
  if (one && !one.matches(':disabled')) one.selectedIndex = nth
  return all.map(one => one.selectedOptions[0]!.label)
}
const wordsIn = (one: unknown): string => (Array.isArray(one) ? one.map(wordsIn).join('') : typeof one === 'string' ? one : one !== null && typeof one === 'object' ? wordsIn((one as Made).props['children']) : '')

test('what somebody chooses goes on in an app, and what goes off for it on the page goes off there as well', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), folder = await mkdtemp(join(tmpdir(), 'design-touched-'))
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  const radio = (label: string, attributes: string) => `<label><input type="radio" ${attributes}>${label}</label>`, long = '<p>빵</p>'.repeat(60), parts = [{ name: 'pick-one', html: '<label><input type="radio" name="{group}" value="{value}"><slot></slot></label>' }, { name: 'card-box', html: '<div class="card"><slot></slot></div>' }, { name: 'time-chip', html: '<button><slot></slot></button>' }, { name: 'when-list', html: '<select aria-label="{name}"><option>{first}</option><option>{second}</option></select>' }], list = (attributes: string, ...offers: readonly string[]) => `<select ${attributes}>${offers.map(one => `<option>${one}</option>`).join('')}</select>`
  // What a fieldset turns off is off as a whole, with a component that is on elsewhere, but for what stands in its legend. Two forms have groups of one name. One of them says of two that they are on, and the other says no values. One group has much between its ends, one is of components, one is all that a component is given, and one stays on the screen. Some radios are alone.
  const html = `<style>* { margin: 0 } div { display: flex; gap: 8px } nav { position: fixed; right: 0; bottom: 0; left: 0 }</style>
    <form>${radio('작게', 'name="size" value="small" checked')}${radio('보통', 'name="size" value="usual" checked')}${radio('크게', 'name="size"')}</form><form>${radio('한 개', 'name="size"')}${radio('두 개', 'name="size" checked')}</form>
    <section>${radio('아침', 'name="when" value="morning" checked')}${long}</section><section>${long}${radio('저녁', 'name="when" value="evening"')}</section>
    <pick-one group="where" value="here">가게에서</pick-one><pick-one group="where" value="home">집에서</pick-one><card-box><section>${radio('데워서', 'name="warm" value="yes"')}${long}${radio('그대로', 'name="warm" value="no" checked')}</section></card-box>${radio('봉투', 'name="bag"')}${radio('초', '')}<label><input type="checkbox">선물</label><input aria-label="메모"><input type="PASSWORD" aria-label="비밀번호">
    ${list('aria-label="포장"', '종이봉투', '상자', '바구니')}${list('', '한 개', '두 개')}<when-list name="아침에" first="여덟 시" second="아홉 시"></when-list><when-list name="저녁에" first="여섯 시" second="일곱 시"></when-list>${list('disabled', '배달', '가게')}
    <button>담기</button><button disabled>품절</button><div><a href="#map">지도</a><a href="#way" aria-disabled="true">길찾기</a></div><p>자세한 것은 <a href="#more" aria-disabled="true">여기</a>에 있어요</p><p aria-disabled="true"><button>닫힘</button></p><time-chip>10시</time-chip>
    <fieldset disabled><legend><button>접기</button></legend><time-chip>12시</time-chip>${radio('어제', 'name="was" value="one" checked')}${radio('그제', 'name="was" value="two"')}<label><input type="checkbox">포장</label><input aria-label="지난 메모">${list('', '지난 봉투', '지난 상자')}</fieldset>
    <nav>${radio('카드', 'name="pay" value="card" checked')}${radio('현금', 'name="pay" value="cash"')}</nav>`
  const job = { html, lang: 'ko', foundation: undefined, parts, assets: new Map(), frames: [] }, layout = await openHand(eyes, noFonts).layout(job, frame)
  const { files, lost } = await codeOf(html, parts, layout)
  assert.deepEqual(lost.filter(({ what }) => what.includes('one of several')), [])
  const page = await draw(eyes, compose({ ...job, css: '' }).leaving('')), screen = await runningFrom(folder, files), ticks = () => screen().filter(({ role }) => role === 'radio' || role === 'checkbox')
  await page.wants(frame)
  const isOff = ({ disabled, editable }: Props) => disabled === true || editable === false
  const inApp = (touched: number) => { const one = ticks()[touched]; if (one && !isOff(one)) (one['onPress'] as () => void)(); return ticks().map(one => one['aria-checked']) }
  const begins = await page.run(ticked, -1), each = [...begins.keys()]
  assert.deepEqual([inApp(-1), begins.filter(Boolean).length], [begins, 6])
  // From the first to the last, and back, so that each is touched again when another one of its group is on.
  for (const one of [...each, ...each.toReversed()]) assert.deepEqual(inApp(one), await page.run(ticked, one), `after ${one} was touched`)
  // A list opens where somebody touches it and closes once they chose, and no other one shows anything else then.
  const lists = () => screen().filter(({ role }) => role === 'combobox'), offered = () => screen().filter(({ role }) => role === 'option')
  const choose = (touched: number, nth: number) => { const one = lists()[touched]; if (one && !isOff(one)) { (one['onPress'] as () => void)(); (offered()[nth]!['onPress'] as () => void)() } return [lists().map(({ children }) => wordsIn(children)), offered().length] }
  assert.deepEqual(choose(-1, 0), [await page.run(chosen, -1, 0), 0])
  for (const one of [0, 1, 2, 3, 4, 5, 2, 0]) for (const nth of [1, 0, 1]) assert.deepEqual(choose(one, nth), [await page.run(chosen, one, nth), 0], `after ${nth} of ${one} was chosen`)
  // Nobody can use there what the page has turned off, and everything else. A link among words that is off is words alone.
  assert.deepEqual(screen().filter(({ role, onChangeText }) => onChangeText !== undefined || /^(?:button|link|radio|checkbox|combobox)$/.test(String(role))).map(isOff),
    await page.run(() => [...document.querySelectorAll('button, div > a, input, select')].map(e => e.matches(':disabled') || e.closest('[aria-disabled="true"]') !== null)))
  // Every toolkit says so of each of them: its code is another one where that is on.
  const off = boxesIn(layout).filter(box => box.attributes['disabled'] !== undefined && /^(?:a|button|input|select)$/.test(box.tag) && displayOf(box) !== 'inline'), ofKit = (all: typeof files, kit: string) => [...all].filter(([file]) => file.startsWith(kit))
  assert.equal(off.length, screen().filter(isOff).length)
  for (const one of off) {
    const { files: others } = await codeOf(html, parts, turnedOn(layout, one))
    for (const kit of ['swift/', 'compose/', 'react-native/', 'lib/']) assert.notDeepEqual(ofKit(others, kit), ofKit(files, kit), `${kit}: ${one.tag} ${one.mark}`)
  }
  // A piece of the page that is a function of its own in Kotlin has which of a group is on, wherever it asks for that.
  const pieces = (files.get('compose/SlowBreadScreen.kt') as string).split(/^(?=@Composable)/m), keptIn = (code: string) => [...code.matchAll(/^ +var (\w+) by remember/gm)].map(([, name]) => name!), names = keptIn(pieces.join(''))
  assert.deepEqual(pieces.flatMap(piece => names.filter(name => new RegExp(`\\b${name} ==? "`).test(piece) && !keptIn(piece).includes(name))), [])
  // Both keep what somebody writes, and only one of them shows it.
  const fields = () => screen().filter(props => 'onChangeText' in props && !isOff(props))
  for (const i of fields().keys()) (fields()[i]!['onChangeText'] as (words: string) => void)('rye-44')
  assert.deepEqual(fields().map(({ value, secureTextEntry }) => [value, secureTextEntry === true]), [['rye-44', false], ['rye-44', true]])
})

/** What somebody reaches who touches the page at each of these points, by the names that this attribute has for that. */
function reached(points: readonly (readonly [x: number, y: number])[], attribute: string, names: Readonly<Record<string, string>>): readonly (string | null)[] {
  return points.map(([x, y]) => {
    for (let one = document.elementFromPoint(x, y); one; one = one.parentElement) {
      const name = names[one.getAttribute(attribute) ?? '']
      if (name !== undefined) return name
    }
    return null
  })
}

test('a touch that goes through something of a page reaches the same in an app, wherever that stands there', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390')
  t.after(() => eyes.close())
  // What lies over the first two buttons is in something that has no box of its own, and what lies over all of them in something that lies there too. A line goes around what holds the field. One button is sold out, and one is covered by what takes the touch. What holds a button itself lies over the next one, with words and a colour that do not. Over those below lie a cover that only the styles write and that takes the touch, a list with its points, and a group of fields. The last thing is a link, and the one block in it does not take the touch.
  const html = `<style>* { box-sizing: border-box; margin: 0 } body { font: 16px/24px sans-serif } main { display: grid; grid-template-columns: minmax(0, 1fr); gap: 16px; padding: 20px } section { position: relative } button, input { display: block; width: 160px; height: 44px } .lined { outline: 2px solid #b06c34; outline-offset: 2px } i { position: absolute; inset: 0 }
      .veil, .mist, .haze, .tray, .shelf, .sold { pointer-events: none } .mist { display: contents } .haze, .haze i { position: fixed; inset: 0 } .haze i { background: #b06c3410 } .tray, .shelf, nav { position: fixed; right: 0; left: 0 } :is(.tray, .shelf) button { pointer-events: auto }
      .tray { top: 300px; display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); background: linear-gradient(90deg, #dca, #faf3e6) 0 0 / 120px 100% no-repeat } .shelf { top: 620px; background: #faf3e6 } nav { bottom: 0; background: #faf3e6 }
      .sheet, .points, .group { position: absolute; inset: 0; border: 0; padding: 0; pointer-events: none } .sheet::before { content: ''; position: absolute; inset: 0; background: #0008; pointer-events: auto } .group { display: flex } .row { display: block } .row p { pointer-events: none }</style>
    <main><section><button aria-label="담기"></button><span class="veil"><i></i></span></section><section><button aria-label="빼기"></button><div class="mist"><i></i></div></section><section class="lined"><input aria-label="이름"></section><section class="sold"><button aria-label="품절"></button></section><section><button aria-label="가려진 것"></button><i></i></section><button aria-label="아래 것"></button>
      <section><button aria-label="덮인 것"></button><span class="sheet"></span></section><section><button aria-label="목록 뒤"></button><ul class="points"><li>굽는 중</li></ul></section><section><button aria-label="칸 뒤"></button><fieldset class="group"><legend>받는 곳</legend><p>가게</p></fieldset></section><section><a class="row" href="/rye" aria-label="호밀빵"><p aria-label="호밀빵">호밀빵</p></a></section></main>
    <div class="haze"><i></i></div><div class="tray"><p>오늘 구웠어요</p><button aria-label="주문"></button></div><div class="shelf">내일도 구워요<button aria-label="더 보기"></button></div><nav>모두 세 개</nav>`
  const job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }, layout = await openHand(eyes, noFonts).layout(job, frame), all = boxesIn(layout)
  // None of them is on the edge of something, which can be a pixel away.
  const points = Array.from({ length: 22 }, (_, i) => Array.from({ length: 58 }, (_, j) => [6 + 18 * i, 6 + 12 * j] as const)).flat()
  const on = async (page: string, attribute: string, nameOf: (box: LayoutBox) => string | undefined) => {
    const drawn = await draw(eyes, page)
    try { await drawn.wants(frame); return await drawn.run(reached, points, attribute, Object.fromEntries(all.flatMap(box => { const name = nameOf(box), label = box.attributes['aria-label']; return name === undefined || label === undefined ? [] : [[name, label]] }))) } finally { await drawn.close() }
  }
  const was = await on(compose({ ...job, css: '' }).leaving(''), 'aria-label', box => box.attributes['aria-label']), { screen } = screenOf(layout, { frame, pictureAt: () => undefined })
  assert.deepEqual(new Set(was), new Set([null, '담기', '빼기', '이름', '아래 것', '주문', '목록 뒤', '칸 뒤', '호밀빵', '더 보기']))
  const inRows = (node: Node): Node => withEach(node.is === 'grid' ? lettingThrough(ungridded(node, () => undefined)) : node, inRows)
  for (const tree of [screen, turned(screen, inRows)]) assert.deepEqual(await on(laidAgain(tree, false), AT, box => box.mark), was)
  // Compose gives a touch to what lies behind a colour. So only what takes it there is told to, and that is none of these but the bar and what the styles write over a button.
  const { files, lost } = await codeOf(html, [], layout), called = new Map(all.map(box => [box.mark, box.attributes['class']]))
  assert.equal(String(files.get('compose/SlowBreadScreen.kt')).split('.pointerInput(Unit) {}').length, 3)
  assert.deepEqual(lost.filter(({ what }) => what.endsWith('lets a touch through')).map(one => `${one.in.split('/')[0]}: ${called.get(one.what.split(':')[0]!)}`).toSorted(), ['compose: sold', 'lib: shelf', 'swift: shelf'])
})

test('a link among words can be pressed in every kind of code, and one that is off or is no link cannot', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), frame = frameOf('390'), folder = await mkdtemp(join(tmpdir(), 'design-linked-'))
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  // Two stand in a sentence, which goes on in another line within one of them. Some are all that stands on their line, two of them beside each other, and one leads back to the top. One is in a component that has no other words than lines which end between two of them, and that stands in another one as well. Another component has two, of which one has two looks, and the last one has a button as well. One takes a touch in words that let it through. One line is no link, and has a colour behind all of it.
  const parts = [{ name: 'day-note', html: '<p style="word-break: keep-all">{day}은 쉬어요. <a href="{to}">다른 날 보기</a></p>' }, { name: 'week-card', html: '<section><p>이번 주</p><day-note day="{day}" to="{to}"></day-note></section>' }, { name: 'shop-rules', html: '<p>{shop}의 <a class="terms" href="/terms">이용<b>약관</b></a>과 <a href="/privacy">개인정보</a></p>' }, { name: 'ask-first', html: '<div><button>닫기</button><p>자세한 것은 <a href="/help">도움말</a>에 있어요.</p></div>' }]
  const html = `<style>* { margin: 0 } body { font: 16px/24px sans-serif } .pale { pointer-events: none } .pale a { pointer-events: auto }</style>
    <p>담기를 누르면 <a href="/terms">이용약관</a>과 <a href="/privacy">개인정보를 어떻게 모으고 쓰고 지우는지 적은 글</a>에 동의해요.</p>
    <ul><li><a href="#today">오늘의 빵</a></li><li><a href="#week">이번 주의 빵</a><a href="#week">모두</a></li></ul><p><a href="">맨 위로</a></p><p><mark>오늘은 일찍 닫아요</mark></p>
    <day-note day="월요일" to="/tuesday"></day-note><day-note day="수요일" to="/thursday"></day-note><week-card day="금요일" to="/saturday"></week-card><shop-rules shop="가게"></shop-rules><ask-first></ask-first><div class="pale">저녁에는 <a href="/back">뒷문</a>으로 오세요.</div>
    <p>자세한 것은 <a href="#more" aria-disabled="true">여기</a>에 있고, <a href="#soon" style="pointer-events: none">곧 열 곳</a>과 <a>이름</a>은 그냥 글이에요.</p>`
  const job = { html, lang: 'ko', foundation: undefined, parts, assets: new Map(), frames: [] }, layout = await openHand(eyes, noFonts).layout(job, frame), { files } = await codeOf(html, parts, layout)
  const page = await draw(eyes, compose({ ...job, css: '' }).leaving('')), all = (await runningFrom(folder, files))(), links = all.filter(({ role }) => role === 'link')
  await page.wants(frame)
  assert.deepEqual(links.map(({ children }) => wordsIn(children)), await page.run(() => [...document.querySelectorAll('a[href]:not([aria-disabled])')].filter(e => getComputedStyle(e).pointerEvents !== 'none').flatMap(e => [...e.childNodes].map(one => one.textContent))))
  // React Native tells a screen reader of no link inside of a text that says nothing else, so that text has to be the link.
  const kidsOf = ({ children }: Props): readonly (Made | null)[] => [children].flat() as (Made | null)[], texts = all.flatMap(kidsOf).filter(one => one?.type === 'Text').map(one => one!.props)
  assert.deepEqual(texts.filter(text => kidsOf(text).some(one => one?.props?.['role'] === 'link' && wordsIn(one) === wordsIn(text['children']))), [])
  assert.deepEqual(texts.filter(({ style }) => (style as Props | undefined)?.['backgroundColor'] !== undefined).map(({ children }) => wordsIn(children)), ['오늘은 일찍 닫아요'])
  // What one in a component does is for each of its places to say, as it is for a button.
  const heard: string[] = [], hears = (what: string) => () => { heard.push(what) }
  for (const [name, given] of Object.entries({ DayNote: { onPress: hears('다른 날') }, WeekCard: { onPress: hears('이번 주') }, ShopRules: { onTerms: hears('약관'), onLink: hears('개인정보') }, AskFirst: { onButton: hears('닫기'), onLink: hears('도움말') } })) {
    for (const { role, onPress } of (await running(join(folder, `react-native/${name}.tsx`), name, given))()) if (role === 'link' || role === 'button') (onPress as () => void)()
  }
  assert.deepEqual(heard, ['다른 날', '이번 주', '약관', '약관', '개인정보', '닫기', '도움말'])
  // The other kinds of code do not run here. What a place gives has to go on there to what is touched.
  for (const [file, touched, given] of [['swift/AskFirst.swift', /(?:\(action|"link"): (\w+)/g, ['button', 'link']], ['compose/AskFirst.kt', /\bonClick = (\w+)/g, ['onButton', 'onLink']], ['lib/src/slow_bread_ask_first.dart', /\bonTap: (\w+)/g, ['onButton', 'onLink']]] as const) {
    assert.deepEqual([...String(files.get(file)).matchAll(touched)].map(([, name]) => name), given)
  }
  // The code of every toolkit is another one where one of them leads nowhere.
  const nowhere = (box: LayoutBox, one: LayoutBox): LayoutBox => { const { href, ...others } = box.attributes; return { ...box, attributes: box === one ? others : box.attributes, kids: box.kids.map(kid => (isWords(kid) ? kid : nowhere(kid, one))) } }
  const ofKit = (all: typeof files, kit: string) => [...all].filter(([file]) => file.startsWith(kit) && /\.(?:swift|kt|tsx|dart)$/.test(file)), leading = boxesIn(layout).filter(box => box.attributes['href'] !== undefined && box.attributes['disabled'] === undefined && box.style['pointer-events'] !== 'none')
  // The one with two looks is two texts in the code.
  assert.equal(leading.length, links.length - 1)
  for (const one of leading) {
    const { files: others } = await codeOf(html, parts, nowhere(layout, one))
    for (const kit of ['swift/', 'compose/', 'react-native/', 'lib/']) assert.notDeepEqual(ofKit(others, kit), ofKit(files, kit), `${kit}: ${one.attributes['href']}`)
  }
  const { screen } = screenOf(layout, { frame, pictureAt: () => undefined }), touchedIn = (node: Node): readonly Node[] => (node.through === 'all' ? [] : [node, ...heldBy(node).flatMap(touchedIn)])
  assert.equal([screen.body, ...[...screen.under, ...screen.over].map(one => one.node)].flatMap(touchedIn).filter(isLinked).length, nodesOf(screen).filter(isLinked).length)
})

/** The lines that a line of code stands in, from the nearest. What a call ends with leads on to where that begins. */
function around(lines: readonly string[], at: number): readonly number[] {
  const deep = (line: string) => line.search(/\S/), all: number[] = []
  let depth = deep(lines[at]!)
  for (let i = at - 1; i >= 0; i--) {
    const line = lines[i]!
    if (!line.trim() || deep(line) >= depth) continue
    all.push(i)
    depth = deep(line) + (line.trim().startsWith(')') ? 1 : 0)
  }
  return all
}

test('what somebody does in something that closes is still there when that opens again', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), folder = await mkdtemp(join(tmpdir(), 'design-closed-'))
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  const tick = (label: string) => `<label><input type="checkbox">${label}</label>`, long = '<p>빵</p>'.repeat(60), parts = [{ name: 'fold-box', html: '<details><summary>{title}</summary><slot></slot></details>' }]
  // One opens over the page, and has words below its title as well. One has so much in it that it would be a function of its own elsewhere, and another one that closes. One is a component.
  const html = `<style>* { margin: 0 } .over { position: relative } nav { position: absolute; top: 100%; left: 0; background: #fff }</style>
    <details class="over"><summary>메뉴</summary><p>오늘은 쉽니다.</p>${tick('알림')}<nav>${tick('조용히')}<input aria-label="메모"><p>지도</p></nav></details>
    <details><summary>이야기</summary><section>${tick('더 듣기')}${long}</section><details><summary>더 보기</summary>${tick('자주')}</details></details>
    <fold-box title="주문"><section>${tick('봉투')}${long}</section></fold-box>`
  const { files } = await codeOf(html, parts, await openHand(eyes, noFonts).layout({ html, lang: 'ko', foundation: undefined, parts, assets: new Map(), frames: [] }, frameOf('390'))), screen = await runningFrom(folder, files)
  const press = (one: Props) => (one['onPress'] as () => void)(), turn = (isOpen: boolean) => { for (let n = 0; n < 9; n++) { const one = screen().find(props => props['aria-expanded'] === !isOpen); if (one) press(one) } }
  const values = () => screen().flatMap(props => (props['role'] === 'checkbox' ? [props['aria-checked']] : 'onChangeText' in props ? [props['value']] : []))
  turn(true)
  for (const one of screen()) { if (one['role'] === 'checkbox') press(one); if ('onChangeText' in one) (one['onChangeText'] as (words: string) => void)('rye-44') }
  const done = values()
  assert.deepEqual(done.toSorted(), ['rye-44', true, true, true, true, true])
  turn(false)
  assert.deepEqual(values(), [])
  turn(true)
  assert.deepEqual(values(), done)
  // Compose and Flutter drop what closes as well, and all that it keeps, by itself or in a function or a widget of its own.
  const linesOf = (file: string) => (files.get(file) as string).split('\n'), standsIn = (lines: readonly string[], what: RegExp) => lines.flatMap((line, i) => (what.test(line) ? [around(lines, i).map(at => lines[at]!.trim())] : []))
  const kotlin = linesOf('compose/SlowBreadScreen.kt'), dart = linesOf('lib/src/slow_bread_screen.dart')
  const keeping = kotlin.join('\n').split(/^(?=@Composable)/m).filter(piece => /^ +va[lr] .*\bremember/m.test(piece)).flatMap(piece => /\bfun (\w+)/.exec(piece)?.slice(1) ?? []), stateful = dart.flatMap(line => /^class (_\w+) extends StatefulWidget/.exec(line)?.slice(1) ?? [])
  const remembered = standsIn(kotlin, new RegExp(`^ +(?:va[lr] .*\\bremember|(?:${keeping.join('|')})\\()`)), kept = standsIn(dart, new RegExp(`\\b(?:${['_', ...stateful].join('|')})\\(\\)`))
  assert.ok(remembered.length >= done.length, kotlin.join('\n'))
  assert.deepEqual(remembered.flat().filter(head => /^(?:if \(is\w*Open\)|Folds\(|FoldBox\()/.test(head)), [], kotlin.join('\n'))
  assert.deepEqual(kept.flat().filter(head => /^(?:if \(_\w+\.isShowing\)|over: |Folds\(|SlowBreadFoldBox\()/.test(head)), [], dart.join('\n'))
  // A list in Flutter has a space on both sides of everything in it, so what is closed is not in it.
  const [list] = around(dart, dart.findLastIndex(line => /^ +Opens\($/.test(line))), beside = dart.filter((line, i) => /^ +[^\s)\]]/.test(line) && around(dart, i)[0] === list)
  assert.deepEqual(beside.map(line => line.trim().split('(')[0]), ['Opens', 'if '], dart.join('\n'))
})

/** How far something is turned, from none to all the way around. */
const turnOf = (degrees: string): string => `${((parseFloat(degrees) % 360) + 360) % 360}deg`
/** All the words of a page that somebody can see, one after the other, and how far each thing there is turned. What is closed shows only its title. */
function seenIn(box: LayoutBox): readonly string[] {
  const isShut = box.tag === 'details' && box.attributes['open'] === undefined, { rotate } = box.style
  return [...(rotate === undefined ? [] : [turnOf(rotate)]), ...box.kids.flatMap(kid => (isWords(kid) ? [kid.text.trim()].filter(Boolean) : isUnseen(kid) || (isShut && kid.tag !== 'summary') ? [] : seenIn(kid)))]
}
/** What each title of a page is called, for those with words that nobody sees. */
const titlesIn = (layout: LayoutBox) => boxesIn(layout).filter(({ tag }) => tag === 'summary').map(box => { const { means: { whole: isWhole, label } } = meansOf(box); return isWhole ? label : undefined })
/** The same of a screen of React Native. */
const seenOn = (all: readonly Props[]): readonly string[] => all.flatMap(({ style, children }) => {
  const turns = [style].flat(Infinity).flatMap(one => (one as { transform?: readonly { rotate?: string }[] } | undefined)?.transform ?? []).flatMap(({ rotate }) => (rotate === undefined ? [] : [turnOf(rotate)]))
  return [...turns, ...[children].flat(Infinity).filter(one => typeof one === 'string')]
})

test('a title says what it says on the page each time that somebody opens or closes its part, and is turned as it is there', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), frame = frameOf('390'), folder = await mkdtemp(join(tmpdir(), 'design-titles-'))
  t.after(async () => { await eyes.close(); await rm(folder, { recursive: true, force: true }) })
  // One of them is a component that is given something by the name that the code has for whether a part is open. One opens over the page, and one is open to begin with. Two have words for those who do not see the page.
  const all = ['over', 'sign', 'arrow', 'worded', 'fold-box', 'heard', 'over heard', 'sign'], heard = '<i class="shut">열기</i><i class="open">닫기</i>'
  const page = (open: readonly boolean[]) => {
    const as = (nth: number) => (open[nth] ? ' open' : ''), parts = [{ name: 'fold-box', html: `<details${as(4)}><summary>{is-open}</summary><slot></slot></details>` }], sheet = `<style>* { margin: 0 } summary { display: flex; gap: 8px; list-style: none } .over { position: relative } nav { position: absolute; top: 100%; left: 0; background: #fff }
      summary::after { content: "펼치기" } [open] > summary::after { content: "접기" } .arrow > summary::after { content: "›"; rotate: 90deg } .arrow[open] > summary::after { content: "›"; rotate: 270deg } .worded > summary::after, .heard > summary::after { content: none } .heard > summary { display: block } [open] > summary > .shut, details:not([open]) > summary > .open { display: none } i { position: absolute; width: 1px; height: 1px; overflow: hidden }</style>`
    return { html: `${sheet}<details class="over"${as(0)}><summary>메뉴</summary><nav><p>빵 목록</p></nav></details><details${as(1)}><summary>몇 시에 여나요?</summary><p>여덟 시</p></details><details class="arrow"${as(2)}><summary>오는 길</summary><p>정류장 앞</p></details>
      <details class="worded"${as(3)}><summary><b class="shut">더 보기</b><b class="open">그만 보기</b></summary><p>호밀빵</p></details><fold-box is-open="주문"><p>두 개</p></fold-box><details class="heard"${as(5)}><summary>남은 빵${heard}</summary><p>세 개</p></details>
      <details class="over heard"${as(6)}><summary>지도${heard}</summary><nav><p>정류장 앞</p></nav></details><details${as(7)}><summary>쉬는 날</summary><p>월요일</p></details>`, lang: 'ko', foundation: undefined, parts, assets: new Map(), frames: [] }
  }
  let open: readonly boolean[] = all.map((_, i) => i === all.length - 1)
  const job = page(open), layout = await hand.layout(job, frame), { files, lost } = await codeOf(job.html, job.parts, layout), screen = await runningFrom(folder, files), titles = () => screen().filter(props => props['aria-expanded'] !== undefined)
  assert.deepEqual(lost.filter(({ what }) => what.includes('title')), [])
  const now = () => [titles().map(props => props['aria-expanded']), titles().map(props => props['aria-label']), seenOn(screen())]
  assert.deepEqual(now(), [open, titlesIn(layout), seenIn(layout)])
  for (const nth of [...all.keys(), ...all.keys()]) {
    open = open.map((is, i) => (i === nth ? !is : is))
    ;(titles()[nth]!['onPress'] as () => void)()
    const read = await hand.layout(page(open), frame)
    assert.deepEqual(now(), [open, titlesIn(read), seenIn(read)], `after somebody pressed ${all[nth]}`)
  }
})

test('what is long in Kotlin is in several functions, and what has to stay where it is in none of them', () => {
  const kid = (name: string, lines: number) => Array.from({ length: lines }, (_, i) => `${name} ${i}`), kids = [kid('rye', 90), kid('tick', 2), kid('oat', 30), kid('spelt', 90), kid('plain', 90), kid('note', 3), kid('last', 8)]
  const pieces = piecesOf(kids, i => i === 1 || i === 5), begin = (all: typeof pieces) => all.filter(one => !one.stays).map(one => one.code[0])
  assert.deepEqual(pieces.flatMap(one => one.code), kids.flat())
  // Two of them are one function where that is short enough, and a few lines beside what stays are none.
  assert.deepEqual(begin(pieces), ['rye 0', 'oat 0', 'plain 0'])
  assert.deepEqual(begin(piecesOf(kids.slice(0, 2), () => false)), [])
})
