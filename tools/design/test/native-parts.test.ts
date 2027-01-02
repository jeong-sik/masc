// The parts of a design as components for apps: one view for all the places of a
// part, with what each of them gives it, and word of those that no view can draw.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { basename, join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { promisify } from 'node:util'
import { componentsOf } from '../src/carry/components/part.ts'
import { inParts } from '../src/carry/native-parts.ts'
import type { Part } from '../src/expand.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { type Node, nodesIn, nodesOf, type Screen } from '../src/native/screen.ts'
import { namesFor } from '../src/native/parts.ts'
import { screenOf } from '../src/native/tree.ts'
import { frameOf } from '../src/serve/draft.ts'
import { type Hand, openHand } from '../src/studio.ts'
import { areas, AT, awayFrom, fromComponents, laidAgain } from './native/relaid.ts'
import { browser, drawing, noFonts, start } from './program.ts'

const jobOf = (html: string, parts: readonly Part[] = []) => ({ html, lang: 'ko', foundation: undefined, parts, assets: new Map(), frames: [] }), frame = frameOf('390')
/** A page as a release reads it, with its parts as components. */
const readFrom = async (hand: Hand, html: string, parts: readonly Part[]) => inParts({ sheet: html, lang: 'ko', parts, components: componentsOf(parts, html).components }, await hand.layout(jobOf(html, parts), frame), 'order-desk', (boxes, uses) => screenOf(boxes, { frame, pictureAt: () => undefined, uses }))
/** What the components draw lies on every phone where the page has it. */
async function stands(hand: Hand, html: string, parts: readonly Part[], drawn: Screen): Promise<void> {
  for (const width of ['360', '390', '430']) {
    const was = areas(await hand.layout(jobOf(html, parts), frameOf(width)), box => box.mark), is = areas(await hand.layout(jobOf(laidAgain(drawn, false)), frameOf(width)), box => box.attributes[AT])
    assert.deepEqual(awayFrom(was, is), [], `on ${width}`)
  }
}
/** What a node says to whoever reads it or hears it, and what is in it. */
const saidBy = ({ mark, means: { label, done }, ...node }: Node) => [mark, label, done, ...(node.is === 'words' ? node.runs.map(run => run.text) : node.is === 'field' ? [node.hint, node.value, node.on, node.offers?.map(one => one.text)] : [])]

test('a component that is given what a place gives its part draws what the page has there, on every phone', { ...drawing, timeout: 120_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts), at = new URL('../scripts/phone/', import.meta.url), folder = new URL('order-desk/', at)
  t.after(() => eyes.close())
  const html = await readFile(new URL('order-desk.html', at), 'utf8'), parts = await Promise.all((await readdir(folder)).map(async file => ({ name: basename(file, '.html'), html: await readFile(new URL(file, folder), 'utf8') })))
  const { screen } = await readFrom(hand, html, parts), drawn = fromComponents(screen)
  assert.ok(screen.components.length > 0)
  assert.deepEqual(nodesOf(drawn).map(saidBy), nodesOf(screen).map(saidBy))
  await stands(hand, html, parts, drawn)
})

test('a part that no view of its own can draw is written out, and somebody is told', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts)
  t.after(() => eyes.close())
  // Of two that are the outermost ones of a part nobody can tell which one somebody pressed. What is in a field is told from what a button beside it does.
  const sized = 'style="width: 80px; height: 40px; border: 0"', odd = {
    'both-terms': '<dt>{name}</dt><dd>{value}</dd>', 'qty-buttons': `<button ${sized}>덜기</button><button ${sized}>더하기</button>`, 'bread-row': '<section style="display: flex"><qty-buttons></qty-buttons></section>', 'ask-name': `<input aria-label="이름" ${sized}><button ${sized}>보내기</button>`, 'fresh-word': '<em>{name}</em>', 'thick-line': '<hr style="height: {high}px">',
    'next-step': '<style>.step { counter-increment: step } .step::before { content: counter(step) }</style><p class="step">{name}</p>',
  }
  const parts = Object.entries({ ...odd, 'plain-line': '<p>{name}</p>', 'ask-row': '<section style="display: flex"><ask-name></ask-name></section>' }).map(([name, html]) => ({ name, html })), html = `<style>body { font: 16px/1.5 Pretendard, sans-serif } * { margin: 0 }</style><dl><both-terms name="빵" value="4,500원"></both-terms></dl><p>오늘은 <fresh-word name="새로 구운"></fresh-word> 빵이 있어요.</p>
    <thick-line high="2"></thick-line><thick-line high="9"></thick-line><next-step name="반죽을 펴요"></next-step><next-step name="화덕에 넣어요"></next-step><plain-line name="식빵"></plain-line><plain-line name="바게트"></plain-line><bread-row></bread-row><ask-row></ask-row>`
  const { screen, lost } = await readFrom(hand, html, parts), drawn = new Set(nodesOf(screen).flatMap(({ use }) => (use?.is === undefined ? [] : [use.part])))
  assert.deepEqual([...drawn], ['plain-line', 'ask-row'])
  assert.deepEqual(screen.components.find(({ part }) => part === 'ask-row')?.takes.map(({ is }) => is), ['state', 'action'])
  assert.deepEqual(new Set(lost.map(({ what }) => what.split(' ')[0])), new Set(Object.keys(odd)))
  await stands(hand, html, parts, fromComponents(screen))
})

test('native components share literal CSS words but leave counters and attributes at each use', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts)
  t.after(() => eyes.close())
  const parts = Object.entries({
    'fixed-tag': '<p class="fixed">{name}</p>',
    'listed-step': '<p class="step">{name}</p>',
    'with-label': '<p class="labeled" title="{label}">{name}</p>',
    'letter-row': '<li>{name}</li>',
    'arrow-row': '<li>{name}</li>',
    'new-tag': '<p data-kind="a,b" class="tag">{name}</p>',
  }).map(([name, html]) => ({ name, html }))
  const html = `<style>
    body { font: 16px/1.5 sans-serif; counter-reset: step } * { margin: 0 }
    .fixed::before { content: "v2 " !important }
    .step { counter-increment: step }
    .step::before { content: counter(step, lower-alpha) " " }
    .labeled::after { content: attr(title) }
    ol { list-style-type: upper-alpha }
    ul { list-style-type: "→ " }
    .unrelated::after, :is(.tag, .badge)[data-kind="a,b"]::before { content: "new " }
  </style>
  <fixed-tag name="Oat"></fixed-tag><fixed-tag name="Rye"></fixed-tag>
  <listed-step name="Start"></listed-step><listed-step name="Finish"></listed-step>
  <with-label name="Leaf" label="Green"></with-label>
  <ol><letter-row name="One"></letter-row><letter-row name="Two"></letter-row></ol>
  <ul><arrow-row name="East"></arrow-row><arrow-row name="West"></arrow-row></ul>
  <new-tag name="Moss"></new-tag><new-tag name="Pine"></new-tag>`
  const { screen, lost } = await readFrom(hand, html, parts)
  const used = nodesOf(screen).flatMap(({ use }) => (use?.is === undefined ? [] : [use.part]))
  assert.deepEqual(used.toSorted(), ['arrow-row', 'arrow-row', 'fixed-tag', 'fixed-tag', 'new-tag', 'new-tag'])
  for (const part of ['arrow-row', 'fixed-tag', 'new-tag']) {
    const views = nodesOf(screen).filter(node => node.use?.part === part)
    assert.equal(new Set(views.map(node => node.use!.is)).size, 1)
  }
  const omitted = new Set(lost.map(({ what }) => what.split(' ')[0]))
  for (const part of ['listed-step', 'with-label', 'letter-row']) assert.ok(omitted.has(part), part)
  const drawn = fromComponents(screen)
  assert.deepEqual(nodesOf(drawn).map(saidBy), nodesOf(screen).map(saidBy))
  const words = nodesOf(drawn).flatMap(node => node.is === 'words' ? node.runs.map(run => run.text) : []).join('')
  for (const shown of ['v2 Oat', 'v2 Rye', 'a Start', 'b Finish', 'Green', 'A.', 'B.', 'East', 'West', 'new Moss', 'new Pine']) assert.ok(words.includes(shown), shown)
  assert.equal(words.split('→').length - 1, 2)
})

test('a part that is off because of what is around it says so in its name, and one that turns itself off does not', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts)
  t.after(() => eyes.close())
  const parts = Object.entries({
    // This is on only where it is given a look, and the next has the name that this one would have where it is off.
    'time-chip': '<button class="{tone}"><slot></slot></button>', 'time-chip-off': '<p>{name}</p>',
    // These are given what turns them off. A browser does not ask what `disabled` says.
    'order-button': '<button disabled="{disabled}"><slot></slot></button>', 'order-card': '<fieldset disabled="{closed}"><time-chip tone="picked">15시</time-chip></fieldset>',
    // These stand nowhere but where they are off, and the last of them is never on.
    'day-tag': '<button>오늘</button>', 'pick-one': '<button aria-disabled="{closed}">고르기</button>', 'run-button': '<button disabled>멈춤</button>',
    // What this is given cannot stand in the name of a file.
    'bread-note': '<button class="{tone}">빵</button>',
  }).map(([name, html]) => ({ name, html }))
  const html = `<style>body { font: 16px/1.5 Pretendard, sans-serif } * { margin: 0 } .late { padding: 4px } .picked { padding: 8px }</style><fieldset disabled><time-chip>12시</time-chip><time-chip>13시</time-chip><time-chip tone="late">14시</time-chip>
    <run-button></run-button><day-tag></day-tag><bread-note tone="급함"></bread-note></fieldset><time-chip tone="picked">10시</time-chip><order-button>담기</order-button><order-button disabled>품절</order-button><run-button></run-button>
    <order-card></order-card><order-card closed="false"></order-card><pick-one closed="true"></pick-one><time-chip-off name="쉬는 시간"></time-chip-off><bread-note tone="느긋함"></bread-note>`
  const { screen } = await readFrom(hand, html, parts)
  assert.deepEqual(screen.components.map(({ name, part, body }) => [name, part, nodesIn(body).some(({ means }) => means.disabled)]), [
    ['BreadNoteOff', 'bread-note', true], ['BreadNote느긋함', 'bread-note', false], ['DayTagOff', 'day-tag', true], ['OrderButton', 'order-button', false], ['OrderButtonDisabled', 'order-button', true],
    ['OrderCard', 'order-card', false], ['OrderCardClosed', 'order-card', true], ['PickOneClosed', 'pick-one', true], ['RunButton', 'run-button', true],
    ['TimeChipLateOff', 'time-chip', true], ['TimeChipOff', 'time-chip-off', false], ['TimeChipOff2', 'time-chip', true], ['TimeChipPicked', 'time-chip', false], ['TimeChipPickedOff', 'time-chip', true],
  ])
})

test('what a part is called does not hang on how many of it are off', { ...drawing, timeout: 60_000 }, async t => {
  const eyes = await startBrowser(browser!), hand = openHand(eyes, noFonts)
  t.after(() => eyes.close())
  // The first three buttons are off for both reasons where they look the same. The second looks otherwise in a wide fieldset, which has no other name than that, and the third looks otherwise in a wide place for both reasons again. The time chip has three looks, each for both reasons, and two of them were given the same. Two of the three chips to pick have a radio that is off, and since nobody sees that, all of them look the same.
  // The last two have one look that was given two things, and one that was given only what most of the others were. Nobody sees of the second of them that it is off.
  const parts = [
    ...['gift-button', 'order-button', 'run-button'].map(name => ({ name, html: '<button disabled="{disabled}">포장</button>' })), { name: 'time-chip', html: '<button class="{tone}" disabled="{disabled}">10시</button>' },
    { name: 'pick-chip', html: '<label style="display: inline-block; position: relative; padding: 8px 12px; border: 1px solid #333"><input type="radio" style="position: absolute; inset: 0; opacity: 0">10시</label>' },
    { name: 'day-tag', html: '<button class="{tone}">오늘</button>' }, { name: 'pick-one', html: '<label class="{tone}"><input type="radio" style="position: absolute; inset: 0; opacity: 0">집에서</label>' },
  ]
  const html = `<style>body { font: 16px/1.5 Pretendard, sans-serif } * { margin: 0 } button { border: 0; padding: 4px } .wide button { padding: 12px } .high button { padding: 8px } label { display: inline-block; position: relative; padding: 4px } .wide label { padding: 12px }</style><fieldset disabled><gift-button></gift-button><order-button></order-button><run-button></run-button><pick-chip></pick-chip><pick-chip></pick-chip></fieldset>
    <gift-button disabled></gift-button><gift-button disabled></gift-button><order-button disabled></order-button><order-button disabled></order-button><run-button disabled></run-button><pick-chip></pick-chip>
    <fieldset class="wide" disabled><order-button></order-button><run-button></run-button></fieldset><p class="wide"><run-button disabled></run-button><run-button disabled></run-button></p>
    <fieldset disabled><time-chip tone="plain"></time-chip></fieldset><time-chip tone="a" disabled></time-chip><time-chip tone="a" disabled></time-chip>
    <fieldset class="high" disabled><time-chip tone="plain"></time-chip><time-chip tone="plain"></time-chip></fieldset><p class="high"><time-chip tone="b" disabled></time-chip></p>
    <fieldset class="wide" disabled><time-chip tone="plain"></time-chip></fieldset><p class="wide"><time-chip tone="b" disabled></time-chip><time-chip tone="b" disabled></time-chip></p>
    <fieldset disabled><day-tag tone="plain"></day-tag><day-tag tone="plain"></day-tag><day-tag tone="late"></day-tag><pick-one tone="late"></pick-one></fieldset><fieldset class="wide" disabled><day-tag tone="plain"></day-tag></fieldset>
    <pick-one tone="plain"></pick-one><pick-one tone="plain"></pick-one><p class="wide"><pick-one tone="plain"></pick-one></p>`
  const { screen } = await readFrom(hand, html, parts)
  assert.deepEqual(screen.components.map(({ name, body }) => [name, body.pad.top]), [
    ['DayTagLateOff', 4], ['DayTagPlainOff', 12], ['GiftButtonOff', 4], ['OrderButtonDisabled', 4], ['OrderButtonOff', 12], ['PickChip', 9], ['PickOneLate', 4], ['PickOnePlain', 12], ['RunButtonDisabled', 12], ['RunButtonOff', 4], ['TimeChipADisabled', 4], ['TimeChipBDisabled', 12], ['TimeChipPlainOff', 8],
  ])
})

test('as many looks as can have a name of their own get one, and the first of them the one that it would rather have', () => {
  const named = (...all: readonly (readonly string[])[]) => { const looks = all.map(names => ({ names: new Map(names.map(name => [name, name])) })), goes = namesFor(looks); return looks.map(look => goes.get(look)) }
  assert.deepEqual(named(['off', 'a'], ['off', 'b']), ['off', 'b'])
  assert.deepEqual([named(['off', 'a'], ['off']), named(['off'], ['off', 'a'])], [['a', 'off'], ['off', 'a']])
  // The last one needs a name that another has, and that one needs the name of a third.
  assert.deepEqual([named(['off', 'a'], ['off', 'b'], ['off', 'b']), named(['off', 'b'], ['off', 'b'], ['off', 'a'])], [['a', 'off', 'b'], ['off', 'b', 'a']])
  // The first keeps the one that it would rather have, since the second can make room as well.
  assert.deepEqual(named(['off', 'a'], ['late', 'b'], ['off', 'late']), ['off', 'b', 'late'])
  assert.deepEqual(named(['off', 'a'], ['late', 'b'], ['a', 'late'], ['off']), ['a', 'b', 'late', 'off'])
  assert.deepEqual(named(['off'], ['off', 'a'], ['a']), ['off', 'a', undefined])
})

type Read = (file: string) => Promise<string>
/** Releases a page with these parts under a name, and reads what is in the files of that. */
async function releasing(t: TestContext, sheet: string, parts: Readonly<Record<string, string>>): Promise<(name: string) => Promise<Read>> {
  const { hello, told, kept, drawn, draft: draftOf } = await start(t), folder = await mkdtemp(join(tmpdir(), 'design-names-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  await hello()
  const draft = { ...await draftOf(sheet), parts: await Promise.all(Object.entries(parts).map(async ([name, html]) => ({ name, text: await kept.put(html) }))) }
  const { page, frames } = await told({ ask: 'draw', draft, frames: ['390'], brief: '' }), pictures = frames.map(({ frame, picture }) => ({ frame, picture }))
  return async name => {
    const packed = join(folder, `${name}.tar`)
    await writeFile(packed, (await drawn.get((await told({ ask: 'carry', draft, page, pictures, name, version: '1.0.0', story: [] })).tar))!)
    return async file => (await promisify(execFile)('tar', ['-xOf', packed, `${name}/${file}`])).stdout
  }
}
/** The component that the guide names for each app, and the file that it leads to. That one has it. */
async function ledBy(read: Read): Promise<readonly (readonly [component: string, file: string])[]> {
  const led = [...(await read('DESIGN.md')).matchAll(/such as `(\w+)` in `([^`]+)`/g)].map(([, component = '', file = '']) => [component, file] as const)
  for (const [component, file] of led) assert.match(await read(file), new RegExp(`\\b(?:struct|fun|function|class) ${component}\\b`), file)
  return led
}
const componentsIn = async (read: Read): Promise<Screen['components']> => (JSON.parse(await read('screen.json')) as Screen).components

test('a part has a file of its own in every app, also one that is called like the page or looks another way by a word of Korean, and the guide leads there', { ...drawing, timeout: 120_000 }, async t => {
  const release = await releasing(t, '<main><order-desk-screen name="식빵"></order-desk-screen><day-tag tone="급함"></day-tag><day-tag tone="보통"></day-tag><bread-note></bread-note><bread-note tone="급함"></bread-note></main>', {
    'order-desk-screen': '<p>{name}</p>', 'day-tag': '<style>.tag[data-tone="급함"] { padding: 12px; font-weight: 700 }</style><p class="tag" data-tone="{tone}">오늘</p>',
    'bread-note': '<style>.note[data-tone="급함"] { padding: 12px; font-weight: 700 }</style><p class="note" data-tone="{tone}">내일</p>',
  })
  // The page of the second differs from the part in one capital, and many disks take the two for one file.
  for (const [name, own] of [['order-desk', 'order_desk'], ['orderdesk', 'orderdesk']] as const) {
    const read = await release(name), led = await ledBy(read), components = await componentsIn(read), type = own.split('_').map(word => word[0]!.toUpperCase() + word.slice(1)).join('')
    const widgetsIn = async (part: string) => [...(await read(`lib/src/${own}_${part}.dart`)).matchAll(/^class (\w+) extends State(?:less|ful)Widget/gm)].map(([, widget]) => widget)
    for (const [part, called, file] of [['day-tag', ['DayTag', 'DayTag보통'], 'day_tag'], ['bread-note', ['BreadNote', 'BreadNote급함'], 'bread_note']] as const) {
      assert.deepEqual(components.filter(one => one.part === part).map(one => one.name), called)
      // Dart has no letters of Korean for a name.
      assert.deepEqual(await widgetsIn(file), [`${type}${called[0]}`, `${type}${called[0]}2`])
      for (const one of called) assert.match(await read(`swift/${called[0]}.swift`), new RegExp(`struct ${one}: View`))
    }
    assert.ok(led.length > 0)
    // The page gives it these words.
    for (const [, file] of led) assert.doesNotMatch(await read(file), /식빵/, file)
  }
})

test('a part has the name of its design before its own in Flutter, which has many widgets itself, and is called what it is in every other app', { ...drawing, timeout: 120_000 }, async t => {
  const release = await releasing(t, '<main><progress-indicator percent="40"></progress-indicator></main>', {
    'progress-indicator': '<style>.bar { appearance: none; display: block; width: 100%; height: 8px; border: 0 } .bar::-webkit-progress-bar { background: #eeeeee } .bar::-webkit-progress-value { background: #b06c34 }</style><progress class="bar" max="100" value="{percent}" aria-label="굽는 중"></progress>',
  })
  const read = await release('slow-bread'), inDart = 'lib/src/slow_bread_progress_indicator.dart', code = await read(inDart)
  assert.deepEqual(await ledBy(read), [['ProgressIndicator', 'swift/ProgressIndicator.swift'], ['ProgressIndicator', 'compose/ProgressIndicator.kt'], ['ProgressIndicator', 'react-native/ProgressIndicator.tsx'], ['SlowBreadProgressIndicator', inDart]])
  assert.match(await read('lib/src/slow_bread_screen.dart'), /\bSlowBreadProgressIndicator\(/)
  assert.deepEqual((await componentsIn(read)).flatMap(({ takes }) => takes.map(one => one.name)), ['percent'])
  // Dart takes a name that a widget has for that, also where the code asks for a function by it.
  const own = [...code.matchAll(/^ {2}final \w+ (\w+);$/gm)].map(([, name = '']) => name)
  assert.ok(own.length > 0)
  for (const name of own) assert.doesNotMatch(code, new RegExp(`\\b${name}\\(`))
})
