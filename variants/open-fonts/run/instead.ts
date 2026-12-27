// node run/instead.ts OUT: what changes for a page that named Pretendard before another font. Until now that other one drew it.
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'
import { decided } from '../test/decided.ts'

const out = join(process.argv[2]!, 'instead'), browser = await startBrowser((await findBrowser(undefined))!), fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)
await mkdir(out, { recursive: true })
const html = await readFile('run/pages/tides.html', 'utf8'), text = await readFile('run/pages/tides.txt', 'utf8')
for (const [when, foundation] of [['until-now', text.replace('"Pretendard Variable", "Pretendard", ', '')], ['now', text]] as const) {
  const { read, values } = decided(foundation)
  for (const { family, why } of await fetcher.bring(wantedBy([html], values))) { process.exitCode = 1; console.log(`FAILED ${family}: ${why}`) }
  const { shown } = await hand.make({ html, lang: 'ko', foundation: { read, values }, parts: [], assets: new Map(), frames: ['390', '1440'].map(frameOf) })
  for (const { seen, picture } of shown) {
    const title = seen.nodes.find(n => n.tag === 'h1')
    console.log(`${when} at ${seen.frame.width}: the page is ${seen.whole.height}px high, the title ${title ? `${Math.round(title.w)}x${Math.round(title.h)}px` : 'nowhere'}`)
    await writeFile(join(out, `${when}.${seen.frame.width}.webp`), picture)
  }
}
await browser.close()
