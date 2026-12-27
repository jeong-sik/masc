// Why words and whole boxes are missing now and then in the pictures that a page is measured by, although no picture is
// drawn before all of its parts are ready: with the headless shell 161 on macOS, 5 of 18 drawings of the page with many
// boxes that scroll had no words in eight of them (run 52166701735). Tries what could keep it from happening.
//
// What Chromium does (cc/tiles/raster_tile_priority_queue_required.cc, cc/trees/draw_property_utils.cc): a new state of a
// page is shown once its tiles are painted. A tile that the state before it has too is left where it is, and is waited for
// there, but only if its layer takes part in the picture. A layer in a group with an opacity, a blend mode or a backdrop
// does not while the group is out of the window. The window of a page is as large as its screen, and as large as the page
// only while a picture is taken. So a box far down whose letters took another colour in between is not waited for. `held`
// keeps the window as large as the page from the first picture to the last.
//   node run/stale.ts draw WAY SECONDS NUMBER     draws the pages again and again, each time in a browser of its own
//   node run/stale.ts cells                       draws once what a sheet of pictures is made of, so that all sheets are of the same
//   node run/stale.ts tell OUT                    holds every picture against the one that most drawings have
import { createHash } from 'node:crypto'
import { appendFile, chmod, mkdir, readFile, writeFile } from 'node:fs/promises'
import { join } from 'node:path'
import { crc32, deflateSync } from 'node:zlib'
import { sets } from '../src/board.ts'
import { compose } from '../src/compose.ts'
import { type Browser, type Page, startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { type Pixels, readPng } from '../src/eyes/png.ts'
import { findBrowser } from '../src/find-browser.ts'
import { PAGES } from './pages.ts'

/** Which pages, the most telling ones first. A `sheet` is four pictures laid beside each other, as a board shows them. */
const SHOWN = (process.env['SHOWN'] ?? 'boxes,glass').split(',')
const HERE = process.env['STALE'] ?? '/tmp/stale', [verb, ...rest] = process.argv.slice(2)
interface Way { readonly flags?: (flag: string) => string | undefined; readonly before?: (page: Page) => Promise<unknown>; readonly twice?: true; readonly beyond?: boolean; readonly held?: true }
const BLINK = '--enable-blink-features=', withBlink = (feature: string) => (flag: string) => (flag.startsWith(BLINK) ? `${flag},${feature}` : flag)
/** Two whole frames of the page. */
const frames = (page: Page) => page.run(async () => { for (let i = 0; i < 2; i++) { const next = document.documentElement.animate(null, 1); await next.ready; next.cancel() } })
const WAYS: Readonly<Record<string, Way>> = {
  main: { flags: flag => (flag === '--enable-features=BypassOutdatedSurfaceActivation' ? undefined : flag) },
  mended: {},
  none: { flags: flag => (flag === '--run-all-compositor-stages-before-draw' ? undefined : flag) },
  // All of a page is painted, also what lies out of sight: "If a painting bug no longer reproduces with this feature enabled,
  // then the bug is caused by incorrect cull rects." (runtime_enabled_features.json5)
  infinite: { flags: withBlink('InfiniteCullRect') },
  // Boxes that scroll are painted with what is around them, and not as layers of their own.
  together: { flags: withBlink('PreferNonCompositedScrolling') },
  frames: { before: frames },
  twice: { twice: true },
  beyond: { beyond: true },
  // As phones are drawn: the page paints all of itself without being told, so nothing is laid out anew for a picture.
  plain: { beyond: false },
  held: { beyond: false, held: true },
  // The same without waiting for every layer, and with nothing to mend the standstill that comes of waiting.
  loose: { beyond: false, held: true, flags: flag => (flag === '--run-all-compositor-stages-before-draw' || flag === '--enable-features=BypassOutdatedSurfaceActivation' ? undefined : flag) },
}

interface Shot { readonly what: string; readonly data: Buffer }
interface Row { readonly way: string; readonly page: string; readonly at: string; readonly shots: readonly { readonly what: string; readonly is: string }[]; readonly absent: number; readonly ms: number }

const crop = (all: Pixels, x0: number, y0: number, width: number, height: number): Buffer => {
  const row = width * 3 + 1, rows = Buffer.alloc(row * height)
  for (let y = 0; y < height; y++) for (let x = 0; x < width; x++) for (let c = 0; c < 3; c++) rows[y * row + 1 + x * 3 + c] = all.data[((y0 + y) * all.width + x0 + x) * all.channels + c] ?? 0
  const part = (kind: string, data: Buffer) => { const body = Buffer.concat([Buffer.from(kind, 'latin1'), data]), whole = Buffer.alloc(body.length + 8); whole.writeUInt32BE(data.length, 0); body.copy(whole, 4); whole.writeUInt32BE(crc32(body), body.length + 4); return whole }
  const about = Buffer.alloc(13); about.writeUInt32BE(width, 0); about.writeUInt32BE(height, 4); about[8] = 8; about[9] = 2
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), part('IHDR', about), part('IDAT', deflateSync(rows)), part('IEND', Buffer.alloc(0))])
}

const CELL = 32, CLEARLY = 60, OF_A_CELL = 50, SO_MANY = 5
interface Apart { readonly fields: number; readonly most?: number; readonly box: readonly [number, number, number, number] }
/** The fields of a picture where more than a line of points is clearly otherwise. */
function fieldsApart(a: Pixels, b: Pixels): Apart | undefined {
  if (a.width !== b.width || a.height !== b.height) return { fields: Infinity, box: [0, 0, 1, 1] }
  const wide = Math.ceil(a.width / CELL), counts = new Uint16Array(wide * Math.ceil(a.height / CELL))
  for (let y = 0; y < a.height; y++) for (let x = 0; x < a.width; x++) {
    const i = y * a.width + x
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs(a.data[i * a.channels + c]! - b.data[i * b.channels + c]!))
    if (by > CLEARLY) counts[Math.floor(y / CELL) * wide + Math.floor(x / CELL)]!++
  }
  const found = [...counts].flatMap((n, i) => (n > OF_A_CELL ? [i] : []))
  if (found.length < SO_MANY) return undefined
  const xs = found.map(i => i % wide), ys = found.map(i => Math.floor(i / wide))
  return { fields: found.length, box: [Math.min(...xs) * CELL, Math.min(...ys) * CELL, Math.min(a.width, (Math.max(...xs) + 1) * CELL), Math.min(a.height, (Math.max(...ys) + 1) * CELL)] }
}

/** A sheet of pictures has no words to lose, so every point that is otherwise counts. */
function pointsApart(a: Pixels, b: Pixels): Apart | undefined {
  if (a.width !== b.width || a.height !== b.height) return { fields: Infinity, box: [0, 0, 1, 1] }
  let points = 0, most = 0, left = Infinity, top = Infinity, right = 0, bottom = 0
  for (let i = 0; i < a.width * a.height; i++) {
    let by = 0
    for (let c = 0; c < 3; c++) by = Math.max(by, Math.abs(a.data[i * a.channels + c]! - b.data[i * b.channels + c]!))
    if (!by) continue
    const x = i % a.width, y = Math.floor(i / a.width)
    points++; most = Math.max(most, by); left = Math.min(left, x); right = Math.max(right, x + 1); top = Math.min(top, y); bottom = Math.max(bottom, y + 1)
  }
  return points ? { fields: points, most, box: [left, top, right, bottom] } : undefined
}

async function drawing(name: string, seconds: number, number: string): Promise<void> {
  const way = WAYS[name]
  if (!way) throw new Error(`there is no way called "${name}"`)
  await mkdir(join(HERE, 'pictures'), { recursive: true })
  const real = (await findBrowser(undefined))!, program = join(HERE, `browser-${name}.${number}.sh`), { FLAGS } = await import('../src-any/eyes/browser.ts') as unknown as { FLAGS: readonly string[] }
  // The flags of the engine are in a list that nobody else sees, so the browser is told of the others by a program in front of it.
  const changed = FLAGS.map(flag => [flag, way.flags ? way.flags(flag) : flag] as const).filter(([is, was]) => is !== was)
  await writeFile(program, `#!/bin/bash\nall=()\nfor one in "$@"; do\n  case "$one" in\n${changed.map(([from, to]) => `    '${from}') ${to === undefined ? '' : `all+=('${to}')`} ;;`).join('\n')}\n    *) all+=("$one") ;;\n  esac\ndone\nexec "${real}" "\${all[@]}"\n`)
  await chmod(program, 0o755)
  let shots: Shot[] = []
  const watched = (eyes: Browser): Browser => ({ ...eyes, async open() {
    const page = await eyes.open()
    let metrics: Record<string, unknown> = {}, holds = ''
    return { ...page, async call(method: string, params: Record<string, unknown> = {}) {
      if (method === 'Emulation.setDeviceMetricsOverride') { metrics = params; holds = '' }
      if (method !== 'Page.captureScreenshot') return page.call(method, params)
      const clip = params['clip'] as { x: number; y: number; width: number }, all = JSON.stringify(clip)
      if (way.held && holds !== all && clip.x === 0 && clip.y === 0 && Math.abs(clip.width - Number(metrics['width'])) <= 2) { await page.call('Emulation.setDeviceMetricsOverride', { ...metrics, viewport: clip }); holds = all }
      const into = shots, { quality: _quality, ...asked } = params, { width, height, scale } = params['clip'] as { width: number; height: number; scale: number }
      await way.before?.(page)
      const ask = { ...asked, format: 'png', optimizeForSpeed: true, ...(way.beyond === undefined ? {} : { captureBeyondViewport: way.beyond }) }
      if (way.twice) await page.call(method, ask)
      const came = await page.call(method, ask)
      into.push({ what: `${String(params['format'])} of ${Math.round(width)}x${Math.round(height)}, x${Math.round(scale * 100) / 100}`, data: Buffer.from(String(came['data']), 'base64') })
      return came
    } }
  } })
  const html = new Map(SHOWN.map(page => [page, page === 'sheet' ? '' : compose({ html: PAGES[page]!(), lang: 'ko', css: '', parts: [], assets: new Map() }).drawn]))
  const cells = html.has('sheet') ? await Promise.all([0, 1, 2, 3].map(async i => [{ label: `case ${i}`, picture: await readFile(join(HERE, `cell.${i}`)), width: 300, height: 200 }])) : []
  /** Notes the pictures that were taken, and keeps each that is new. */
  const noteAll = async () => {
    const noted: { what: string; is: string }[] = []
    for (const { what, data } of shots) {
      const is = createHash('sha256').update(data).digest('hex').slice(0, 16)
      noted.push({ what, is })
      if (!kept.has(is)) { kept.add(is); await writeFile(join(HERE, 'pictures', `${is}.png`), data, { flag: 'wx' }).catch(() => undefined) }
    }
    return noted
  }
  const end = performance.now() + seconds * 1000, kept = new Set<string>()
  let n = 0
  while (performance.now() < end) for (const [page, text] of html) {
    if (performance.now() > end) break
    const eyes = await startBrowser(program), began = performance.now()
    shots = []
    try {
      const rows: Row[] = []
      if (page === 'sheet') {
        await sets(watched(eyes), cells)
        rows.push({ way: name, page, at: `${number}.${n}`, shots: await noteAll(), absent: 0, ms: performance.now() - began })
      }
      const one = page === 'sheet' ? undefined : await draw(watched(eyes), text)
      for (const [width, dark] of one ? [390, 1440].flatMap(w => (page === 'night' ? [[w, false], [w, true]] as const : [[w, false]] as const)) : []) {
        shots = []
        const { lines } = await one!.see({ width, height: width === 390 ? 844 : 900, fixed: false, dark })
        await one!.picture()
        rows.push({ way: name, page: `${page}.${width}${dark ? '.dark' : ''}`, at: `${number}.${n}`, shots: await noteAll(), absent: lines.filter(l => l.absent).length, ms: performance.now() - began })
      }
      await appendFile(join(HERE, `rows.${name}.${number}.txt`), rows.map(r => `${JSON.stringify(r)}\n`).join(''))
    } catch (problem) { console.log(`${name} ${page} ${n}: ${String(problem).slice(0, 200)}`) } finally { await eyes.close() }
    n++
  }
  console.log(`${name}.${number}: ${n} drawings with ${(await startBrowser(program).then(async eyes => { await eyes.close(); return eyes.product }))}; other flags: ${changed.map(([from, to]) => `${from} -> ${to ?? 'none'}`).join(', ') || 'none'}`)
}

async function tell(out: string): Promise<void> {
  const { readdir } = await import('node:fs/promises'), files = (await readdir(HERE)).filter(f => f.startsWith('rows.')), rows = (await Promise.all(files.map(f => readFile(join(HERE, f), 'utf8')))).flatMap(t => t.split('\n').filter(Boolean).map(l => JSON.parse(l) as Row))
  const count = new Map<string, { drawings: number; lacking: number; absent: Map<number, number>; places: Map<string, number>; ms: number[] }>()
  const pixels = async (is: string) => readPng(await readFile(join(HERE, 'pictures', `${is}.png`)))
  const bad = new Map<string, Set<string>>(), until = performance.now() + Number(process.env['TELLING'] ?? 330) * 1000
  let kept = 0, unread = 0
  for (const page of [...new Set(rows.map(r => r.page))].sort()) {
    const mine = rows.filter(r => r.page === page), most = Math.max(...mine.map(r => r.shots.length)), apart = page === 'sheet' ? pointsApart : fieldsApart
    for (let i = 0; i < most; i++) {
      const by = new Map<string, number>()
      for (const { shots } of mine) { const s = shots[i]; if (s) by.set(`${s.what}|${s.is}`, (by.get(`${s.what}|${s.is}`) ?? 0) + 1) }
      // Pictures that are alike but for single points go together. The largest group is what the page looks like.
      const groups: { readonly head: Pixels; readonly what: string; readonly all: Set<string>; n: number; readonly is: string }[] = []
      for (const [key, n] of [...by].sort((a, b) => b[1] - a[1])) {
        if (performance.now() > until) { unread += n; continue }
        const [what, is] = key.split('|') as [string, string], here = await pixels(is), like = groups.find(g => g.what === what && !apart(g.head, here))
        if (like) { like.all.add(is); like.n += n } else groups.push({ head: here, what, all: new Set([is]), n, is })
      }
      groups.sort((a, b) => b.n - a.n)
      const right = groups[0]
      if (!right) continue
      for (const other of groups.slice(1)) {
        const by = apart(right.head, other.head) ?? { fields: 0, box: [0, 0, 1, 1] as const }, who = new Map<string, number>()
        for (const r of mine) if (other.all.has(r.shots[i]?.is ?? '')) { who.set(r.way, (who.get(r.way) ?? 0) + 1); const key = `${r.way} ${r.page} ${r.at}`; bad.set(key, (bad.get(key) ?? new Set()).add(`${i}`)) }
        console.log(`${page}, picture ${i} (${other.what}${other.what === right.what ? '' : `, but most are ${right.what}`}): ${other.n} drawings are otherwise in ${by.fields} ${page === 'sheet' ? `points, by at most ${by.most}` : 'fields'}, x ${by.box[0]}-${by.box[2]}, y ${by.box[1]}-${by.box[3]}: ${[...who].map(([w, k]) => `${w} ${k}`).join(', ')}`)
        if (kept < 24 && Number.isFinite(by.fields)) {
          kept++
          const [x0, y0, x1, y1] = by.box, width = Math.min(700, x1 - x0), height = Math.min(900, y1 - y0)
          await writeFile(join(out, `${page}.${i}.${other.is}.right.png`), crop(right.head, x0, y0, width, height)); await writeFile(join(out, `${page}.${i}.${other.is}.other.png`), crop(other.head, x0, y0, width, height))
        }
      }
    }
  }
  for (const r of rows) {
    const key = `${r.way} ${r.page}`, c = count.get(key) ?? { drawings: 0, lacking: 0, absent: new Map<number, number>(), places: new Map<string, number>(), ms: [] }, wrong = bad.get(`${r.way} ${r.page} ${r.at}`)
    c.drawings++; if (wrong) { c.lacking++; for (const i of wrong) c.places.set(i, (c.places.get(i) ?? 0) + 1) }
    c.absent.set(r.absent, (c.absent.get(r.absent) ?? 0) + 1); c.ms.push(r.ms); count.set(key, c)
  }
  if (unread) console.log(`(${unread} pictures were not looked at, for want of time)`)
  for (const [key, c] of [...count].sort(([a], [b]) => a.localeCompare(b))) console.log(`in short, ${key}: ${c.lacking} of ${c.drawings} drawings lacked something${c.lacking ? ` (${[...c.places].map(([i, n]) => `picture ${i}: ${n}`).join(', ')})` : ''}; lines without letters: ${[...c.absent].sort((a, b) => b[1] - a[1]).map(([n, k]) => `${n} in ${k}`).join(', ')}; ${Math.round(c.ms.toSorted((a, b) => a - b)[Math.floor(c.ms.length / 2)]!)} ms`)
}

/** Four pictures of two colours each, as WebP. */
async function cells(): Promise<void> {
  await mkdir(HERE, { recursive: true })
  const eyes = await startBrowser((await findBrowser(undefined))!)
  for (const [i, colours] of [['#888', '#fc0'], ['#f00', '#fc0'], ['#888', '#00f'], ['#0a0', '#fc0']].entries()) {
    const page = await eyes.open()
    await page.run((all: readonly string[]) => { document.body.style.cssText = 'margin:0'; for (const colour of all) { const part = document.createElement('div'); part.style.cssText = `height:${100 / all.length}vh;background:${colour}`; document.body.append(part) } }, colours)
    await page.call('Emulation.setDeviceMetricsOverride', { width: 300, height: 200, deviceScaleFactor: 1, mobile: false })
    const { data } = await page.call('Page.captureScreenshot', { format: 'webp', quality: 86, clip: { x: 0, y: 0, width: 300, height: 200, scale: 1 } })
    await writeFile(join(HERE, `cell.${i}`), Buffer.from(String(data), 'base64'))
    await page.close()
  }
  await eyes.close()
}

if (verb === 'cells') await cells()
else if (verb === 'draw') { const [name = 'main', seconds = '60', number = '1'] = rest; await drawing(name, Number(seconds), number) }
else if (verb === 'tell') await tell(rest[0] ?? '.')
else throw new Error(`there is no "${verb}"`)
process.exit(0)
