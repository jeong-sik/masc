// node run/drawn.ts OUT WHICH: reads each page as an import does, fetches the fonts that it names, and draws what came of it as
// Design Studio does. WHICH is the name of the folder for the pages that this gives, with their fonts inside. The same file is run
// by the engine as it was and by the one that is on trial. It ends with 1 when a page cannot be drawn or a font does not come.
import { existsSync } from 'node:fs'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { startBrowser } from '../src/eyes/browser.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { lift } from '../src/lift/lift.ts'
import { frameOf } from '../src/serve/draft.ts'
import { openHand } from '../src/studio.ts'
import { wantedBy } from '../src/wanted.ts'
import { decided } from '../test/decided.ts'

const [, , out = '', which = ''] = process.argv, folder = join(out, which), live = join(out, 'dashboard-fonts')
const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), browser = await startBrowser((await findBrowser(undefined))!), hand = openHand(browser, fonts)
await mkdir(folder, { recursive: true })
const htmlIn = async (from: string) => (existsSync(from) ? (await readdir(from)).filter(name => name.endsWith('.html')).sort().map(name => join(from, name)) : [])
// A page of the dashboard was taken at one width, and says of that one alone how it looks.
const pages = [...(await htmlIn('run/pages')).map(file => ({ file, frames: ['390', '1440'] })), ...(await htmlIn(live)).map(file => ({ file, frames: [file.endsWith('-390.html') ? '390' : '1440'] }))]
try {
  for (const { file, frames } of pages) {
    const name = basename(file, '.html'), began = performance.now()
    try {
      const { foundation = '', sheet = '' } = await lift('page', await readFile(file), 'trial', 'ko', browser), is = decided(foundation)
      const unfetched = await fetcher.bring(wantedBy([sheet], is.values)), made = await hand.make({ html: sheet, lang: 'ko', foundation: is, parts: [], assets: new Map(), frames: frames.map(frameOf) })
      await writeFile(join(folder, `${name}.page.html`), made.page)
      await writeFile(join(folder, `${name}.foundation.txt`), foundation)
      const missing = [...new Set([...unfetched, ...made.unfetched].map(({ family, why }) => `${family}: ${why}`))]
      if (missing.length) process.exitCode = 1
      console.log(`${missing.length ? 'FAILED ' : ''}${name}: ${Math.round(performance.now() - began)} ms, with the fonts of ${made.carried.join(', ') || 'nobody'}${missing.length ? `; ${missing.join('; ')}` : ''}`)
      for (const line of foundation.split('\n').filter(one => /= *(own\()?"/.test(one) && !one.startsWith('foundation'))) console.log(`  ${line.trim()}`)
    } catch (problem) { process.exitCode = 1; console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : String(problem)}`) }
  }
} finally { await browser.close() }
