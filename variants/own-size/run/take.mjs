// Opens pages in an installed Chrome, and takes them with the script of the skill as the browser
// tools of a Keeper do: the whole script is the expression that is evaluated, and the file is a download.
import { mkdir, mkdtemp, readFile, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { words } from './words.mjs'

// The engine starts its own browser with these. With them the same page comes out the same to the point.
const FLAGS = ['--hide-scrollbars', '--force-color-profile=srgb', '--font-render-hinting=none', '--disable-lcd-text', '--disable-partial-raster', '--disable-gpu-rasterization',
  '--blink-settings=primaryHoverType=2,availableHoverTypes=2,primaryPointerType=4,availablePointerTypes=4']
const UNHINTED = '<fontconfig><match target="font"><edit name="hinting" mode="assign"><bool>false</bool></edit></match></fontconfig>'

export async function open(chromium, program, ...more) {
  const home = await mkdtemp(join(tmpdir(), 'live-')), fonts = join(home, '.config', 'fontconfig')
  await mkdir(fonts, { recursive: true })
  await writeFile(join(fonts, 'fonts.conf'), UNHINTED)
  // Nothing else of this machine: where XDG_CONFIG_HOME is set, the file above is not read, and letters come out otherwise.
  return chromium.launch({ executablePath: program, args: [...FLAGS, ...more], env: { PATH: process.env.PATH ?? '', HOME: home, TMPDIR: home } })
}

/** Comes when the pictures and fonts are there and all that ends has ended. */
export const rested = page => page.evaluate(async () => {
  await Promise.all([...document.images].filter(one => !one.complete && one.loading !== 'lazy').map(one => new Promise(done => { for (const end of ['load', 'error']) one.addEventListener(end, done, { once: true }) })))
  await document.fonts.ready
  await Promise.all(document.getAnimations().filter(one => one.playState === 'running' && one.timeline === document.timeline && one.effect?.getComputedTiming().endTime !== Infinity).map(one => one.finished.catch(() => undefined)))
})
export const picture = page => page.screenshot({ fullPage: true, animations: 'disabled' })
/** Where the page has what the file cannot have, and where it has a photograph that is packed once more. */
const places = page => page.evaluate(() => Object.fromEntries(['lost', 'lossy'].map(kind => [kind, [...document.querySelectorAll(`[data-${kind}]`)].map(one => {
  const { x, y, width, height } = one.getBoundingClientRect()
  return { x: x + scrollX, y: y + scrollY, width, height }
})])))

/** Takes a page that has come to rest. In the folder NAME.png is how it looked before, NAME.html what was saved, NAME.words.json where its words stood, and NAME.json what is known of both. */
export async function take(page, script, folder, name) {
  const before = await picture(page), shown = await words(page), asked = [], listen = request => asked.push(request.url()), began = performance.now()
  page.on('request', listen)
  const [download, answer] = await Promise.all([page.waitForEvent('download', { timeout: 30_000 }), page.evaluate(script)])
  const took = Math.round(performance.now() - began), html = await readFile(await download.path(), 'utf8')
  page.off('request', listen)
  const after = await picture(page), isAsItWas = before.equals(after)
  await mkdir(folder, { recursive: true })
  await writeFile(join(folder, `${name}.html`), html)
  await writeFile(join(folder, `${name}.png`), before)
  await writeFile(join(folder, `${name}.words.json`), JSON.stringify(shown))
  if (!isAsItWas) await writeFile(join(folder, `${name}.after.png`), after)
  const known = { ...page.viewportSize(), isDark: await page.evaluate(() => matchMedia('(prefers-color-scheme: dark)').matches), ...await places(page), file: download.suggestedFilename(), took, isAsItWas, answer, asked }
  await writeFile(join(folder, `${name}.json`), JSON.stringify(known, null, 1))
  return { ...known, html }
}
