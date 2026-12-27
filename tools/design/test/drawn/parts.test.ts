// The parts of a draft beside each other: in every state that a hand can bring
// them into, in no other, and with nothing found that is the fault of the sheet.
// And the page of them that goes out, where a hand does it.
import assert from 'node:assert/strict'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { PARTS, partsFile } from '../../src/carry/parts.ts'
import { type Browser, startBrowser } from '../../src/eyes/browser.ts'
import { MARK } from '../../src/expand.ts'
import { nameOf, readFrame } from '../../src/frames.ts'
import { house } from '../../src/house.ts'
import type { Tried } from '../../src/parts/set-out.ts'
import { markOf } from '../../src/parts/sheet.ts'
import { pageFor } from '../../src/specimen.ts'
import { type Hand, type Job, type Made, openHand } from '../../src/studio.ts'
import { lackingIn, pageless } from '../../src/tell.ts'
import { verdictOf } from '../../src/verdict.ts'
import { decided } from '../decided.ts'
import { browser as program, noFonts } from '../program.ts'
import { visit } from '../visit.ts'

const PATIENT = { skip: !program, timeout: 300_000 }, SHEET = readFrame('parts')!
const foundation = decided(`foundation tea-house "ordered while somebody waits behind you"
colour
  paper = #ffffff
  ink = #1c1917
keep contrast(ink, paper) >= 7
keep sizes <= 1`)
const parts = [
  { name: 'act-button', html: `<style>.act { padding: 12px 20px; color: #fff; background: #1d4ed8; border-radius: 8px } .act:hover { background: #1e3a8a } .act:active { background: #172554; animation: push .1s }
    @keyframes push { from { translate: 0 2px } } .act:focus-visible { outline: 3px solid #1c1917; outline-offset: 2px } .act:disabled { color: #a3a3a3; background: #e5e5e5 }</style>
    <button class="act" type="button" popovertarget="{opens}"><slot></slot></button>` },
  { name: 'check-box', html: `<style>.check { display: inline-flex; align-items: center; gap: 8px } .check input { appearance: none; width: 24px; height: 24px; background: #fff; border: 2px solid #1c1917 }
    .check input:checked { background: #1d4ed8 } .check:has(:disabled) { color: #a3a3a3 }</style><label class="check"><input type="checkbox">{label}</label>` },
  { name: 'day-note', html: '<p><slot></slot></p>' },
  { name: 'more-menu', html: `<style>.more { padding: 8px 12px; border: 1px solid } .more:disabled { color: #a3a3a3 } .more + [popover] { width: 320px; padding: 16px; background: #fff; border: 1px solid #1c1917 }</style>
    <button class="more" type="button" popovertarget="{id}">More</button><div popover id="{id}"><slot></slot></div>` },
  { name: 'pick-one', html: `<style>.pick { display: grid } .pick select, .pick select::picker(select) { appearance: base-select; background: #fff; border: 1px solid #1c1917 } .pick select { padding: 10px }
    .pick select:hover { background: #f5f5f4 } .pick select:disabled { background: #e5e5e5 }</style><label class="pick">{label}<select><slot></slot></select></label>` },
]
const PAGE = `<main><h1>Tea</h1><act-button>Order</act-button><act-button opens="more">All teas</act-button><check-box label="With milk"></check-box><check-box label="With sugar"></check-box><day-note>Open until ten.</day-note>
  <more-menu id="more"><p>All teas are from this spring.</p></more-menu><pick-one label="Tea"><option>Green</option><option>Black</option></pick-one></main>`
const job = (html: string, ...frames: readonly string[]): Job => ({ html, lang: 'en', foundation, parts, assets: new Map(), frames: frames.map(name => readFrame(name)!) })

const drawing = async (work: (hand: Hand, eyes: Browser) => Promise<void>) => {
  const browser = await startBrowser(program!)
  try { await work(openHand(browser, noFonts), browser) } finally { await browser.close() }
}
const sheetIn = ({ shown }: Made) => { const { seen, parts } = shown.find(s => s.parts)!; return { seen, ...parts! } }

test('each part stands in every state that a hand can bring it into, and what is right is not found fault with', PATIENT, () => drawing(async hand => {
  const made = await hand.make(job(PAGE, 'parts', '390')), { seen: sheet, kit: { rows }, came: { tried } } = sheetIn(made), { nodes } = sheet
  assert.deepEqual(made.shown.map(({ seen }) => nameOf(seen.frame)), ['parts', '390'])
  const states = Map.groupBy(tried, one => markOf(rows[one.row]!))
  assert.deepEqual([...states].map(([mark, all]) => [mark, ...all.map(one => one.state)]), [
    // The second kind opens something that is in another part.
    ['act-button', 'hover', 'focus', 'pressed', 'disabled'], ['act-button:2', 'hover', 'focus', 'pressed', 'disabled'], ['check-box', 'focus', 'checked', 'disabled', 'wrong'],
    ['more-menu', 'hover', 'focus', 'pressed', 'disabled', 'open'], ['pick-one', 'hover', 'focus', 'disabled', 'wrong', 'open'],
  ])
  const fillOf = (cell: string, tag: string) => nodes.find(n => n.tag === tag && n.mark.split('/')[0] === cell)?.fill
  assert.deepEqual(['', ':hover', ':pressed', ':disabled'].map(state => fillOf(`act-button${state}`, 'button')), ['#1d4ed8', '#1e3a8a', '#172554', '#e5e5e5'])
  assert.deepEqual(['', ':checked'].map(state => fillOf(`check-box${state}`, 'input')), ['#ffffff', '#1d4ed8'])
  const those = (is: (one: Tried) => boolean) => tried.filter(is).map(one => `${markOf(rows[one.row]!)} ${one.state}`)
  assert.deepEqual(those(one => one.noticed === 'moves'), ['act-button pressed', 'act-button:2 pressed'])
  // No style says anything of these.
  assert.deepEqual(those(({ noticed }) => typeof noticed === 'object' && !noticed.points), ['check-box wrong', 'more-menu hover', 'more-menu pressed', 'pick-one wrong'])
  const faults = house([sheet]).flatMap(bound => { const verdict = verdictOf(bound, bound.readings); return verdict.kind === 'broken' ? verdict.by.map(r => r.say) : [] })
  assert.deepEqual([...lackingIn(made), ...faults], [])

  // What opens lies below what opened it. Of the list of a select only a picture tells.
  const regionOf = async (mark: string) => (await hand.look(job(PAGE), SHEET, `[${MARK}="${mark}"]`, 1))!.region, LINE = 24
  const shut = await regionOf('pick-one'), open = await regionOf('pick-one:open')
  assert.ok(open.y === shut.y && open.height >= shut.height + 2 * LINE)
  const ring = await regionOf('act-button:focus'), button = nodes.find(n => n.mark === 'act-button:focus')!
  assert.ok(ring.width >= button.w + 10 && ring.height >= button.h + 10)
}))

test('a draft without a page shows its parts, with nothing given to them', PATIENT, () => drawing(async hand => {
  const made = await hand.make({ ...job('', 'parts'), ...pageFor({ html: '' }, foundation, 'en') }), { kit: { rows } } = sheetIn(made)
  assert.deepEqual(rows.map(row => [row.part, row.at]), parts.map(({ name }) => [name, undefined]))
  assert.deepEqual([...pageless(made), ...lackingIn(made)], [])
}))

test('a page that gives its parts a look of its own hears that they go out without it, and what is promised of a page is not held against its parts', PATIENT, () => drawing(async hand => {
  const { borrowed, bounds } = await hand.make(job(`<style>.act { margin: 8px; width: 200px } p { color: #57534e }</style>${PAGE}`, 'parts'))
  assert.deepEqual(borrowed, { 'day-note': ['color'] })
  assert.deepEqual(bounds.filter(b => b.sort !== 'house' && b.readings.length).map(b => b.text), ['contrast(ink, paper) >= 7'])
}))

test('the parts go out as a page that somebody can press and type into, and each press reaches one of them', PATIENT, t => drawing(async (hand, eyes) => {
  const set = [
    ...parts, { name: 'tea-note', html: '<style>#note { padding: 16px }</style><div popover id="{id=note}">Steep it for three minutes.</div>' },
    { name: 'text-field', html: `<style>.field { display: grid } .why { display: none } .field:has(:user-invalid) .why { display: block }</style>
      <label class="field">{label}<input type="{type=text}"><span class="why">Not an address</span></label>` },
  ]
  const sheet = `${PAGE}<text-field type="email" label="Mail"></text-field>`, made = await hand.make({ ...job(sheet, 'parts'), parts: set }), { came: { spots } } = sheetIn(made)
  const folder = await mkdtemp(join(tmpdir(), 'design-parts-')), file = join(folder, PARTS)
  t.after(() => rm(folder, { recursive: true, force: true }))
  await writeFile(file, partsFile('tea-house 1.0.0', { sheet, lang: 'en', parts: set, assets: new Map(), page: made.page, whole: [], spots }))
  const page = await visit(eyes, file, '1440')
  const press = async (selector: string) => {
    const at = await page.run((selector: string) => {
      const e = document.querySelector(selector)!
      e.scrollIntoView({ block: 'center' })
      const { x, y, width, height } = e.getBoundingClientRect()
      return { x: x + width / 2, y: y + height / 2 }
    }, selector)
    for (const type of ['mousePressed', 'mouseReleased']) await page.call('Input.dispatchMouseEvent', { type, ...at, button: 'left', clickCount: 1 })
  }
  const count = (selector: string) => page.run((selector: string) => document.querySelectorAll(selector).length, selector)
  const opened = () => page.run(() => document.querySelector(':popover-open')?.textContent ?? '')
  const reasons = () => page.run(() => [...document.querySelectorAll('.why')].map(e => e.checkVisibility()))

  // What no hand brings about is there from the start, once for each part that can be so.
  assert.deepEqual([await count('.act'), await count('.act:disabled'), await reasons()], [4, 2, [false, false, true]])
  await press('.check input')
  assert.deepEqual([await count('.check input'), await count('input:checked')], [3, 1])
  // A button of one part opens what is in another.
  await press('.act[popovertarget]')
  assert.match(await opened(), /this spring/)
  // Nothing on the page opens this one, so it has a button here.
  await press('[data-opens]')
  assert.match(await opened(), /three minutes/)
  await press('[type="email"]')
  await page.call('Input.insertText', { text: 'rye' })
  await press('[role="heading"]')
  assert.deepEqual(await reasons(), [true, false, true])
}))
