// The engine finds nothing in the sheets that it makes itself which it would
// tell the author of a page.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Decided } from '../../src/carry/decided.ts'
import { startBrowser } from '../../src/eyes/browser.ts'
import { nameOf, readFrame } from '../../src/frames.ts'
import { beside, DESIGNS, isJudged, specimen } from '../../src/specimen.ts'
import { type Job, openHand } from '../../src/studio.ts'
import { lackingIn } from '../../src/tell.ts'
import { verdictOf } from '../../src/verdict.ts'
import { door, kiln, lines, loft, palette, quay } from '../kiln.ts'
import { browser as program } from '../program.ts'

const asked = { lang: 'en', words: [] }, FRAMES = ['390', '1440', '1440 dark'].map(f => readFrame(f)!)

test('a specimen breaks neither the rules of the house nor what its foundation promises', { skip: !program, timeout: 600_000 }, async () => {
  const browser = await startBrowser(program!)
  try {
    const hand = openHand(browser, { wear: async () => ({ cuts: [], unfetched: [], lacking: [] }) }), found: string[] = []
    // Drawn as somebody's page, they are measured where their widths turn too, and all that they leave out is told.
    const draw = async (what: string, html: string, one: Decided | undefined) => {
      const foundation: Job['foundation'] = one && { ...one, read: { ...one.read, promises: one.read.promises.filter(isJudged) } }, made = await hand.make({ html, lang: asked.lang, foundation, parts: [], assets: new Map(), frames: FRAMES })
      const broken = made.bounds.flatMap(b => { const verdict = verdictOf(b, b.readings.filter(r => r.meant === undefined)); return verdict.kind === 'broken' ? verdict.by.map(r => r.say) : [] })
      found.push(...[...lackingIn(made), ...broken].map(say => `${what}: ${say}`))
      assert.deepEqual(made.shown.map(s => nameOf(s.seen.frame)), FRAMES.map(nameOf))
    }
    for (const one of [kiln, quay, loft, palette, lines, door]) for (const design of DESIGNS) await draw(`${one.read.name}, ${design}`, specimen(one, asked, design), one)
    await draw('three beside each other', beside([kiln, quay, loft], asked), undefined)
    assert.deepEqual(found, [])
  } finally { await browser.close() }
})
