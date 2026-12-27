// Asks the engine as the add-on does, one look after the other, and tells how
// long each answer took by the clock.
//   node run/ask.ts OUT PAGE FRAME SCALE LOOK[@e12]...     LOOK is a state or a stress, such as hover or long
import { spawn } from 'node:child_process'
import { mkdir, readFile, writeFile } from 'node:fs/promises'
import { basename, join } from 'node:path'
import { createInterface } from 'node:readline'
import { findBrowser } from '../src/find-browser.ts'
import { PROTOCOL } from '../src/protocol.ts'
import { openStore } from '../src/store.ts'

const STRESS = new Set(['long', 'short', 'empty', 'many', 'large'])
const [out = '', page = '', frame = '', scale = '1', ...looks] = process.argv.slice(2), work = '/tmp/states-work', name = basename(page, '.html')
const kept = openStore(join(work, 'kept')), drawn = openStore(join(work, 'drawn'))
await Promise.all([out, join(work, 'kept'), join(work, 'drawn'), '/tmp/fonts'].map(folder => mkdir(folder, { recursive: true })))
const child = spawn(process.execPath, ['serve.ts'], { stdio: ['pipe', 'pipe', 'inherit'] }), lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]()
let last = 0, failed = false
const ask = async (question: object) => {
  const from = performance.now()
  child.stdin.write(`${JSON.stringify({ id: ++last, ...question })}\n`)
  const { value } = await lines.next()
  return { answer: JSON.parse(String(value)), seconds: ((performance.now() - from) / 1000).toFixed(1) }
}
try {
  const hello = await ask({ ask: 'hello', protocol: PROTOCOL, kept: join(work, 'kept'), drawn: join(work, 'drawn'), fonts: '/tmp/fonts', browser: await findBrowser(undefined) })
  console.log(JSON.stringify(hello.answer))
  const draft = { lang: 'ko', order: [], sheet: await kept.put(await readFile(page)), parts: [], pictures: [] }
  await ask({ ask: 'fonts', draft })
  const { seconds } = await ask({ ask: 'look', draft, frame, scale: 1 })
  console.log(`== ${name} at rest: ${seconds} s`)
  for (const one of looks) {
    const [look = '', at] = one.split('@'), { answer, seconds } = await ask({ ask: 'look', draft, frame, scale: Number(scale), ...(STRESS.has(look) ? { stress: look } : { state: look }), ...(at ? { at } : {}) })
    console.log(`\n== ${name} at ${frame}, ${one}: ${seconds} s`)
    if (answer.no) { console.log(`REFUSED ${answer.no.why}: ${answer.no.say.join('\n')}`); failed ||= answer.no.why !== 'no_place'; continue }
    const { say, picture, width, height } = answer.ok, bytes = Buffer.byteLength(say.join('\n'))
    console.log(`${say.join('\n')}\n(${width}x${height}, ${bytes} bytes of words)`)
    await writeFile(join(out, `${name}.${frame}.${one.replace('@', '-')}.webp`), (await drawn.get(picture))!)
  }
} finally { child.stdin.end() }
process.exitCode = failed ? 1 : 0
