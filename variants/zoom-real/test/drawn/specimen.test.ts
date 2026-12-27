// The engine finds nothing in a specimen that it would tell the author of a
// page. The foundations are those of drafts, two as other programs write them
// out, with long names, many colours and hardly a reason, and some that decide
// one thing alone.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { test } from 'node:test'
import { startBrowser } from '../../src/eyes/browser.ts'
import type { Frame } from '../../src/eyes/look.ts'
import { readFrame } from '../../src/frames.ts'
import { pageFor } from '../../src/specimen.ts'
import { type Job, openHand } from '../../src/studio.ts'
import { lackingIn } from '../../src/tell.ts'
import { verdictOf } from '../../src/verdict.ts'
import { decided } from '../decided.ts'
import { kiln } from '../kiln.ts'
import { browser as program } from '../program.ts'

const FOLDER = new URL('../foundations/', import.meta.url)
/** Closer than the letters of any font are tall. */
const crowded = decided(`foundation crowded "Words that go on in a second line of a telephone, each line closer to the next one than its letters are tall"
type
  title.lead = 0.5
  text.lead  = 0.4
scale
  title.size = 40px..72px
  text.size  = 18px`)
const asSpecimen = (one: ReturnType<typeof decided>, frames: readonly Frame[], lang = 'en'): Job => ({ ...pageFor({ html: '' }, one, lang), lang, foundation: one, parts: [], assets: new Map(), frames })
/** On a telephone, on the narrowest screen with two columns, and on a desk by day and by night. */
const FRAMES = ['390', '900', '1440', '1440 dark'].map(name => readFrame(name)!)

test('a specimen breaks no rule of the house and no promise of its foundation, and a lead that is too small for its letters is told as that', { skip: !program, timeout: 600_000 }, async () => {
  const browser = await startBrowser(program!)
  try {
    const hand = openHand(browser, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) }), found: string[] = [], told: string[] = []
    const foundations = readdirSync(FOLDER).map(file => decided(readFileSync(new URL(file, FOLDER), 'utf8')))
    const cases = [...foundations, kiln, crowded].map(one => ({ one, lang: 'en' }))
    // Long Korean reasons wrap under both English and Korean facet headings.
    const clock = foundations.find(one => one.read.name === 'week-clock')
    assert.ok(clock)
    cases.push({ one: clock, lang: 'ko' })
    for (const { one, lang } of cases) {
      const isDark = one.values.values().some(v => v.dark), frames = FRAMES.filter(f => isDark || !f.dark)
      const made = await hand.make(asSpecimen(one, frames, lang))
      const broken = made.bounds.flatMap(b => { const verdict = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.map(r => r.say) : [] })
      found.push(...[...lackingIn(made), ...broken].map(say => `${one.read.name} (${lang}): ${say}`))
      if (one === crowded) told.push(...made.crowded)
    }
    assert.deepEqual(found, [])
    for (const lead of ['title.lead 0.5', 'text.lead 0.4']) assert.ok(told.some(say => say.startsWith(lead)), lead)
  } finally { await browser.close() }
})

test('the lines of a specimen stand the same in a frame, whichever others are drawn with it and before it', { skip: !program, timeout: 600_000 }, async () => {
  const browser = await startBrowser(program!)
  try {
    const hand = openHand(browser, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) })
    const linesOf = async (...names: string[]) => {
      const { shown } = await hand.make(asSpecimen(crowded, names.map(name => readFrame(name)!)))
      return shown.find(({ seen }) => seen.frame.width === 1440)!.seen.facts.lines.map(({ at, y, h }) => `${at} ${y} ${h}`)
    }
    const alone = await linesOf('1440')
    assert.ok(alone.length > 0)
    assert.deepEqual(await linesOf('390', '1440'), alone)
    assert.deepEqual(await linesOf('1440', '390'), alone)
  } finally { await browser.close() }
})
