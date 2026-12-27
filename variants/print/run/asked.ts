// What a sheet with emoji takes, in more and more of their sizes, and what the
// service answers to it: on a Mac the font of the emoji goes along once for
// each size, and a drawing may take 3000 MB.
//   node run/asked.ts
import { execFile } from 'node:child_process'
import type { TestContext } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { print } from '../src/carry/print.ts'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { browser as program, start } from '../test/program.ts'

const run = promisify(execFile), SIZES = [14, 18, 22, 28, 36, 44, 60, 120], FRAME = { width: 1080, height: 1350, fixed: true, dark: false }
const page = (n: number) => `<style>body{margin:0;padding:40px;background:#fff8ea}p{margin:0 0 20px;white-space:nowrap}</style><p>Slow bread</p>${SIZES.slice(0, n).map(px => `<p style="font-size:${px}px">${px} 🦊 빵 🥐 네 시</p>`).join('')}`

console.log('== what a browser takes for emoji in so many sizes')
for (const n of [0, 1, 2, 3, 4, 5, 6, 8]) {
  const browser = await startBrowser(program!)
  let peak = 0, going = true
  const weigh = async () => { const { stdout } = await run('ps', ['-o', 'rss=', '-p', (await browser.programs()).join(',')]).catch(() => ({ stdout: '' })); return stdout.split('\n').reduce((sum, row) => sum + Number(row.trim() || 0), 0) / 1024 }
  const watch = (async () => { while (going) { peak = Math.max(peak, await weigh().catch(() => 0)); await pause(50) } })(), started = performance.now()
  try {
    const files = (await Array.fromAsync(print(browser, compose({ html: page(n), lang: 'ko', css: '', parts: [], assets: new Map() }).leaving(''), FRAME))).flatMap(p => p.files), ms = Math.round(performance.now() - started)
    console.log(`${n} sizes: ${Math.round(peak)} MB, ${ms} ms, ${files.map(f => `${f.name} ${f.data.length}`).join(', ')}`)
  } catch (problem) { console.log(`${n} sizes: ${Math.round(peak)} MB, ${String(problem)}`) } finally { going = false; await watch; await browser.close() }
}

console.log('== what the service answers')
const ends: (() => unknown)[] = [], context = { after: (end: () => unknown) => { ends.push(end) }, signal: new AbortController().signal } as unknown as TestContext
const { hello, ask, told, draft } = await start(context)
try {
  await hello()
  for (const n of [2, 4, 8]) {
    const one = await draft(page(n)), made = await told({ ask: 'draw', draft: one, frames: ['1080x1350'], brief: '' }), started = performance.now()
    const answer = await ask({ ask: 'carry', draft: one, page: made.page, pictures: made.frames.map(({ frame, picture }) => ({ frame, picture })), name: 'slow-bread', version: '1.0.0', story: [] })
    if ('no' in answer) { console.log(`${n} sizes: refused, ${answer.no.why}: ${answer.no.say.join(' ')}`); continue }
    console.log(`${n} sizes, ${Math.round(performance.now() - started)} ms: ${answer.ok.files.flatMap(f => (/\/(?:images|print)\//.test(f.name) ? [`${f.name} ${f.bytes}`] : [])).join(', ')}`)
    for (const { in: where, what, outcome, say } of answer.ok.lost) if (/^(?:images|print)/.test(where)) console.log(`  ${where}, ${what} (${outcome}): ${say}`)
  }
} finally { for (const end of ends) await end() }
