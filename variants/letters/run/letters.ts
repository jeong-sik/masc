// Whether the letters of a page are on each of the pictures that they are looked for in. It takes pages again and
// again, with the browser as the studio starts it or with more switches, and counts the lines that have no letters
// on the picture where they are painted. The pictures of the first such page are kept.
//   node run/letters.ts OUT TIMES [SWITCH...]
import { createHash } from 'node:crypto'
import { chmod, readFile, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { type Browser, startBrowser } from '../src/eyes/browser.ts'
import { paintLetters } from '../src/eyes/ink.ts'
import { draw } from '../src/eyes/look.ts'
import { openFetcher } from '../src/fetch.ts'
import { findBrowser } from '../src/find-browser.ts'
import { openFonts } from '../src/fonts.ts'
import { needs, readFoundation } from '../src/foundation.ts'
import { orderOf } from '../src/order.ts'
import { frameOf } from '../src/serve/draft.ts'
import { type Job, openHand } from '../src/studio.ts'
import { settle } from '../src/values.ts'
import { wantedBy } from '../src/wanted.ts'

const PAGES = [{ name: '06-scroll', dressed: true }, { name: '07-trigger', dressed: true }, { name: '03-scroll', dressed: false }, { name: '04-month', dressed: false }]
const HALF = 0.5, ROUNDS = 30

const [folder = '.', often = '10', ...switches] = process.argv.slice(2), out = resolve(folder), times = Number(often)
const kind = switches.map(s => s.replace(/^--/, '')).join('+') || 'as-it-is'

async function decided(): Promise<Job['foundation']> {
  const read = readFoundation(await readFile('run/pages/f.txt', 'utf8'))
  if (!read.ok) throw new Error('the foundation was not read')
  const order = orderOf(needs(read.value))
  if (order.kind !== 'ordered') throw new Error('the foundation goes round in a circle')
  const values = settle(read.value, order.names)
  if (!values.ok) throw new Error('the foundation has no values')
  return { read: read.value, values: values.value }
}

// The browser is started by a script that adds the switches.
const program = join(out, `${kind}.sh`)
await writeFile(program, `#!/bin/bash\nexec "${(await findBrowser(undefined))!}" "$@" ${switches.join(' ')}\n`)
await chmod(program, 0o755)

const eyes = await startBrowser(program), shots: { width: number; scale: number; data: Buffer }[] = []
const watched: Browser = {
  ...eyes,
  async open() {
    const page = await eyes.open()
    return {
      ...page,
      async call(method: string, params: Record<string, unknown> = {}) {
        const came = await page.call(method, params), clip = params['clip'] as { width: number; scale: number } | undefined
        if (method === 'Page.captureScreenshot' && params['format'] === 'png' && clip) shots.push({ width: clip.width, scale: clip.scale, data: Buffer.from(String(came['data']), 'base64') })
        return came
      },
    }
  },
}
console.log(`=== ${kind}, ${process.platform}, ${eyes.product}`)
try {
  const fonts = openFonts('/tmp/fonts'), fetcher = openFetcher(fonts), hand = openHand(watched, fonts), foundation = await decided()
  for (const { name, dressed } of PAGES) {
    const html = await readFile(`run/pages/${name}.html`, 'utf8'), job: Job = { html, lang: 'ko', foundation: dressed ? foundation : undefined, parts: [], assets: new Map(), frames: [frameOf('390'), frameOf('1440')] }
    await fetcher.bring(wantedBy([html], job.foundation?.values ?? new Map()))
    const bare = new Map<string, number>(), began = performance.now()
    let made = await hand.make(job)
    for (let i = 0; i < times; i++) {
      if (i) { shots.length = 0; made = await hand.make(job) }
      for (const { seen } of made.shown) for (const l of seen.lines) {
        if (!l.shown || !(l.absent || (l.covered ?? 0) > HALF)) continue
        const who = `${seen.frame.width}: ${l.at} "${l.text}"`
        if (!bare.size) for (const [n, shot] of shots.filter(s => s.scale === HALF && s.width === seen.frame.width).entries()) await writeFile(join(out, `${kind}.${name}.${seen.frame.width}.${n}.png`), shot.data)
        bare.set(who, (bare.get(who) ?? 0) + 1)
      }
    }
    console.log(`${name}, drawn ${times} times, ${Math.round((performance.now() - began) / times)} ms each: ${[...bare].map(([who, n]) => `${who} without its letters ${n} times`).join('; ') || 'every line has its letters'}`)

    // One page that stays open, and its letters painted and taken away by turns.
    const sheet = await draw(watched, made.page)
    for (const { seen: { frame, whole } } of made.shown) {
      await sheet.wants(frame)
      const kinds = new Map<string, { colour: string; n: number; data: Buffer }>()
      for (let i = 0; i < ROUNDS; i++) for (const colour of ['#ff00ff', 'transparent']) {
        await sheet.run(paintLetters, colour, false)
        shots.length = 0
        await sheet.pixels(whole, HALF)
        const { data } = shots[0]!, is = `${colour} ${createHash('sha256').update(data).digest('hex').slice(0, 8)}`
        kinds.set(is, { colour, data, n: (kinds.get(is)?.n ?? 0) + 1 })
      }
      const each = ['#ff00ff', 'transparent'].map(colour => [...kinds.values()].filter(k => k.colour === colour).map(k => k.n))
      console.log(`  ${frame.width}: ${ROUNDS} pictures with painted letters come in ${each[0]!.length} kinds (${each[0]!.join(', ')}), without letters in ${each[1]!.length} (${each[1]!.join(', ')})`)
      if (kinds.size > 2) for (const [is, { data }] of kinds) await writeFile(join(out, `${kind}.${name}.${frame.width}.${is.replace(/[# ]/g, '')}.png`), data)
    }
    await sheet.close()
  }
} finally { await eyes.close() }
