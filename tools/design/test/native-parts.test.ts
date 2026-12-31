// The parts of a design as components for apps: one view for all the places of a
// part, with what each of them gives it, and word of those that no view can draw.
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { basename, join } from 'node:path'
import { test } from 'node:test'
import { promisify } from 'node:util'
import { componentsOf } from '../src/carry/components/part.ts'
import { inParts } from '../src/carry/native-parts.ts'
import type { Part } from '../src/expand.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { type Node, nodesOf, type Screen } from '../src/native/screen.ts'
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
const saidBy = ({ mark, means: { label, done }, ...node }: Node) => [mark, label, done, ...(node.is === 'words' ? node.runs.map(run => run.text) : node.is === 'field' ? [node.hint, node.value, node.on] : [])]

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
  const odd = {
    'both-terms': '<dt>{name}</dt><dd>{value}</dd>', 'fresh-word': '<em>{name}</em>', 'thick-line': '<hr style="height: {high}px">',
    'next-step': '<style>.step { counter-increment: step } .step::before { content: counter(step) }</style><p class="step">{name}</p>',
  }
  const parts = Object.entries({ ...odd, 'plain-line': '<p>{name}</p>' }).map(([name, html]) => ({ name, html })), html = `<style>body { font: 16px/1.5 Pretendard, sans-serif } * { margin: 0 }</style><dl><both-terms name="빵" value="4,500원"></both-terms></dl><p>오늘은 <fresh-word name="새로 구운"></fresh-word> 빵이 있어요.</p>
    <thick-line high="2"></thick-line><thick-line high="9"></thick-line><next-step name="반죽을 펴요"></next-step><next-step name="화덕에 넣어요"></next-step><plain-line name="식빵"></plain-line><plain-line name="바게트"></plain-line>`
  const { screen, lost } = await readFrom(hand, html, parts), drawn = new Set(nodesOf(screen).flatMap(({ use }) => (use?.is === undefined ? [] : [use.part])))
  assert.deepEqual([...drawn], ['plain-line'])
  assert.deepEqual(new Set(lost.map(({ what }) => what.split(' ')[0])), new Set(Object.keys(odd)))
  await stands(hand, html, parts, fromComponents(screen))
})

test('a part has a file of its own in every app, also one that is called like the page or looks another way by a word of Korean, and the guide leads there', { ...drawing, timeout: 120_000 }, async t => {
  const { hello, told, kept, drawn, draft: draftOf } = await start(t), folder = await mkdtemp(join(tmpdir(), 'design-names-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  await hello()
  const parts = { 'order-desk-screen': '<p>{name}</p>', 'day-tag': '<style>.tag[data-tone="급함"] { padding: 12px; font-weight: 700 }</style><p class="tag" data-tone="{tone}">오늘</p>' }
  const draft = { ...await draftOf('<main><order-desk-screen name="식빵"></order-desk-screen><day-tag tone="급함"></day-tag><day-tag tone="보통"></day-tag></main>'), parts: await Promise.all(Object.entries(parts).map(async ([name, html]) => ({ name, text: await kept.put(html) }))) }
  const { page, frames } = await told({ ask: 'draw', draft, frames: ['390'], brief: '' }), pictures = frames.map(({ frame, picture }) => ({ frame, picture }))
  // The page of the second differs from the part in one capital, and many disks take the two for one file.
  for (const name of ['order-desk', 'orderdesk']) {
    const packed = join(folder, `${name}.tar`), read = async (file: string) => (await promisify(execFile)('tar', ['-xOf', packed, `${name}/${file}`])).stdout
    await writeFile(packed, (await drawn.get((await told({ ask: 'carry', draft, page, pictures, name, version: '1.0.0', story: [] })).tar))!)
    const { components } = JSON.parse(await read('screen.json')) as Screen
    assert.deepEqual(components.filter(({ part }) => part === 'day-tag').map(one => one.name), ['DayTag', 'DayTag2'])
    const led = [...(await read('DESIGN.md')).matchAll(/such as `(\w+)` in `([^`]+)`/g)]
    assert.ok(led.length > 0)
    for (const [, component = '', file = ''] of led) {
      const code = await read(file)
      assert.match(code, new RegExp(`\\b(?:struct|fun|function|class) ${component}\\b`), file)
      // The page gives it these words.
      assert.doesNotMatch(code, /식빵/, file)
    }
  }
})
