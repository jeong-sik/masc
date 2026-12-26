// The widths themselves, in em: the outline rounds them to a hundredth of the screen.
import { readFile } from 'node:fs/promises'
import { findBrowser } from '../src/find-browser.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFonts } from '../src/fonts.ts'
import { openHand } from '../src/studio.ts'
import { readFrame } from '../src/frames.ts'

const html = await readFile(process.argv[2]!, 'utf8')
const browser = await startBrowser((await findBrowser(undefined))!)
try {
  const hand = openHand(browser, openFonts('/tmp/fonts'))
  const job = { html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [readFrame('1000')!] }
  const rows = html.match(/<span title="[^"]*">[^<]*/g) ?? []
  for (const [i, row] of rows.entries()) {
    const [, name, words] = /title="([^"]*)">(.*)/.exec(row)!
    const seen = await hand.look(job, job.frames[0]!, `p:nth-of-type(${i + 1}) > span`, 1)
    if (seen) console.log([name, words, (seen.width / 50 / [...words!].length).toFixed(3)].join('\t'))
  }
} finally { await browser.close() }
