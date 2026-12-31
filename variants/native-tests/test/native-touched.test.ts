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
import { startBrowser } from '../src/eyes/browser.ts'
import type { LayoutBox } from '../src/eyes/layout.ts'
import { draw } from '../src/eyes/look.ts'
import { withCustomFound } from '../src/fonts.ts'
import { displayOf, isWords } from '../src/native/words.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { browser, drawing, noFonts } from './program.ts'

type Props = Readonly<Record<string, unknown>>
interface Made { readonly type: string | ((props: Props) => unknown); readonly props: Props }
/** Everything that a screen has on it now, as React Native is told of it. A value stays for as long as what keeps it is drawn at the same place. */
async function running(file: string, screen: string): Promise<() => readonly Props[]> {
  const { outputFiles: [code] } = await build({ entryPoints: [file], bundle: true, write: false, packages: 'external', format: 'cjs', jsx: 'automatic', logLevel: 'silent' })
  const kept = new Map<string, unknown>(), make = (type: Made['type'], props: Props): Made => ({ type, props })
  let at = '', nth = 0
  const useState = (first: unknown) => {
    const name = `${at} ${nth++}`
    if (!kept.has(name)) kept.set(name, first)
    return [kept.get(name), (next: unknown) => { kept.set(name, next) }]
  }
  // Each view of React Native is its name here.
  const views = new Proxy({ StyleSheet: { create: (styles: unknown) => styles } }, { get: (own, name) => Reflect.get(own, name) ?? name })
  const packages: Readonly<Record<string, unknown>> = { react: { useState }, 'react/jsx-runtime': { jsx: make, jsxs: make, Fragment: 'Fragment' }, 'react-native': views, 'react-native-svg': views, 'react-native-safe-area-context': { useSafeAreaInsets: () => ({ top: 0, right: 0, bottom: 0, left: 0 }) } }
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
  return () => shown(make(module.exports[screen]!, {}), '')
}

/** All that is on a page, and the page with one of it turned on. */
const boxesIn = (box: LayoutBox): readonly LayoutBox[] => [box, ...box.kids.flatMap(kid => (isWords(kid) ? [] : boxesIn(kid)))]
function turnedOn(box: LayoutBox, one: LayoutBox): LayoutBox {
  const { disabled, ...others } = box.attributes
  return { ...box, attributes: box === one ? others : box.attributes, kids: box.kids.map(kid => (isWords(kid) ? kid : turnedOn(kid, one))) }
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
  const codeOf = (layout: LayoutBox) => nativeOf({ name: 'slow-bread', phone: { frame, layout, others: [], fonts: withCustomFound({ find: async () => undefined, licence: async () => undefined }, []) }, source: { sheet: html, lang: 'ko', parts, components: componentsOf(parts, html).components }, values: undefined, pictures: new Map(), svgs: new Map() })
  const { files, lost } = await codeOf(layout)
  assert.deepEqual(lost.filter(({ what }) => what.includes('one of several')), [])
  for (const [file, data] of files) if (file.startsWith('react-native/')) { await mkdir(dirname(join(folder, file)), { recursive: true }); await writeFile(join(folder, file), data) }
  const page = await draw(eyes, compose({ ...job, css: '' }).leaving('')), screen = await running(join(folder, 'react-native/SlowBreadScreen.tsx'), 'SlowBreadScreen'), ticks = () => screen().filter(({ role }) => role === 'radio' || role === 'checkbox')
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
    const { files: others } = await codeOf(turnedOn(layout, one))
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
