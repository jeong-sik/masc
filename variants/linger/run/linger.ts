// How long the program of a page lives on after the page is closed, and how much it holds then.
import { execFile } from 'node:child_process'
import { platform } from 'node:os'
import { setTimeout as pause } from 'node:timers/promises'
import { promisify } from 'node:util'
import { crc32, deflateSync } from 'node:zlib'
import { startBrowser } from '../src/eyes/browser.ts'
import { draw } from '../src/eyes/look.ts'
import { findBrowser } from '../src/find-browser.ts'
import { readFrame } from '../src/frames.ts'

const run = promisify(execFile), SIDE = 4000, PICTURES = 4, PAGES = 5
/** A picture of one colour, small as a file and 64 MB once it is read. */
function picture(shade: number): string {
  const row = Buffer.alloc(SIDE * 3 + 1, shade); row[0] = 0
  const chunk = (type: string, data: Buffer) => { const body = Buffer.concat([Buffer.from(type), data]), size = Buffer.alloc(4), sum = Buffer.alloc(4); size.writeUInt32BE(data.length); sum.writeUInt32BE(crc32(body)); return Buffer.concat([size, body, sum]) }
  const head = Buffer.alloc(13); head.writeUInt32BE(SIDE, 0); head.writeUInt32BE(SIDE, 4); head[8] = 8; head[9] = 2
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', head), chunk('IDAT', deflateSync(Buffer.concat(Array.from({ length: SIDE }, () => row)), { level: 1 })), chunk('IEND', Buffer.alloc(0))]).toString('base64')
}
const heavy = `<!doctype html><style>img { display: block; width: 100% }</style>${Array.from({ length: PICTURES }, (_, i) => `<img alt="" src="data:image/png;base64,${picture(60 + i * 40)}">`).join('')}`
const light = '<!doctype html><p>Bread</p>'

const eyes = await startBrowser((await findBrowser(undefined))!)
async function programs(): Promise<string> {
  const { stdout } = await run('ps', ['-axww', '-o', 'pid=,ppid=,rss=,stat=,command='], { maxBuffer: 1e8 })
  const rows = stdout.trim().split('\n').map(row => { const [pid, parent, held, state, ...words] = row.trim().split(/\s+/); return { pid: Number(pid), parent: Number(parent), held: Number(held) / 1024, state, words: words.join(' ') } })
  const theirs = new Set([process.pid])
  for (let before = 0; before !== theirs.size;) { before = theirs.size; for (const { pid, parent } of rows) if (theirs.has(parent)) theirs.add(pid) }
  const all = rows.filter(({ pid, words }) => theirs.has(pid) && words.includes('--type=renderer')).sort((a, b) => a.pid - b.pid), known = new Set(await eyes.programs())
  return `${all.length} renderers, ${all.filter(({ pid }) => known.has(pid)).length} that the browser knows, MB ${all.map(({ held }) => Math.round(held)).join(' ')}`
}
try {
  console.log(`LINGER ${platform()}, before any page: ${await programs()}`)
  for (const [name, html] of [['light', light], ['heavy', heavy]] as const) {
    for (let i = 1; i <= PAGES; i++) {
      const from = performance.now(), drawing = await draw(eyes, html)
      await drawing.see(readFrame('1440')!)
      const seen = performance.now(), held = await programs(), asked = performance.now()
      await drawing.close()
      console.log(`LINGER ${name} page ${i}: seen in ${Math.round(seen - from)} ms: ${held}; closed in ${Math.round(performance.now() - asked)} ms: ${await programs()}`)
    }
    for (const wait of [200, 800, 2000, 4000, 8000]) { await pause(wait); console.log(`LINGER ${name}, ${wait} ms later: ${await programs()}`) }
  }
} finally { await eyes.close() }
