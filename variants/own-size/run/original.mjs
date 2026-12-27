// node run/original.mjs OUT CHROME PACKAGES: opens the pages in an installed Chrome, which loads their fonts from Google Fonts
// as it does for everybody, and keeps how they look and where their words stand. It ends with 1 when a font does not come.
import { mkdir, readdir, writeFile } from 'node:fs/promises'
import { basename, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { open, picture, rested } from './take.mjs'
import { WIDTHS } from './widths.mjs'
import { words } from './words.mjs'

const [, , out, program, packages] = process.argv, { chromium } = await import(pathToFileURL(join(packages, 'playwright-core', 'index.mjs')).href)
const folder = join(out, 'original'), browser = await open(chromium, program)
await mkdir(folder, { recursive: true })
let failed = 0
try {
  for (const file of (await readdir('run/pages')).filter(name => name.endsWith('.html')).sort()) for (const [width, height] of WIDTHS) {
    const name = `${basename(file, '.html')}-${width}`, context = await browser.newContext({ viewport: { width, height }, reducedMotion: 'reduce', timezoneId: 'Asia/Seoul' }), page = await context.newPage()
    try {
      await page.goto(pathToFileURL(resolve('run/pages', file)).href)
      await rested(page)
      // The font of a word is asked for when the word is first laid out, which the picture of the whole page makes sure of.
      await picture(page)
      await rested(page)
      const fonts = await page.evaluate(() => [...document.fonts].map(({ family, weight, style, status }) => ({ name: `${family.replace(/"/g, '')} ${weight}${style === 'normal' ? '' : ` ${style}`}`, status })))
      const loaded = [...new Set(fonts.filter(font => font.status === 'loaded').map(font => font.name))], broken = fonts.filter(font => font.status === 'error')
      await writeFile(join(folder, `${name}.png`), await picture(page))
      const shown = await words(page)
      await writeFile(join(folder, `${name}.words.json`), JSON.stringify(shown))
      const isWrong = !loaded.length || broken.length
      if (isWrong) failed++
      console.log(`${isWrong ? 'FAILED ' : ''}${name}: ${shown.length} texts in ${loaded.join(', ') || 'no font of its own'}${broken.length ? `; ${broken.length} did not come` : ''}`)
    } catch (problem) { failed++; console.log(`FAILED ${name}: ${problem instanceof Error ? problem.stack : problem}`) }
    finally { await context.close() }
  }
} finally { await browser.close() }
process.exitCode = failed ? 1 : 0
