// node run/pages.mjs OUT FONTS: draws every page of the three designs at both of its frames, tells what that takes, and keeps each
// page as it leaves. All pages of a design get the letters of all of them, as they will when they come from one text.
import { execFile } from 'node:child_process'
import { mkdir, readdir, readFile, writeFile } from 'node:fs/promises'
import { platform } from 'node:os'
import { join } from 'node:path'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { openFetcher } from '../src/fetch.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { readFrame } from '../src/frames.ts'
import { orderOf } from '../src/order.ts'
import { secondsIn } from '../src/serve/limits.ts'
import { openHand } from '../src/studio.ts'
import { tell } from '../src/tell.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'
import { browser as start } from './press.mjs'

const [, , out, folder] = process.argv, SHEETS = new URL('./sheets/', import.meta.url), run = promisify(execFile), TICKS = 100
const browser = await start(), fonts = openFonts(folder), fetcher = openFetcher(fonts), hand = openHand(browser, fonts)

/** What each program of the browser has worked, in seconds. */
async function worked() {
  const programs = await browser.programs()
  if (platform() !== 'linux') {
    const { stdout } = await run('ps', ['-o', 'pid=,time=', '-p', programs.join()]).catch(() => ({ stdout: '' }))
    return new Map(stdout.trim().split('\n').filter(Boolean).map(row => row.trim().split(/\s+/)).map(([id, time]) => [Number(id), secondsIn(time)]))
  }
  const rows = await Promise.all(programs.map(async id => { const row = await readFile(`/proc/${id}/stat`, 'utf8').catch(() => ''), after = row.slice(row.lastIndexOf(')') + 2).split(' '); return row ? [[id, (Number(after[11]) + Number(after[12])) / TICKS]] : [] }))
  return new Map(rows.flat())
}
/** The time by the clock, that of the browser's programs, and our own. A program can end with its page, so they are read all the while. */
async function weighed(work) {
  const before = await worked(), last = new Map(), own = process.cpuUsage(), began = performance.now()
  let going = true
  const watch = (async () => { while (going) { for (const [id, s] of await worked()) last.set(id, s); await pause(platform() === 'linux' ? 60 : 200) } })()
  const came = await work()
  const clock = (performance.now() - began) / 1000, { user, system } = process.cpuUsage(own)
  going = false; await watch
  return { came, clock, browser: [...last].reduce((sum, [id, s]) => sum + s - (before.get(id) ?? 0), 0), own: (user + system) / 1e6 }
}

const sum = { clock: 0, browser: 0, own: 0, pictures: 0, widths: 0 }, one = { clock: 0, browser: 0, own: 0, times: 0 }
const n = x => x.toFixed(2)
for (const design of await readdir(SHEETS)) {
  const read = async name => readFile(new URL(`${design}/${name}`, SHEETS), 'utf8'), { pages, frames } = JSON.parse(await read('pages.json'))
  const found = readFoundation(await read('foundation.txt'))
  if (!found.ok) throw new Error(JSON.stringify(found.problems))
  const foundation = { read: found.value, values: settle(found.value, orderOf(needs(found.value)).names).value }, sheets = new Map()
  for (const page of pages) sheets.set(page, await read(`${page}.html`))
  // It is used nowhere, and so it only brings its letters.
  const parts = [{ name: 'all-words', html: [...sheets.values()].join('\n') }], to = join(out, 'pages', design)
  await mkdir(to, { recursive: true })
  await fetcher.bring(wantedBy([...sheets.values()], foundation.values))
  const sizes = ['390', '1440'].map(readFrame)
  console.log(`\n== ${design}: ${pages.join(' ')}; meant for ${frames.join()}`)
  for (const page of pages) {
    const job = { html: sheets.get(page), lang: 'ko', foundation, parts, assets: new Map(), frames: sizes }, { came: made, ...took } = await weighed(() => hand.make(job))
    await writeFile(join(to, `${page}.html`), made.page)
    for (const { seen, picture } of made.shown) await writeFile(join(to, `${page}-${seen.frame.width}.webp`), picture)
    await writeFile(join(to, `${page}.txt`), tell(made))
    const widths = made.shown.length + made.between.measured.length
    console.log(`  ${page}: ${n(took.clock)} s by the clock, ${n(took.browser)} s of the browser, ${n(took.own)} s our own, for ${made.shown.length} pictures and ${widths} widths; ${made.page.length} letters as it leaves`)
    for (const key of ['clock', 'browser', 'own']) sum[key] += took[key]
    sum.pictures += made.shown.length; sum.widths += widths
    const { came: _, ...alone } = await weighed(() => hand.look(job, sizes[0], undefined, 1))
    for (const key of ['clock', 'browser', 'own']) one[key] += alone[key]
    one.times++
  }
}
console.log(`\nall ${sum.pictures} pictures and ${sum.widths} widths: ${n(sum.clock)} s by the clock, ${n(sum.browser)} s of the browser, ${n(sum.own)} s our own`)
console.log(`for each picture ${n(sum.browser / sum.pictures)} s of the browser; at this rate 60 s are ${Math.floor(60 / (sum.browser / sum.pictures))} pictures`)
console.log(`one page looked at once at 390, ${one.times} times: ${n(one.clock / one.times)} s by the clock, ${n(one.browser / one.times)} s of the browser, ${n(one.own / one.times)} s our own`)
await browser.close()
