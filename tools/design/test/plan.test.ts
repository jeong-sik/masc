// Which pictures a sheet of several pages has, and which page one look is about.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { nameOf, readFrame } from '../src/frames.ts'
import { Unclear } from '../src/pages.ts'
import { onePage, planned } from '../src/plan.ts'

const frame = (name: string) => readFrame(name)!
const plan = (pages: readonly string[], ...frames: readonly string[]) => {
  const { sittings, between, idle } = planned(pages, frames.map(frame))
  return { drawn: sittings.flatMap(s => s.frames.map(nameOf)), undrawn: sittings.flatMap(s => s.undrawn.map(nameOf)), between, idle }
}
const talk = (slides: number) => Array.from({ length: slides }, (_, i) => `p${i + 1}`)

test('a page is drawn at every size, but at those alone that name it', () => {
  assert.deepEqual(plan([], '390', '1440').drawn, ['390', '1440'])
  assert.deepEqual(plan(['home', 'menu'], '390', '1440').drawn, ['home 390', 'home 1440', 'menu 390', 'menu 1440'])
  assert.deepEqual(plan(['home', 'share'], '390', 'share og').drawn, ['home 390', 'share 1200x630'])
})

test('what is too much for one time is known, and no page goes without a picture for the second one of another', () => {
  const { drawn, undrawn, between } = plan(talk(30), '390', '1440')
  assert.deepEqual([drawn.length, undrawn.length, between], [40, 20, 0])
  assert.deepEqual(talk(30).filter(page => !drawn.includes(`${page} 390`)), [])
  assert.deepEqual([undrawn[0], undrawn.at(-1)], ['p11 1440', 'p30 1440'])
  // Where there is room left, each page is measured at other widths as well.
  assert.deepEqual([plan(talk(4), '390', '1440').between, plan(talk(12), '390', '1440').between], [4, 1])
})

test('a size of a page that is not there is told, and refused where nothing else is asked for', () => {
  assert.match(plan(['home', 'menu'], '390', 'cover 1200x630').idle.join(), /^nothing is drawn at cover 1200x630.*home and menu$/)
  assert.match(plan(['home'], 'home 390', '768').idle.join(), /768/)
  assert.throws(() => plan(['home', 'menu'], 'cover 390'), Unclear)
  assert.throws(() => plan([], 'cover 390'), Unclear)
})

test('one look is about one page: that of its frame, or of the place that it asks for', () => {
  const pages = ['home', 'menu'], on = (name: string, ...marks: readonly string[]) => { const one = onePage(pages, frame(name), marks); return typeof one === 'string' ? undefined : nameOf(one) }
  assert.deepEqual([on('menu 390'), on('390 dark', 'menu:e4/e2'), on('menu 390', 'e3')], ['menu 390', 'menu 390 dark', 'menu 390'])
  // What stands outside of the pages is on the first one too.
  assert.equal(on('390', 'e3'), 'home 390')
  assert.deepEqual([on('390'), on('cover 390'), on('home 390', 'menu:e4'), on('390', 'home:e1', 'menu:e1')], Array(4).fill(undefined))
  assert.deepEqual(onePage([], frame('390'), ['e3']), frame('390'))
})
