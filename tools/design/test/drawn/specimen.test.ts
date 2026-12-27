// The engine finds nothing in a specimen that it would tell the author of a
// page. The foundations are those of drafts, two as other programs write them
// out, with long names, many colours and hardly a reason, and some that decide
// one thing alone.
import assert from 'node:assert/strict'
import { readdirSync, readFileSync } from 'node:fs'
import { test } from 'node:test'
import { startBrowser } from '../../src/eyes/browser.ts'
import { readFrame } from '../../src/frames.ts'
import { pageFor } from '../../src/specimen.ts'
import { elements } from '../../src/nodes.ts'
import { openHand } from '../../src/studio.ts'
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
    // Probe only. Compare the original and candidate rules using the same
    // font files, Chromium and generated markup, before running every case.
    const page = pageFor({ html: '' }, clock, 'en')
    const original = page.html.replace(
      '.facet p { display: flex; flex-wrap: wrap; column-gap: 1.4em; text-wrap: wrap }',
      '.facet p { text-wrap: wrap } .entry { display: inline-block; vertical-align: top; margin-inline-end: 1.4em }')
    assert.notEqual(page.html, original)
    const marks = elements(original)
    for (const mark of ['e112', 'e125', 'e162', 'e180']) {
      const node = marks.find(n => n.mark === mark)
      const parent = node && marks.find(n => n.mark === node.holder)
      if (node) console.log('Week clock marker', mark, node.holder, parent && original.slice(parent.from, parent.from + 42), original.slice(node.from, node.from + 102))
    }
    const prior = await hand.make({ ...page, html: original, lang: 'en', foundation: clock, parts: [], assets: new Map(), frames: [readFrame('1440')!] })
    console.log('Week clock original', prior.bounds.flatMap(b => { const v = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return v.kind === 'broken' ? v.by.map(r => r.say) : [] }))
    for (const { one, lang } of cases) {
      const isDark = one.values.values().some(v => v.dark), frames = FRAMES.filter(f => isDark || !f.dark)
      const made = await hand.make({ ...pageFor({ html: '' }, one, lang), lang, foundation: one, parts: [], assets: new Map(), frames })
      const broken = made.bounds.flatMap(b => { const verdict = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.map(r => r.say) : [] })
      found.push(...[...lackingIn(made), ...broken].map(say => `${one.read.name} (${lang}): ${say}`))
      if (one === clock) console.log('Week clock candidate', lang, made.bounds.length, broken)
      if (one === crowded) told.push(...made.crowded)
    }
    assert.deepEqual(found, [])
    for (const lead of ['title.lead 0.5', 'text.lead 0.4']) assert.ok(told.some(say => say.startsWith(lead)), lead)
  } finally { await browser.close() }
})
