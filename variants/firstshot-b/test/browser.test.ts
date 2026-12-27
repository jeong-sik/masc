// What the engine does when its browser is not as it should be, and with its
// browser when nobody needs either. A small program stands in for the browser,
// so that these need no Chromium.
import assert from 'node:assert/strict'
import { existsSync } from 'node:fs'
import { mkdtemp, readdir, readFile, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { startBrowser } from '../src/eyes/browser.ts'
import { PROTOCOL } from '../src/protocol.ts'
import { greet, openEyes } from '../src/serve/browser.ts'
import { within } from '../src/serve/limits.ts'
import { Refused } from '../src/serve/refused.ts'
import { openStore } from '../src/store.ts'
import { sources, start } from './program.ts'

/** A browser that tells its version, or nothing when it has none, and ends with the first page it is asked for. With `first` it opens pages, and that is what becomes of the first when it is to be drawn. */
async function standIn(t: TestContext, first?: 'never drawn' | 'dies') {
  const folder = await mkdtemp(join(tmpdir(), 'design-stand-in-')), program = join(folder, 'browser'), version = join(folder, 'version')
  const started = join(folder, 'started')
  t.after(() => rm(folder, { recursive: true, force: true }))
  await writeFile(program, `#!${process.execPath}
const fs = require('node:fs'), out = fs.createWriteStream(null, { fd: 4 })
let left = '', pages = 0
fs.createReadStream(null, { fd: 3 }).on('end', () => process.exit(0)).on('data', data => {
  const all = (left + data).split('\\0')
  left = all.pop()
  for (const { id, method, sessionId } of all.map(JSON.parse)) {
    if (method !== 'Browser.getVersion') {
      const first = ${JSON.stringify(first)}
      if (!first) process.exit(0)
      if (method === 'Target.attachToTarget') pages++
      if (method !== 'Page.captureScreenshot' || sessionId !== 'page 1') out.write(JSON.stringify({ id, result: { sessionId: 'page ' + pages, data: 'drawn on ' + sessionId } }) + '\\0')
      else if (first === 'dies') out.write(JSON.stringify({ method: 'Inspector.targetCrashed', sessionId }) + '\\0')
      continue
    }
    const product = fs.readFileSync(${JSON.stringify(version)}, 'utf8')
    if (product === 'refuse') {
      fs.writeFileSync(${JSON.stringify(started)}, JSON.stringify({ pid: process.pid, profile: process.env.HOME }))
      out.write(JSON.stringify({ id, error: { message: 'version refused' } }) + '\\0')
    } else if (product) out.write(JSON.stringify({ id, result: { product } }) + '\\0')
  }
})
`, { mode: 0o755 })
  return { program, started, become: (product: string) => writeFile(version, product) }
}
const refused = (why: string, words: RegExp) => (problem: unknown) => problem instanceof Refused && problem.why === why && words.test(problem.message)

test('a refused version leaves no browser or profile, and the next request can start one', { timeout: 60_000 }, async t => {
  const { program, started, become } = await standIn(t), ending = new AbortController()
  const eyes = openEyes(program, ending.signal, () => undefined)
  t.after(async () => { ending.abort(); await eyes.close() })
  await become('refuse')
  await assert.rejects(eyes.look(), refused('no_browser', /Browser\.getVersion: version refused/))
  const { pid, profile }: { pid: number; profile: string } = JSON.parse(await readFile(started, 'utf8'))
  assert.throws(() => process.kill(pid, 0), { code: 'ESRCH' })
  assert.equal(existsSync(profile), false)
  await become('One/1')
  assert.equal(await eyes.look(), 'One/1')
})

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

test('a missing browser is reported at greeting without stopping text questions', { timeout: 60_000 }, async t => {
  const { program } = await standIn(t), { hello, told } = await start(t)
  const { none } = await hello(program + '-missing')
  assert.equal(none?.why, 'no_browser')
  assert.deepEqual((await told({ ask: 'frames', frames: ['390'] })).frames, ['390'])
})

test('which browser cannot be used is told to the log, and whoever asked hears why', { timeout: 60_000 }, async t => {
  const { program, become } = await standIn(t), folder = dirname(program), log = t.mock.method(console, 'error', () => undefined)
  // It refuses to work. Beside it lies a file that is no program, and one more name stands for nothing at all.
  await become('refuse')
  for (const named of [program, join(folder, 'version'), join(folder, 'missing')]) {
    const { none } = await greet('engine', openEyes(named, new AbortController().signal, () => undefined))
    assert.equal(none?.why, 'no_browser')
    assert.ok(!none.say.join().includes(folder), none.say.join())
    assert.ok(log.mock.calls.at(-1)?.arguments.join().includes(named))
  }
})

test('no answer of the engine names a file or a folder of this machine, whatever is wrong with them', { timeout: 60_000 }, async t => {
  const here = await mkdtemp(join(tmpdir(), 'design-astray-')), at = (name: string) => join(here, name), kept = openStore(at('kept'))
  t.after(() => rm(here, { recursive: true, force: true }))
  // Files lie where the folder of the fonts should be, and one of those that hold the bytes.
  const sheet = await kept.put('<p style="font-family: Dongle">빵'), unreadable = 'ab'.padEnd(sheet.length, '0')
  for (const file of ['fonts', 'kept/ab']) await writeFile(at(file), '')
  const { ask } = await start(t), draft = (page: string) => ({ lang: 'ko', order: [], sheet: page, parts: [], pictures: [] })
  const hello = await ask({ ask: 'hello', protocol: PROTOCOL, kept: at('kept'), drawn: at('drawn'), fonts: at('fonts'), browser: at('fonts') })
  const fonts = await ask({ ask: 'fonts', draft: draft(sheet) }), bytes = await ask({ ask: 'fonts', draft: draft(unreadable) })
  assert.equal('ok' in hello && hello.ok.none?.why, 'no_browser')
  assert.deepEqual('ok' in fonts && fonts.ok.missing.map(m => m.family), ['Dongle'])
  assert.equal('no' in bytes && bytes.no.why, 'fault')
  for (const answer of [hello, fonts, bytes].map(one => JSON.stringify(one))) for (const folder of [tmpdir(), dirname(sources)]) assert.ok(!answer.includes(folder), answer)
})

test('a page that its browser never draws is given to nobody, and the log says that there was one', { timeout: 30_000 }, async t => {
  const { program, become } = await standIn(t, 'never drawn'), log = t.mock.method(console, 'error', () => undefined)
  await become('One/1')
  const eyes = await startBrowser(program)
  t.after(() => eyes.close())
  const drawn = async () => (await (await eyes.open()).call('Page.captureScreenshot')).data
  assert.deepEqual([await drawn(), await drawn()], ['drawn on page 3', 'drawn on page 4'])
  assert.deepEqual(log.mock.calls.map(call => call.arguments), [['the browser did not draw its first page within 5 s, so it gets another one']])
})

test('a browser whose first page died is of use to whoever asks next', { timeout: 30_000 }, async t => {
  const { program, become } = await standIn(t, 'dies')
  await become('One/1')
  const eyes = await startBrowser(program)
  t.after(() => eyes.close())
  await assert.rejects(eyes.open(), /the page ended/)
  assert.equal((await (await eyes.open()).call('Page.captureScreenshot')).data, 'drawn on page 3')
})

test('a browser that never says a word is stopped, and nothing waits for it any longer', { timeout: 60_000 }, async t => {
  const { program, become } = await standIn(t), never = new AbortController().signal
  await become('')
  const { none } = await greet('engine', openEyes(program, never, () => undefined, 500))
  assert.equal(none?.why, 'browser_ended')
  assert.match(none.say.join(), /said nothing for 0.5 s; ask again/)
  assert.ok(!none.say.join().includes(program))
  // Nothing is wrong with one that was still starting when the engine had to end.
  const ending = new AbortController(), why = new Error('the next one can be asked'), last = openEyes(program, ending.signal, () => undefined).look()
  ending.abort(why)
  await assert.rejects(last, problem => problem === why)
  const eyes = openEyes(program, never, () => undefined)
  await assert.rejects(within(eyes, () => eyes.open(), { work: 1e6, megabytes: 1e6, seconds: 0.5 }), refused('browser_ended', /not drawn within 0.5 s/))
  await eyes.close()
})
