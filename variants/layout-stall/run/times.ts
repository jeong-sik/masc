// How long a release waits for the layout of one page at three widths.
//   node run/times.ts ENGINE NAME PAGE
import { readFile } from 'node:fs/promises'
import { resolve } from 'node:path'
import { findBrowser } from '../src/find-browser.ts'
import { noFonts } from '../test/program.ts'

const [engine = '', name = '', page = ''] = process.argv.slice(2)
const { startBrowser } = await import(resolve(engine, 'src/eyes/browser.ts')) as typeof import('../src/eyes/browser.ts')
const { openHand } = await import(resolve(engine, 'src/studio.ts')) as typeof import('../src/studio.ts')
const { laidOn } = await import(resolve(engine, 'src/carry/native.ts')) as typeof import('../src/carry/native.ts')
const { frameOf } = await import(resolve(engine, 'src/serve/draft.ts')) as typeof import('../src/serve/draft.ts')
const eyes = await startBrowser((await findBrowser(undefined))!), hand = openHand(eyes, noFonts), html = await readFile(page, 'utf8'), took: number[] = []
let text = ''
for (let i = 0; i < 6; i++) {
  const from = performance.now(), laid = await laidOn(frameOf('390'), frame => hand.layout({ html, lang: 'ko', foundation: undefined, parts: [], assets: new Map(), frames: [] }, frame))
  took.push(Math.round(performance.now() - from)); text = JSON.stringify(laid)
}
const { createHash } = await import('node:crypto')
console.log(`TIMES ${page.split('/').at(-1)} ${name}: ${took.join(' ')} ms; what was read: ${createHash('sha256').update(text).digest('hex').slice(0, 12)}`)
await eyes.close()
