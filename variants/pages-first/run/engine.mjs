// Starts the engine as the add-on does, and asks it for designs. Weighs what a question takes: by the clock, by the processor for the
// browser, and by the processor for the engine itself.
import { execFile } from 'node:child_process'
import { readdir, readFile } from 'node:fs/promises'
import { platform } from 'node:os'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { secondsIn } from '../src/serve/limits.ts'
import { decided } from '../test/decided.ts'
import { start } from '../test/program.ts'

const run = promisify(execFile), TICKS = 100
export const read = file => readFile(new URL(`./sheets/${file}`, import.meta.url), 'utf8')

/** Every program that is there: its parent, and what it has worked in seconds. */
async function programs() {
  if (platform() !== 'linux') {
    const { stdout } = await run('ps', ['-A', '-o', 'pid=,ppid=,time='], { maxBuffer: 1 << 24 })
    return new Map(stdout.trim().split('\n').map(row => row.trim().split(/\s+/)).map(([id, of, time]) => [Number(id), { of: Number(of), s: secondsIn(time) }]))
  }
  const ids = (await readdir('/proc')).filter(name => /^\d+$/.test(name))
  const rows = await Promise.all(ids.map(async id => { const row = await readFile(`/proc/${id}/stat`, 'utf8').catch(() => ''), after = row.slice(row.lastIndexOf(')') + 2).split(' '); return row ? [[Number(id), { of: Number(after[1]), s: (Number(after[11]) + Number(after[12])) / TICKS }]] : [] }))
  return new Map(rows.flat())
}
const under = (all, top) => [...all].filter(([id]) => { for (let at = all.get(id)?.of, n = 0; at && n < 40; at = all.get(at)?.of, n++) if (at === top) return true; return false }).map(([id]) => id)

export async function engine() {
  const ends = [], one = await start({ after: end => { ends.push(end) }, signal: new AbortController().signal })
  const { browser, none } = await one.hello()
  if (!browser) throw new Error(JSON.stringify(none))
  const weighed = async work => {
    const before = await programs(), last = new Map(), began = performance.now()
    let going = true
    const own = all => all.get(one.pid)?.s ?? 0
    const watch = (async () => { while (going) { const all = await programs(); for (const id of under(all, one.pid)) last.set(id, all.get(id).s); await pause(100) } })()
    const came = await work(), clock = (performance.now() - began) / 1000
    going = false; await watch
    return { came, clock, browser: [...last].reduce((sum, [id, s]) => sum + s - (before.get(id)?.s ?? 0), 0), own: own(await programs()) - own(before) }
  }
  const draftOf = async ({ html, foundation, parts = [], lang = 'ko' }) => {
    const draft = {
      lang, sheet: await one.kept.put(html), pictures: [], parts: await Promise.all(parts.map(async p => ({ name: p.name, text: await one.kept.put(p.html) }))), order: [],
      ...(foundation ? { foundation: await one.told({ ask: 'read', text: foundation }), order: [...decided(foundation).values.keys()] } : {}),
    }
    const { missing } = await one.told({ ask: 'fonts', draft })
    if (missing.length) console.log(`  no fonts: ${JSON.stringify(missing)}`)
    return draft
  }
  return { ...one, browser, weighed, draftOf, close: async () => { for (const end of ends) await end() } }
}
