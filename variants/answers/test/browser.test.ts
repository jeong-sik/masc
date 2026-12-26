// What the engine does when its browser is not as it should be, and with its
// browser when nobody needs either. A small program stands in for the browser,
// so that these need no Chromium.
import assert from 'node:assert/strict'
import { mkdtemp, readdir, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { openEyes } from '../src/serve/browser.ts'
import { within } from '../src/serve/limits.ts'
import { Refused } from '../src/serve/refused.ts'
import { start } from './program.ts'

/** A browser that tells its version, or nothing when it has none, and ends with the first page it is asked for. */
async function standIn(t: TestContext) {
  const folder = await mkdtemp(join(tmpdir(), 'design-stand-in-')), program = join(folder, 'browser'), version = join(folder, 'version')
  t.after(() => rm(folder, { recursive: true, force: true }))
  await writeFile(program, `#!${process.execPath}
const fs = require('node:fs'), out = fs.createWriteStream(null, { fd: 4 })
let left = ''
fs.createReadStream(null, { fd: 3 }).on('end', () => process.exit(0)).on('data', data => {
  const all = (left + data).split('\\0')
  left = all.pop()
  for (const { id, method } of all.map(JSON.parse)) {
    if (method !== 'Browser.getVersion') process.exit(0)
    const product = fs.readFileSync(${JSON.stringify(version)}, 'utf8')
    if (product) out.write(JSON.stringify({ id, result: { product } }) + '\\0')
  }
})
`, { mode: 0o755 })
  return { program, become: (product: string) => writeFile(version, product) }
}
const refused = (why: string, words: RegExp) => (problem: unknown) => problem instanceof Refused && problem.why === why && words.test(problem.message)

test('the engine ends by itself when another version has taken the place of its browser', { timeout: 60_000 }, async t => {
  const { program, become } = await standIn(t), { hello, ask, draft, ended } = await start(t)
  await become('One/1')
  assert.equal((await hello(program)).browser, 'One/1')
  const draw = async () => { const answer = await ask({ ask: 'draw', draft: await draft('<p>빵'), frames: ['390'], brief: '' }); return 'no' in answer ? answer.no : undefined }
  assert.equal((await draw())?.why, 'browser_ended')
  await become('One/2')
  const replaced = await draw()
  assert.equal(replaced?.why, 'browser_ended')
  assert.match(replaced.say.join(), /One\/2 is here instead of One\/1/)
  // Nobody has closed its input.
  assert.equal(await ended, 0)
})

test('the engine ends as it should when an answer finds nobody, and takes its browser with it', { timeout: 60_000 }, async t => {
  const { program, become } = await standIn(t), temporary = await mkdtemp(join(tmpdir(), 'design-temporary-'))
  t.after(() => rm(temporary, { recursive: true, force: true }))
  await become('One/1')
  const { hello, ask, leave, ended } = await start(t, undefined, { ...process.env, TMPDIR: temporary })
  await hello(program)
  assert.equal((await readdir(temporary)).length, 1)
  leave()
  // Its input stays open, so this answer is all that can tell it.
  void ask({ ask: 'frames', frames: ['390'] })
  assert.equal(await ended, 0)
  // The folder of a browser goes when the browser has ended.
  assert.deepEqual(await readdir(temporary), [])
})

// A service of fonts that never answers. Like the real one, it is let go as soon as nobody waits for it.
const SILENT = 'globalThis.fetch = (_url, { signal }) => new Promise((_yes, no) => { const end = () => no(signal.reason); if (signal.aborted) end(); else signal.addEventListener("abort", end) })'
test('fonts that were still on their way when the engine had to end are not told as missing, but are to be asked for again', { timeout: 60_000 }, async t => {
  const { program, become } = await standIn(t)
  await become('One/1')
  const { hello, ask, draft, close, ended } = await start(t, undefined, { ...process.env, NODE_OPTIONS: `--import=data:text/javascript,${encodeURIComponent(SILENT)}` })
  await hello(program)
  const asked = ask({ ask: 'fonts', draft: await draft('<p style="font-family: Dongle">빵') })
  close()
  const answer = await asked
  assert.equal('no' in answer && answer.no.why, 'browser_ended')
  assert.equal(await ended, 0)
})

test('a browser that never says a word is stopped, and nothing waits for it any longer', { timeout: 60_000 }, async t => {
  const { program, become } = await standIn(t), never = new AbortController().signal
  await become('')
  await assert.rejects(openEyes(program, never, () => undefined, 500).look(), refused('browser_ended', /said nothing for 0.5 s; ask again/))
  // Nothing is wrong with one that was still starting when the engine had to end.
  const ending = new AbortController(), why = new Error('the next one can be asked'), last = openEyes(program, ending.signal, () => undefined).look()
  ending.abort(why)
  await assert.rejects(last, problem => problem === why)
  const eyes = openEyes(program, never, () => undefined)
  await assert.rejects(within(eyes, () => eyes.open(), { work: 1e6, megabytes: 1e6, seconds: 0.5 }), refused('browser_ended', /not drawn within 0.5 s/))
  await eyes.close()
})
