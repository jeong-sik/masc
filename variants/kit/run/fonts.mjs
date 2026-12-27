// node run/fonts.mjs OUT: a page and the sheet of its parts ask for some of the same fonts. Whichever is drawn first, both have to come out as
// they do alone.
import { createHash } from 'node:crypto'
import { mkdir, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { openFetcher } from '../src/fetch.ts'
import { openFonts } from '../src/fonts.ts'
import { nameOf } from '../src/frames.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'
import { browser, decide, jobOf, part, say, setIn } from './common.mjs'

const out = process.argv[2]
await mkdir(out, { recursive: true })
const eyes = await browser(), store = openFonts(join(out, '..', '..', 'design-fonts')), fetcher = openFetcher(store), hand = openHand(eyes, store)
const hash = data => createHash('sha256').update(data).digest('base64url').slice(0, 10)
await part('fonts by order', async () => {
  const set = await setIn('look-a'), foundation = decide(`foundation letters "asked for at the counter"
  colour
    paper = #f7f5ef
    ink = #20302b
    paper.alt = mix(paper, ink, 8%)
    ink.soft = mix(ink, paper, 28%)
    rule = mix(ink, paper, 45%)
    accent = #0b6b57
    accent.deep = #07503f
    accent.ink = #ffffff
    wrong = #b3261e
  type
    text.face = "Gowun Dodum", sans-serif
    sign.face = "Jua", sans-serif
    text.lead = 1.5
  scale
    text.size = 16px
    note.size = 13px
  space
    gap.tight = 6px
    gap = 12px
  shape
    radius.control = 8px`, 'letters')
  // The buttons and the title ask for the same font, and the notes of the fields for one that the title does not.
  const parts = set.parts.map(p => (p.name === 'act-button' ? { ...p, html: p.html.replace('font-weight: 700', 'font-family: var(--sign-face)') } : p))
  const draft = { page: `<style>h1 { font: 400 32px/1.2 var(--sign-face) }</style><h1>자리 잡기</h1>${set.page}`, parts, foundation }
  await fetcher.bring(wantedBy([draft.page, ...parts.map(p => p.html)], foundation.values))
  for (const frames of [['390'], ['parts'], ['parts', '390'], ['390', 'parts'], ['parts', '390', 'parts dark', '1440']]) {
    const made = await hand.make(jobOf(draft, ...frames))
    say(`  ${frames.join(', ')}: ${made.shown.map(({ seen, picture }) => `${nameOf(seen.frame)} ${hash(picture)}`).join(', ')}; the page ${hash(made.page)}, ${made.page.length} letters`)
    say(`    ${made.fonts.map(f => `${f.asked} by ${f.drew}${f.carried ? ', carried' : ''}`).join('; ')}${made.unfetched.length ? `; NOT FETCHED ${made.unfetched.map(u => `${u.family}: ${u.why}`).join(', ')}` : ''}`)
    if (frames[0] === 'parts') await writeFile(join(out, `${frames.length}.parts.webp`), made.shown[0].picture)
  }
})
await eyes.close()
