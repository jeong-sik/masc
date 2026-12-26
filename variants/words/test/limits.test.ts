import assert from 'node:assert/strict'
import { chmod, mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { setTimeout as pause } from 'node:timers/promises'
import type { Browser } from '../src/eyes/browser.ts'
import { openEyes } from '../src/serve/browser.ts'
import { type Limits, secondsIn, within } from '../src/serve/limits.ts'
import { Refused } from '../src/serve/refused.ts'

const NONE: Limits = { work: 1e6, megabytes: 1e6, seconds: 1e6 }

/** A browser that is this test's own process, and whose work ends when it is closed. */
function browser() {
  const { promise: gone, resolve: end } = Promise.withResolvers<void>(), state = { ended: false }
  void gone.then(() => { state.ended = true })
  return { product: 'none', state, open: () => { throw new Error('nothing is drawn here') }, programs: async () => [process.pid], close: async () => { end() }, gone } satisfies Browser & { state: object }
}
type Fake = ReturnType<typeof browser>
const waiting = ({ gone }: Fake) => gone.then(() => { throw new Error('the browser ended') })
async function busy({ state }: Fake): Promise<never> {
  while (!state.ended) { for (const until = performance.now() + 50; performance.now() < until;); await pause(1) }
  throw new Error('the browser ended')
}
const heavy = (words: RegExp) => (problem: unknown) => problem instanceof Refused && problem.why === 'too_heavy' && words.test(problem.message)

test('a drawing that takes too much of anything ends with its browser and says of what', async () => {
  const [late, large, hard] = [browser(), browser(), browser()]
  await assert.rejects(within(late, () => waiting(late), { ...NONE, seconds: 0.2 }), heavy(/not drawn within 0.2 s/))
  await assert.rejects(within(large, () => waiting(large), { ...NONE, megabytes: 1 }), heavy(/MB of memory/))
  await assert.rejects(within(hard, () => busy(hard), { ...NONE, work: 0.2 }), heavy(/processor's time/))
})

test('a drawing within its limits keeps its browser, and a fault of its own stays that', async () => {
  const one = browser()
  assert.equal(await within(one, async () => 7, { ...NONE, seconds: 0.1 }), 7)
  await assert.rejects(within(one, async () => { throw new TypeError('ours') }, { ...NONE, seconds: 0.1 }), TypeError)
  await pause(200)
  assert.equal(one.state.ended, false)
})

test('the time of a program is read as macOS and as Linux write it', () => {
  assert.deepEqual(['0:01.23', '125:07.50', '00:01:02', '1-02:03:04'].map(secondsIn), [1.23, 7507.5, 62, 93784])
})

/** Writes a portable executable stub wrapping a Node script (works with empty PATH). */
async function writeStub(folder: string, name: string, script: string): Promise<string> {
  const js = join(folder, `${name}.mjs`), bin = join(folder, name)
  await writeFile(js, script)
  await writeFile(bin, `#!/bin/sh\nexec "${process.execPath}" "${js}" "$@"\n`)
  await chmod(bin, 0o755)
  return bin
}

test('a browser that hangs during startup is aborted by within and bounded on look', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-hung-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  // Never answers Browser.getVersion on pipe fd 3/4.
  const hung = await writeStub(folder, 'hung-browser', 'setInterval(() => {}, 60_000)\n')
  const ending = new AbortController()
  t.after(() => ending.abort())

  const eyes = openEyes(hung, ending.signal, () => {}, 5_000)
  const started = performance.now()
  await assert.rejects(within(eyes, () => eyes.open(), { ...NONE, seconds: 0.3 }), heavy(/not drawn within 0.3 s/))
  assert.ok(performance.now() - started < 4_000, 'within must abort a starting browser instead of deadlocking')

  const bounded = openEyes(hung, ending.signal, () => {}, 300)
  await assert.rejects(bounded.look(), (problem: unknown) => problem instanceof Refused && problem.why === 'no_browser' && /did not answer within 0\.3 s/.test(problem.message))
})

test('a rejecting browser.close() during timeout does not cause an unhandled rejection', async t => {
  const rejections: unknown[] = []
  const onRejection = (reason: unknown) => { rejections.push(reason) }
  process.on('unhandledRejection', onRejection)
  t.after(() => { process.off('unhandledRejection', onRejection) })

  const { promise: gone, resolve: end } = Promise.withResolvers<void>()
  const dying: Browser = {
    product: 'none',
    open: () => { throw new Error('unused') },
    programs: async () => [],
    close: async () => { end(); throw new Error('close failed while dying') },
    gone,
  }
  await assert.rejects(within(dying, () => gone.then(() => { throw new Error('ended') }), { ...NONE, seconds: 0.1 }), heavy(/not drawn within 0.1 s/))
  await pause(50)
  assert.deepEqual(rejections, [])
})

test('openEyes reports browser_ended rather than no_browser after a version change aborts ending', async t => {
  const folder = await mkdtemp(join(tmpdir(), 'design-ver-'))
  t.after(() => rm(folder, { recursive: true, force: true }))
  const versionFile = join(folder, 'version.txt')
  await writeFile(versionFile, 'Fake/1')
  const stub = await writeStub(folder, 'ver-browser', `
import { createReadStream, createWriteStream, readFileSync } from 'node:fs'
const r = createReadStream('', { fd: 3 }), w = createWriteStream('', { fd: 4 })
let buf = ''
r.on('data', chunk => {
  buf += chunk.toString('utf8')
  for (let at = buf.indexOf('\\0'); at >= 0; at = buf.indexOf('\\0')) {
    const msg = JSON.parse(buf.slice(0, at))
    buf = buf.slice(at + 1)
    if (msg.method === 'Browser.getVersion') {
      const product = readFileSync(${JSON.stringify(versionFile)}, 'utf8').trim()
      w.write(JSON.stringify({ id: msg.id, result: { product } }) + '\\0')
    } else if (msg.method === 'Target.createBrowserContext') {
      process.exit(1)
    }
  }
})
`)
  const ending = new AbortController()
  let changed = 0
  const eyes = openEyes(stub, ending.signal, () => { changed++; ending.abort() }, 5_000)
  assert.equal(await eyes.look(), 'Fake/1')
  // Trigger exit of V1 and replace version with V2.
  await writeFile(versionFile, 'Fake/2')
  await assert.rejects(eyes.open())
  await eyes.gone
  await assert.rejects(eyes.look(), (problem: unknown) => problem instanceof Refused && problem.why === 'browser_ended' && /was replaced/.test(problem.message))
  assert.equal(changed, 1)
  assert.equal(ending.signal.aborted, true)
  // Asking again on an already-aborted engine must NOT falsely report no_browser.
  await assert.rejects(eyes.look(), (problem: unknown) => problem instanceof Refused && problem.why === 'browser_ended')
})
