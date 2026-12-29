// Where the time goes inside a page while it is read: by function, alone and with all that it calls.
import { readFileSync } from 'node:fs'
import { compose } from '../src/compose.ts'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { readFrame } from '../src/frames.ts'
import { browser } from '../test/program.ts'

interface Profile { readonly nodes: readonly { readonly id: number; readonly callFrame: { readonly functionName: string; readonly lineNumber: number }; readonly children?: readonly number[] }[]; readonly samples: readonly number[]; readonly timeDeltas: readonly number[] }
const one = await startBrowser(browser!), ROUNDS = 5
const top = (all: ReadonlyMap<string, number>, most: number) => [...all].toSorted((a, b) => b[1] - a[1]).slice(0, most).map(([what, ms]) => `${(ms / ROUNDS).toFixed(1).padStart(7)} ms  ${what}`)
try {
  for (const page of ['tasteful-pricing', 'plain-essay', 'tasteful-bakery']) for (const width of ['1440', '390']) {
    const html = compose({ html: readFileSync(`scripts/planted/${page}.html`, 'utf8'), lang: 'ko', css: '', parts: [], assets: new Map() } as unknown as Parameters<typeof compose>[0]).drawn
    const drawing = await draw(one, html), frame = readFrame(width)!
    try {
      await drawing.see(frame)
      const size = await drawing.run(() => ({ elements: document.querySelectorAll('*').length, letters: document.body.textContent!.length }))
      await drawing.call('Profiler.enable')
      await drawing.call('Profiler.setSamplingInterval', { interval: 100 })
      const self = new Map<string, number>(), whole = new Map<string, number>()
      let took = 0
      for (let round = 0; round < ROUNDS; round++) {
        await drawing.call('Profiler.start')
        const from = performance.now()
        await drawing.see(frame)
        took += performance.now() - from
        const { profile } = await drawing.call('Profiler.stop') as unknown as { profile: Profile }
        const at = new Map(profile.nodes.map(n => [n.id, `${n.callFrame.functionName || '(no name)'}:${n.callFrame.lineNumber}`])), up = new Map<number, number>()
        for (const n of profile.nodes) for (const child of n.children ?? []) up.set(child, n.id)
        profile.samples.forEach((id, i) => {
          const ms = profile.timeDeltas[i]! / 1000, name = at.get(id)!, seen = new Set<string>()
          if (/^\((idle|program|root)\)/.test(name)) return
          self.set(name, (self.get(name) ?? 0) + ms)
          for (let n: number | undefined = id; n !== undefined; n = up.get(n)) { const what = at.get(n)!; if (!seen.has(what)) { seen.add(what); whole.set(what, (whole.get(what) ?? 0) + ms) } }
        })
      }
      console.log(`INSIDE ${page} at ${width}: one look ${Math.round(took / ROUNDS)} ms, ${size.elements} elements, ${size.letters} letters`)
      const alone = top(self, 16), all = top(whole, 34)
      for (let i = 0; i < Math.max(alone.length, all.length); i++) console.log(`INSIDE   ${(alone[i] ?? '').padEnd(48)} | ${all[i] ?? ''}`)
    } finally { await drawing.close() }
  }
} finally { await one.close() }
