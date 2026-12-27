// From masc's dashboard/, built: pnpm exec tsx e2e/take-screen.mjs OUT SCRIPT CHROME TAKE
// Opens some of its screens with the data of its own tests, and takes them with the script of the skill.
// Nothing reaches a server of masc: the page asks a small one that stands on this machine alone.
import { readFile } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { chromium } from 'playwright'
import { preview } from 'vite'
import { ROUTE } from '../src/routes/paths.ts'
import { themeFixtures } from './theme-fixtures.mjs'

const [, , out, scriptAt, program, takeAt] = process.argv
const { open, rested, take } = await import(pathToFileURL(takeAt).href)
const script = await readFile(scriptAt, 'utf8'), fixtures = await themeFixtures()
process.env.MASC_DASHBOARD_PROXY_TARGET = fixtures.origin
const vite = await preview({ preview: { host: '127.0.0.1', port: 0 }, logLevel: 'error' })
const origin = `http://127.0.0.1:${vite.httpServer.address().port}`

const SCREENS = [
  ['lanes', ROUTE.lanes, '[data-testid=lanes-spotlight-card-dawn]'], ['schedules', ROUTE.workSchedules, '.wk-schedule-row'],
  ['board', ROUTE.knowledgeBoard, '.kn-board-filter-bar input[type=search]'], ['models', ROUTE.models, '[data-testid=models-order][data-order=main]'],
]
/** Whether the browser still has the text of the style sheets, in which the script looks for names. */
const kept = page => page.evaluate(() => Promise.all([...document.styleSheets].filter(sheet => sheet.href).map(async sheet => {
  const ask = cache => fetch(sheet.href, { mode: 'same-origin', cache }).then(async got => `${(await got.text()).length} letters, ${['cache-control', 'vary', 'content-encoding'].map(name => `${name} ${got.headers.get(name)}`).join(', ')}`, problem => String(problem))
  return `${sheet.href.split('/').at(-1)}, crossorigin ${sheet.ownerNode?.crossOrigin}: kept: ${await ask('only-if-cached')}; asked for: ${await ask('default')}; kept then: ${await ask('only-if-cached')}`
})))
let failed = 0
/** Without its fonts the letters are the same in the file, so that every other point can be held. With them it looks as people know it. */
for (const [folder, flags, screens, widths] of [['dashboard', ['--disable-remote-fonts'], SCREENS, [1440, 390]], ['dashboard-fonts', [], SCREENS.slice(0, 1), [1440]]]) {
  const browser = await open(chromium, program, ...flags)
  for (const width of widths) {
    const context = await browser.newContext({ viewport: { width, height: width < 700 ? 844 : 900 }, reducedMotion: 'reduce', timezoneId: 'Asia/Seoul' })
    for (const [name, path, wanted] of screens) {
      const page = await context.newPage()
      try {
        await page.goto(`${origin}/dashboard/#${path}`)
        await page.locator(`.ap-main:not([aria-busy]) ${wanted}`).first().waitFor()
        await page.waitForTimeout(1500)
        await rested(page)
        const { answer, took, isAsItWas, asked } = await take(page, script, join(out, folder), `${name}-${width}`)
        console.log(`${folder}/${name}-${width}: ${took} ms, ${answer.bytes} bytes${isAsItWas ? '' : '; the live page looks another way after it was taken'}. ${answer.about}`)
        const strange = asked.filter(address => !address.startsWith('blob:') && !new URL(address).pathname.startsWith('/dashboard/assets/'))
        if (name === 'lanes' && width === 1440) console.log((await kept(page)).slice(0, 3).map(line => `  ${line}`).join('\n'))
        if (strange.length) console.log(`  asked for in the meantime: ${[...new Set(strange)].join(', ').slice(0, 400)}`)
      } catch (problem) { failed++; console.log(`FAILED ${folder}/${name}-${width}: ${problem instanceof Error ? problem.stack : problem}`) }
      finally { await page.close() }
    }
    await context.close()
  }
  await browser.close()
}
fixtures.close()
await vite.close()
process.exit(failed ? 1 : 0)
